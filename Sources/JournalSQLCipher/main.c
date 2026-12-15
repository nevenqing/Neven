// SQLCipher snapshot protocol v1: journal-sqlcipher /source/db /private/new.sqlite
// Read the key exactly to EOF on stdin: empty (plaintext), pass:<UTF-8>, or raw:<hex>.
#include "sqlite3.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/stat.h>
#include <unistd.h>

static const char *suffixes[] = {"", "-wal", "-journal"};
static const int file_count = 3;

static int path_with_suffix(char out[PATH_MAX], const char *base, const char *suffix) {
    return snprintf(out, PATH_MAX, "%s%s", base, suffix) < PATH_MAX;
}

// The source may not be opened via SQLite even read-only: a WAL reader can create or
// update its WAL index. Only open ordinary input files O_RDONLY; reconstruct the
// index and perform any rollback recovery inside our private snapshot.
struct source_file {
    int fd;
    char path[PATH_MAX];
    struct stat before;
};

static int unchanged(const struct stat *a, const struct stat *b) {
    return a->st_ino == b->st_ino && a->st_dev == b->st_dev && a->st_size == b->st_size &&
        a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
        a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec && a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
}

static int clone_or_copy(int input, const char *target) {
    if (fclonefileat(input, AT_FDCWD, target, 0) == 0) return chmod(target, 0600) == 0;
    int out = open(target, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (out < 0) return 0;
    char block[65536];
    ssize_t n;
    int ok = 1;
    while ((n = read(input, block, sizeof block)) != 0) {
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { ok = 0; break; }
        ssize_t offset = 0;
        while (offset < n) {
            ssize_t w = write(out, block + offset, (size_t)(n - offset));
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) { ok = 0; break; }
            offset += w;
        }
        if (!ok) break;
    }
    return close(out) == 0 && ok;
}

static void cleanup_db(const char *base) {
    const char *files[] = {"", "-wal", "-shm", "-journal"};
    for (size_t i = 0; i < sizeof(files)/sizeof(files[0]); i++) {
        char path[PATH_MAX];
        if (path_with_suffix(path, base, files[i])) unlink(path);
    }
}

