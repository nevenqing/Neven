#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
app=${1:A}
build_dir=${2:A}
vendor="$project_dir/ThirdParty/SQLCipher"
archive="$vendor/amalgamation-4.20.0.tar.gz"
digest=0e67b8898a00a01c499065f7b4d6c1d7d3100ad6346a3adbb483caa24675ca14
architecture=$(uname -m)
cache="$build_dir/JournalCipher-$architecture-$(xcrun --sdk macosx --show-sdk-version)-${digest[1,12]}"
mkdir -p "$cache" "$app/Contents/Helpers" "$app/Contents/Resources/Licenses"
work=$(mktemp -d "$cache/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
flags=(-O2 -target "$architecture-apple-macosx14.0" -DSQLITE_HAS_CODEC -DSQLITE_TEMP_STORE=2
       -DSQLITE_EXTRA_INIT=sqlcipher_extra_init -DSQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown
       -DSQLCIPHER_CRYPTO_CC -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION
       -DSQLITE_ENABLE_DBPAGE_VTAB -DSQLITE_ENABLE_FTS3 -DSQLITE_ENABLE_FTS4 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE)

if [[ ! -f "$cache/sqlcipher.o" || ! -f "$cache/sqlite3.h" || "$0" -nt "$cache/sqlcipher.o" || "$archive" -nt "$cache/sqlcipher.o" ]]; then
    print -r -- "$digest  $archive" | shasum -a 256 --check --status
    tar -xzf "$archive" -C "$work" sqlite3.c sqlite3.h
    xcrun --sdk macosx clang "${flags[@]}" -c "$work/sqlite3.c" -o "$work/sqlcipher.o"
    mv -f "$work/sqlite3.h" "$cache/sqlite3.h"
    mv -f "$work/sqlcipher.o" "$cache/sqlcipher.o"
fi
xcrun --sdk macosx clang "${flags[@]}" -Wall -Wextra -Werror -I "$cache" \
    "$project_dir/Sources/JournalSQLCipher/main.c" "$cache/sqlcipher.o" \
    -framework Security -framework CoreFoundation -o "$work/journal-sqlcipher"
codesign --force --sign - "$work/journal-sqlcipher"
mv -f "$work/journal-sqlcipher" "$app/Contents/Helpers/journal-sqlcipher"
cp "$vendor/LICENSE.md" "$app/Contents/Resources/Licenses/SQLCipher.txt"