static int stable_snapshot(const char *source, const char *staged) {
    struct source_file handles[3] = {0};
    for (int i = 0; i < file_count; i++) handles[i].fd = -1;
    int ok = 0;
    for (int i = 0; i < file_count; i++) {
        struct source_file *file = &handles[i];
        if (!path_with_suffix(file->path, source, suffixes[i])) goto done;
        file->fd = open(file->path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (file->fd < 0) {
            if (i > 0 && errno == ENOENT) continue;
            goto done;
        }
        if (fstat(file->fd, &file->before) || !S_ISREG(file->before.st_mode)) goto done;
        if (i == 0 && !file->before.st_size) goto done;
    }
    for (int i = 0; i < file_count; i++) {
        if (handles[i].fd < 0) continue;
        char target[PATH_MAX];
        if (!path_with_suffix(target, staged, suffixes[i]) || !clone_or_copy(handles[i].fd, target)) goto done;
    }
    for (int i = 0; i < file_count; i++) {
        struct stat after;
        int rc = lstat(handles[i].path, &after);
        if (handles[i].fd < 0) {
            if (rc == 0 || errno != ENOENT) goto done;
        } else if (rc || !unchanged(&handles[i].before, &after)) goto done;
    }
    ok = 1;
done:
    for (int i = 0; i < file_count; i++) if (handles[i].fd >= 0) close(handles[i].fd);
    return ok;
}

// Keep passphrases as provided, including whitespace. Explicitly validate the raw-key grammar.
static int apply_key(sqlite3 *db, char *input, size_t size) {
    if (!size) return 1;
    if (size >= 6 && !memcmp(input, "pass:", 5)) return sqlite3_key(db, input + 5, (int)(size - 5)) == SQLITE_OK;
    if ((size != 4 + 64 && size != 4 + 96) || memcmp(input, "raw:", 4)) return 0;
    for (size_t i = 4; i < size; i++) if (!isxdigit((unsigned char)input[i])) return 0;
    input[2] = 'x';
    input[3] = '\'';
    input[size] = '\'';
    return sqlite3_key(db, input + 2, (int)(size - 1)) == SQLITE_OK;
}

static int query_ok(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    int ok = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK &&
        sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_type(stmt, 0) == SQLITE_TEXT &&
        strcmp((const char *)sqlite3_column_text(stmt, 0), "ok") == 0 && sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
    return ok;
}

// Use SQLite's read-only pager cursor inside a single read transaction. Logical
// SQL export renumbers hidden rowids in e.g. a Name2Id table with deleted rows.
static int write_snapshot(sqlite3 *db, const char *path) {
    if (sqlite3_exec(db, "PRAGMA query_only=ON; BEGIN;", NULL, NULL, NULL) != SQLITE_OK) return 0;
    sqlite3_stmt *pages = NULL;
    const char *query = "SELECT pgno,data FROM temp.sqlite_dbpage('main') ORDER BY pgno";
    if (sqlite3_prepare_v2(db, query, -1, &pages, NULL) != SQLITE_OK) return 0;
    int fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    int rc = SQLITE_ERROR;
    sqlite3_int64 count = 0;
    int page_size = 0;
    while (fd >= 0 && (rc = sqlite3_step(pages)) == SQLITE_ROW) {
        int bytes = sqlite3_column_bytes(pages, 1);
        const unsigned char *page = sqlite3_column_blob(pages, 1);
        if (!page || bytes < 512 || bytes > 65536 || sqlite3_column_int64(pages, 0) != count + 1) break;
        if (count == 0) {
            if (memcmp(page, "SQLite format 3", 16) != 0) break;
            page_size = bytes;
        }
        if (bytes != page_size) break;
        ssize_t offset = 0;
        while (offset < bytes) {
            ssize_t written = write(fd, page + offset, (size_t)(bytes - offset));
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) break;
            offset += written;
        }
        if (offset != bytes) break;
        count++;
    }
    sqlite3_finalize(pages);
    int ok = rc == SQLITE_DONE && count > 0 && fsync(fd) == 0;
    if (fd >= 0 && close(fd) != 0) ok = 0;
    return sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL) == SQLITE_OK && ok;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--version") == 0) { puts("journal-sqlcipher 1"); return 0; }
    if (argc != 3 || argv[1][0] != '/' || argv[2][0] != '/') { fputs("需要源数据库与新目标文件的绝对路径。\n", stderr); return 2; }
    umask(0077);
    char parent[PATH_MAX], work[PATH_MAX], staged[PATH_MAX], plain[PATH_MAX];
    if (strlcpy(parent, argv[2], sizeof parent) >= sizeof parent) return 2;
    char *slash = strrchr(parent, '/');
    if (!slash || slash == parent || !slash[1]) return 2;
    *slash = 0;
    struct stat info;
    if (lstat(parent, &info) || !S_ISDIR(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & 0077) ||
        lstat(argv[2], &info) == 0 || errno != ENOENT) { fputs("目标须位于私有临时目录，且文件必须尚不存在。\n", stderr); return 2; }
    if (!path_with_suffix(work, parent, "/.journal-cipher.XXXXXX") || !mkdtemp(work)) return 2;
    if (!path_with_suffix(staged, work, "/source") || !path_with_suffix(plain, work, "/result")) { rmdir(work); return 2; }
    char key[4098] = {0};
    size_t size = fread(key, 1, sizeof key - 1, stdin);
    int rc = 1;
    const char *error = "读取密钥失败。";
    sqlite3 *db = NULL;
    if (ferror(stdin) || size > 4096) goto done;
    int copied = 0;
    for (int attempt = 0; attempt < 3; attempt++) {
        if (stable_snapshot(argv[1], staged)) { copied = 1; break; }
        cleanup_db(staged);
        if (attempt < 2) usleep(120000);
    }
    error = "源数据库不可读取、正在变更或磁盘空间不足。";
    if (!copied) goto done;
    error = "数据库或密钥格式不正确。";
    if (sqlite3_open_v2(staged, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_PRIVATECACHE, NULL) != SQLITE_OK ||
        !apply_key(db, key, size)) goto done;
    memset_s(key, sizeof key, 0, sizeof key);
    sqlite3_busy_timeout(db, 2000);
    sqlite3_db_config(db, SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION, 0, NULL);
    if (sqlite3_exec(db, "PRAGMA temp_store=MEMORY; SELECT count(*) FROM main.sqlite_schema;", NULL, NULL, NULL) != SQLITE_OK) goto done;
    error = "源数据库未通过完整性检查。";
    if (!query_ok(db, "PRAGMA main.quick_check")) goto done;
    error = "数据库导出失败，请检查磁盘空间与数据库格式。";
    sqlite3_db_config(db, SQLITE_DBCONFIG_DEFENSIVE, 1, NULL);
    if (!write_snapshot(db, plain)) goto done;
    if (sqlite3_close(db) != SQLITE_OK) goto done;
    db = NULL;
    error = "明文数据库校验失败。";
    if (sqlite3_open_v2(plain, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE, NULL) != SQLITE_OK ||
        !query_ok(db, "PRAGMA main.integrity_check")) goto done;
    if (sqlite3_close(db) != SQLITE_OK) goto done;
    db = NULL;
    error = "无法发布临时数据库。";
    if (link(plain, argv[2]) != 0) goto done;
    rc = 0;
done:
    memset_s(key, sizeof key, 0, sizeof key);
    if (db) sqlite3_close_v2(db);
    cleanup_db(staged);
    cleanup_db(plain);
    rmdir(work);
    if (rc) fprintf(stderr, "%s\n", error);
    return rc;
}
