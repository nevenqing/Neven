"""Isolated public distribution. plan/check never log in, upload or touch installed apps."""
import argparse
from datetime import datetime, timezone
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
from urllib.parse import urlsplit
import zipfile

from check_icons import check_mobile_assets
from testflight import ROOT, require

BASE = "com.neven.bracketlist"
PHONE = BASE + ".mobile"
MAC = BASE + ".mac"
CLOUD = "iCloud." + BASE
CAPTURE = "group." + PHONE + ".capture"
FACE = PHONE + ".watchkitapp.faces"
PHONE_NAME = "SuishouJi"
WATCH_NAME = "SuishouWatch"
# Map each native target to its identifier suffix and privacy / Info.plist label.
TARGETS = {
    PHONE_NAME: ("", "Phone"),
    "SuishouShare": (".share", "Share"),
    "SuishouToday": (".today", "Today"),
    WATCH_NAME: (".watchkitapp", "Watch"),
    "SuishouWatchWidget": (".watchkitapp.widgets", "WatchWidget"),
}
EXCLUDED = {"BracketModular.watchface", "GestureShortcuts.plist"}
PRIVATE_ASSETS = {"FlowLark.imageset", "FlowWeChat.imageset", "Lark.icns", "WeChat.icns"}
PROJECT = Path("iOS/SuishouJi.xcodeproj")
CONFIG = Path("iOS/PublicRelease.plist")
# Local launch plan only. The build never updates storefront availability.
STOREFRONTS = {"USA": "美国"}
PUBLIC_SOURCES = ["PublicEdition.swift", "PublicPrivacy.swift"]
# During a dry run, include only these new paths in addition to tracked files.
EXTRA = {CONFIG, Path("macOS/PrivacyInfo.xcprivacy"), Path("macOS/Public.entitlements"),
         *(Path("Sources/Shared", name) for name in PUBLIC_SOURCES),
         *(Path("iOS/Privacy", label, "PrivacyInfo.xcprivacy") for _, label in TARGETS.values())}


def read(path):
    return plistlib.loads(path.read_bytes())


def write(path, value):
    path.write_bytes(plistlib.dumps(value, sort_keys=False))


def require_line(expected):
    branch = subprocess.check_output(["git", "branch", "--show-current"], cwd=ROOT, text=True).strip()
    require(branch == expected, f"请在 {expected} 对应的独立目录进行发行操作")


def settings():
    config = read(ROOT / CONFIG)
    require(set(config) == {"Channel", "DeveloperType", "Territories", "Price", "MarketingVersion", "Build", "ExternalAI"},
            "请核对公开版配置字段，不要在发行配置中添加用户的接口或密钥。")
    require(config["DeveloperType"] == "Individual" and config["Territories"] == list(STOREFRONTS)
            and config["Price"] == "Free" and config["Channel"] == "AppStore",
            "开发者类型、首发地区或免费发行方案已变，请重新核对。")
    require(re.fullmatch(r"[1-9]\d*(?:\.\d+){1,2}", config["MarketingVersion"]) and
            re.fullmatch(r"[1-9]\d*", config["Build"]), "请检查公开版版本号和构建号")
    require(type(config["ExternalAI"]) is bool, "需要明确外部模型使用范围")
    return config


def stage(root):
    # No local configurations, user state, compiled helpers or development signing files.
    names = subprocess.check_output(["git", "ls-files", "-z", "--", "Sources", "iOS", "ThirdParty",
                                     "macOS", "scripts/build-macos.zsh"], cwd=ROOT).decode().split("\0")
    for path in sorted({Path(x) for x in names if x} | EXTRA):
        if (path.name in EXCLUDED or "xcuserdata" in path.parts or path.name.endswith(".local.xcconfig")
                or PRIVATE_ASSETS.intersection(path.parts)):
            continue
        source = ROOT / path
        require(source.resolve() == source and source.is_file() and not path.is_absolute() and ".." not in path.parts,
                f"无法安全读取 {path}")
        out = root / path
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, out)


def public_info(info, config, contact):
    info["BracketPublicDistribution"] = True
    info["BracketExternalAI"] = config["ExternalAI"]
    if contact:
        if "supportEmail" in contact:
            info["BracketBeta"] = True
            info["BracketSupportEmail"] = contact["supportEmail"]
        if "privacyURL" in contact:
            info["BracketPrivacyURL"] = contact["privacyURL"]
            info["BracketSupportURL"] = contact["supportURL"]
        info["BracketOperator"] = contact["operator"]
        if contact.get("filing"):
            info["BracketFiling"] = contact["filing"]
    for item in info.get("UTExportedTypeDeclarations", []):
        item["UTTypeIdentifier"] = item["UTTypeIdentifier"].replace("com.neven.suishouinbox.", BASE + ".")


def prepare_plists(root, config, contact):
    ios = root / "iOS"
    for _, label in TARGETS.values():
        path = ios / (label + "-Info.plist")
        info = read(path)
        if label == "Phone":
            public_info(info, config, contact)
            info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["bracketlist"]
            info["BGTaskSchedulerPermittedIdentifiers"] = [PHONE + ".watch-voice"]
            info["NSLocationWhenInUseUsageDescription"] = "在你开启日记地点后，按停留地点和时间整理日记，不记录连续路线。"
            info["NSLocationAlwaysAndWhenInUseUsageDescription"] = "开启地点停留后，即使不打开应用，也能在离开时将大致地点和停留时间记入日记。开启 iCloud 后可同步。"
        elif label in ("Watch", "WatchWidget"):
            info["WatchFaceAccessGroup"] = "$(AppIdentifierPrefix)" + FACE
            if label == "Watch":
                info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["bracketlist-watch"]
                # watchOS audio belongs to UIBackgroundModes. TestFlight rejects it in WKBackgroundModes.
                modes = info.pop("WKBackgroundModes", [])
                require(modes in ([], ["audio"]) and info.get("UIBackgroundModes", ["audio"]) == ["audio"],
                        "手表后台能力已变，请先核对")
                info["UIBackgroundModes"] = ["audio"]
        write(path, info)

    for name in ("Phone", "Capture", "WatchFace"):
        path = ios / (name + ".entitlements")
        ent = read(path)
        if name == "WatchFace":
            ent["keychain-access-groups"] = ["$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)",
                                             "$(AppIdentifierPrefix)" + FACE]
        else:
            ent["com.apple.security.application-groups"] = [CAPTURE]
        if name == "Phone":
            ent["com.apple.developer.icloud-container-identifiers"] = [CLOUD]
            ent["com.apple.developer.icloud-container-environment"] = "Production"
            # Distribution signing replaces this on export. Never trust the source entitlement alone.
            ent["aps-environment"] = "production"
        write(path, ent)

    path = root / "macOS/Info.plist"
    info = read(path)
    public_info(info, config, contact)
    info.update(CFBundleIdentifier=MAC, CFBundleShortVersionString=config["MarketingVersion"],
                CFBundleVersion=config["Build"])
    info["CFBundleURLTypes"] = [dict(CFBundleURLName=MAC + ".record", CFBundleURLSchemes=["bracketlist-mac"])]
    for service in info.get("NSServices", []):
        service["NSPortName"] = MAC
        service["NSMenuItem"]["default"] = "用括号清单快速记录（公开版）"
    require(not any("Feishu" in key for key in info), "不允许加入个人预设")
    write(path, info)


def prepare_project(root, config):
    """Change only the staged project, never the day-to-day schemes or version files."""
    path = root / PROJECT / "project.pbxproj"
    project = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", path]))
    objects = project["objects"]
    group = objects[objects[project["rootObject"]]["mainGroup"]]["children"]
    targets = {t["name"]: t for t in objects.values() if t["isa"] == "PBXNativeTarget"}
    require(targets.keys() == TARGETS.keys(), "工程目标已变，请先核对新组件的身份和隐私清单。")
    references = {}

    def attach(phase, relative, filetype):
        if relative not in references:
            ref = f"EC0000000000000000{len(references):06X}"
            require(ref not in objects, "工程文件编号冲突")
            objects[ref] = dict(isa="PBXFileReference", path=relative, lastKnownFileType=filetype, sourceTree="SOURCE_ROOT")
            group.append(ref)
            references[relative] = ref
        build = f"ED0000000000000000{len(objects):06X}"
        require(build not in objects, "构建文件编号冲突")
        objects[build] = dict(isa="PBXBuildFile", fileRef=references[relative])
        phase["files"].append(build)

    removed = set()
    for name, (suffix, label) in TARGETS.items():
        target = targets[name]
        for index in objects[target["buildConfigurationList"]]["buildConfigurations"]:
            build = objects[index]["buildSettings"]
            flags = "$(inherited) BRACKET_PUBLIC_CN"
            if name == PHONE_NAME:
                flags += " NEVEN_PHONE BRACKET_CLOUD DOT_CLOUD"
                build.update(INFOPLIST_KEY_NSMicrophoneUsageDescription="长按加号或使用录音指令时收音，转写成笔记、任务或收藏。文字保存成功后清理临时录音。",
                             INFOPLIST_KEY_NSPhotoLibraryUsageDescription="选择日记照片，或主动使用快速收集时查找最近的截图。日记相册只在本机显示。",
                             INFOPLIST_KEY_NSCameraUsageDescription="在你点拍照时，将照片添加到当前笔记、任务或收藏。",
                             INFOPLIST_KEY_NSCalendarsFullAccessUsageDescription="在日记中显示你选择的日历安排，不会修改日历。")
            elif name == WATCH_NAME:
                build["INFOPLIST_KEY_WKCompanionAppBundleIdentifier"] = PHONE
                build["INFOPLIST_KEY_NSMicrophoneUsageDescription"] = "点记一条、运行录音指令或确认开启全天记录时录音。离线时暂存，重连后发给配对的 iPhone 转写。"
            build.update(ALWAYS_SEARCH_USER_PATHS="NO", PRODUCT_BUNDLE_IDENTIFIER=PHONE + suffix,
                         MARKETING_VERSION=config["MarketingVersion"], CURRENT_PROJECT_VERSION=config["Build"],
                         SWIFT_ACTIVE_COMPILATION_CONDITIONS=flags, DEVELOPMENT_TEAM="$(BRACKET_PUBLIC_TEAM)")
        phases = {objects[k]["isa"]: objects[k] for k in target["buildPhases"]}
        resources = phases["PBXResourcesBuildPhase"]
        for item in list(resources["files"]):
            ref = objects[item]["fileRef"]
            if objects[ref].get("path") in EXCLUDED:
                removed.add(objects[ref]["path"])
                resources["files"].remove(item)
                del objects[item]
        attach(resources, f"Privacy/{label}/PrivacyInfo.xcprivacy", "text.xml")
        for source in PUBLIC_SOURCES if name == PHONE_NAME else PUBLIC_SOURCES[:1]:
            attach(phases["PBXSourcesBuildPhase"], "../Sources/Shared/" + source, "sourcecode.swift")
    require(removed == EXCLUDED, "个人专属快捷指令或表盘资源已变，请复查。")
    write(path, project)


def validate_privacy(path, label):
    manifest = read(path)
    require(manifest.get("NSPrivacyTracking") is False and not manifest.get("NSPrivacyTrackingDomains"),
            f"{label} 跟踪声明不符")
    expected = {
        "Phone": {"UserDefaults": ["CA92.1"], "FileTimestamp": ["C617.1", "3B52.1"], "SystemBootTime": ["35F9.1"]},
        "Watch": {"UserDefaults": ["CA92.1"], "DiskSpace": ["E174.1"]},
    }
    expected["Mac"] = expected["Phone"]
    declared = manifest["NSPrivacyAccessedAPITypes"]
    required = expected.get(label, {})
    require(len(declared) == len(required) and
            {d["NSPrivacyAccessedAPIType"]: sorted(d["NSPrivacyAccessedAPITypeReasons"]) for d in declared} ==
            {"NSPrivacyAccessedAPICategory" + key: sorted(value) for key, value in required.items()},
            f"{label} 必要理由 API 声明缺失或与审核清单不一致")


def validate_ai_scope(info, label, config):
    if label in ("Phone", "Mac"):
        require(info.get("BracketPublicDistribution") is True and info.get("BracketExternalAI") is config["ExternalAI"],
                f"{label} 发行配置不符")
    else:
        require("BracketExternalAI" not in info, f"{label} 不应包含外部模型配置")


def validate_info(info, label, config, contact):
    version = (info["CFBundleShortVersionString"], info["CFBundleVersion"])
    require(version == (config["MarketingVersion"], config["Build"]), f"{label} 版本错误")
    require("com.neven.dotlist" not in str(info) and "com.neven.suishouinbox" not in str(info),
            f"{label} 仍引用个人版")
    validate_ai_scope(info, label, config)
    if label in ("Phone", "Mac"):
        beta = bool(contact and "supportEmail" in contact)
        require(info.get("BracketBeta", False) is beta and
                info.get("BracketSupportEmail") == (contact or {}).get("supportEmail"),
                f"{label} 内测渠道或联系方式不符")
        if contact:
            for key, field in [("BracketPrivacyURL", "privacyURL"), ("BracketSupportURL", "supportURL"),
                               ("BracketOperator", "operator"), ("BracketFiling", "filing")]:
                require(info.get(key) == contact.get(field), f"{label} 缺少已确认的 {field}")
        require({e["UTTypeIdentifier"] for e in info["UTExportedTypeDeclarations"]} ==
                {BASE + ".week-task", BASE + ".filing-row"}, f"{label} 拖放类型不符")
    schemes = {"Phone": "bracketlist", "Watch": "bracketlist-watch", "Mac": "bracketlist-mac"}
    require([s for e in info.get("CFBundleURLTypes", []) for s in e["CFBundleURLSchemes"]] ==
            ([schemes[label]] if label in schemes else []), f"{label} 快捷入口不符")
    if label == "Watch":
        require(info.get("WKCompanionAppBundleIdentifier") == PHONE, "手表未关联公开版")
        require("WKBackgroundModes" not in info and info.get("UIBackgroundModes") == ["audio"],
                "手表后台录音必须声明为 UIBackgroundModes audio")
    if label == "Phone":
        require(info.get("BGTaskSchedulerPermittedIdentifiers") == [PHONE + ".watch-voice"], "后台录音任务配置错误")
        require(set(info["UIBackgroundModes"]) == {"processing", "remote-notification", "audio"}, "后台能力已变")
    permissions = {
        "Phone": {"Camera", "CalendarsFullAccess", "Microphone", "PhotoLibrary", "LocationWhenInUse",
                  "LocationAlwaysAndWhenInUse"},
        "Watch": {"Microphone"},
        "Mac": {"AudioCapture", "CalendarsFullAccess", "Microphone", "PhotoLibrary", "SpeechRecognition"},
    }
    keys = {k for k in info if k.startswith("NS") and k.endswith("UsageDescription")}
    require(keys == {"NS" + p + "UsageDescription" for p in permissions.get(label, set())}
            and all(len(info[key].strip()) > 8 for key in keys), f"{label} 权限说明已变，请复核。")


def validate_entitlements(ent, label, ident, prefix, team=None):
    expected = [CAPTURE] if label in ("Phone", "Share") else []
    require(ent.get("com.apple.security.application-groups", []) == expected, f"{label} 共享容器不符")
    cloud = label in ("Phone", "Mac")
    require(ent.get("com.apple.developer.icloud-container-identifiers", []) == ([CLOUD] if cloud else []) and
            ent.get("com.apple.developer.icloud-services", []) == (["CloudKit"] if cloud else []) and
            ent.get("com.apple.developer.icloud-container-environment") == ("Production" if cloud else None),
            f"{label} iCloud 范围错误")
    require(ent.get("aps-environment") == ("production" if label == "Phone" else None), f"{label} 推送环境错误")
    if label in ("Watch", "WatchWidget"):
        allowed = {prefix + ident, prefix + FACE}
        require(set(ent.get("keychain-access-groups", [])) == allowed, f"{label} 表盘钥匙串不符")
    else:
        require(set(ent.get("keychain-access-groups", [])).issubset({prefix + ident}), f"{label} 钥匙串越界")
    if team:
        require(ent.get("application-identifier") == prefix + ident and
                ent.get("com.apple.developer.team-identifier") == team and not ent.get("get-task-allow"),
                f"{label} 无效的分发签名")


def validate_project(root):
    ios = root / "iOS"
    config = read(root / CONFIG)
    objects = read(root / PROJECT / "project.pbxproj")["objects"]
    targets = [obj for obj in objects.values() if obj["isa"] == "PBXNativeTarget"]
    require(len(targets) == len(TARGETS) and {t["name"] for t in targets} == TARGETS.keys(), "公开版工程组件缺失")
    for target in targets:
        suffix, label = TARGETS[target["name"]]
        resources = [objects[objects[item]["fileRef"]].get("path", "")
                     for phase in target["buildPhases"] if objects[phase]["isa"] == "PBXResourcesBuildPhase"
                     for item in objects[phase]["files"]]
        require([s for s in resources if s.endswith(".xcprivacy")] == [f"Privacy/{label}/PrivacyInfo.xcprivacy"]
                and not EXCLUDED.intersection(resources), f"{label} 隐私清单或附带资源不匹配")
        for key in objects[target["buildConfigurationList"]]["buildConfigurations"]:
            build = objects[key]["buildSettings"]
            require(build.get("PRODUCT_BUNDLE_IDENTIFIER") == PHONE + suffix and
                    "BRACKET_PUBLIC_CN" in build.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split() and
                    build.get("MARKETING_VERSION") == config["MarketingVersion"] and
                    build.get("CURRENT_PROJECT_VERSION") == config["Build"] and
                    build.get("DEVELOPMENT_TEAM") == "$(BRACKET_PUBLIC_TEAM)",
                    f"{label} 工程配置越界")
            if label == "Watch":
                require(build.get("INFOPLIST_KEY_WKCompanionAppBundleIdentifier") == PHONE, "手表关联不符")
    for label, filename, suffix in [("Phone", "Phone", ""), ("Share", "Capture", ".share"),
                                    ("Watch", "WatchFace", ".watchkitapp"),
                                    ("WatchWidget", "WatchFace", ".watchkitapp.widgets")]:
        ent = read(ios / (filename + ".entitlements"))
        ent["keychain-access-groups"] = [s.replace("$(PRODUCT_BUNDLE_IDENTIFIER)", PHONE + suffix)
                                          for s in ent.get("keychain-access-groups", [])]
        validate_entitlements(ent, label, PHONE + suffix, "$(AppIdentifierPrefix)")
    validate_entitlements(read(root / "macOS/Public.entitlements"), "Mac", MAC, "")
    for _, label in TARGETS.values():
        validate_ai_scope(read(ios / (label + "-Info.plist")), label, config)
        validate_privacy(ios / "Privacy" / label / "PrivacyInfo.xcprivacy", label)
    validate_ai_scope(read(root / "macOS/Info.plist"), "Mac", config)
    validate_privacy(root / "macOS/PrivacyInfo.xcprivacy", "Mac")
    require(not any((ios / f).exists() for f in EXCLUDED), "个人版模板不能复制到公开版")
    require(not any((ios / "Assets.xcassets" / name).exists() for name in PRIVATE_ASSETS),
            "个人版来源图标不能复制到公开版")


def profile_prefix(profile, ident, team, label):
    entitlements = profile["Entitlements"]
    expires = profile.get("ExpirationDate")
    require(isinstance(expires, datetime) and expires.replace(tzinfo=timezone.utc) > datetime.now(timezone.utc),
            f"{label} 描述文件已过期或无效")
    require(profile["TeamIdentifier"] == [team] and not profile.get("ProvisionedDevices")
            and not profile.get("ProvisionsAllDevices") and not entitlements.get("get-task-allow")
            and entitlements.get("beta-reports-active") is True,
            f"{label} 需要 App Store 描述文件。")
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    require(len(prefixes) == 1 and prefixes[0] and
            entitlements.get("application-identifier") == prefixes[0] + "." + ident, f"{label} 描述文件不符")
    return prefixes[0] + "."


def signed_prefix(bundle, ident, team, label):
    subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
    profile = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", bundle / "embedded.mobileprovision"]))
    prefix = profile_prefix(profile, ident, team, label)
    ent = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", bundle],
                                                 stderr=subprocess.DEVNULL))
    validate_entitlements(ent, label, ident, prefix, team)
    return prefix


def verify_mobile(directory, config, contact=None, team=None):
    apps = list(directory.glob("*.app"))
    require(len(apps) == 1, "未找到唯一主程序")
    app = apps[0]
    require(not any(f.name in EXCLUDED for f in app.rglob("*")), "不能分发个人版模板")
    targets = {PHONE + suffix: label for suffix, label in TARGETS.values()}
    found = set()
    prefixes = set()
    for bundle in [app, *app.rglob("*.app"), *app.rglob("*.appex")]:
        info = read(bundle / "Info.plist")
        ident = info["CFBundleIdentifier"]
        require(ident not in found and ident in targets, "发现未知或重复的组件")
        found.add(ident)
        label = targets[ident]
        validate_info(info, label, config, contact)
        validate_privacy(bundle / "PrivacyInfo.xcprivacy", label)
        require((bundle / info["CFBundleExecutable"]).is_file(), f"{label} 缺少可执行文件")
        if team:
            prefix = signed_prefix(bundle, ident, team, label)
            prefixes.add(prefix)
            if label in ("Watch", "WatchWidget"):
                require(info["WatchFaceAccessGroup"] == prefix + FACE, "表盘密钥组与签名不符")
        if label in ("Phone", "Watch"):
            actions = json.loads((bundle / "Metadata.appintents/extract.actionsdata").read_bytes())["actions"]
            names = ["ToggleWatchRecording"] if label == "Watch" else ["DoubleBackTapIntent", "TripleBackTapIntent"]
            require(all(key in actions and not actions[key]["parameters"] for key in names), "缺少手势动作")
        print("通过", label, ident)
    require(found == targets.keys() and len(prefixes) <= 1, "组件不齐或签名主体不一致")
    check_mobile_assets(app)


def verify_mac_icon(resources, info):
    # The build appends a digest to invalidate the Dock cache. CFBundleIconFile
    # can omit the extension, but the actual resource must match the brand asset.
    artwork = (ROOT / "macOS/AppIcon.icns").read_bytes()
    stem = "AppIcon-" + hashlib.sha256(artwork).hexdigest()[:12]
    icon = resources / (stem + ".icns")
    require(info.get("CFBundleIconFile") in (stem, icon.name) and icon.is_file()
            and icon.read_bytes() == artwork, "Mac 图标缺失或与当前品牌图标不符")


def verify_mac(output, config, contact=None):
    app = output / "括号清单 公开版.app/Contents"
    info = read(app / "Info.plist")
    require(info["CFBundleIdentifier"] == MAC, "Mac 标识不符")
    validate_info(info, "Mac", config, contact)
    validate_privacy(app / "Resources/PrivacyInfo.xcprivacy", "Mac")
    require(not any(p.name in PRIVATE_ASSETS for p in app.rglob("*")), "发现个人版渠道素材")
    require({p.name for p in (app / "Helpers").iterdir()} == {"snip-ocr"}, "不允许带入个人版辅助程序")
    verify_mac_icon(app / "Resources", info)
    require(not any("Feishu" in k for k in info), "发现个人配置")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app.parent], check=True)
    print("通过 Mac", MAC, "本地临时签名，不供分发")


def beta_metadata(path):
    """A distinct track, never an ICP exemption or a store release declaration."""
    from cloud_project import paid_team
    path = path.expanduser().resolve()
    require(not path.is_relative_to(ROOT), "内测资料保存在仓库外")
    contact = json.loads(path.read_text())
    fields = {"teamID", "operator", "supportEmail"}
    require(isinstance(contact, dict) and set(contact) in (fields, fields | {"privacyURL", "supportURL"}),
            "请只提供内测主体、团队、反馈邮箱和可选的两条网站链接")
    require(contact["teamID"] == paid_team(), "内测团队与本机付费团队不一致")
    name, email = contact["operator"], contact["supportEmail"]
    require(isinstance(name, str) and 0 < len(name) <= 100 and name == name.strip() and
            name.isprintable() and "$" not in name, "请核对内测开发者名称")
    require(isinstance(email, str) and re.fullmatch(r"[a-zA-Z0-9._+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}", email),
            "请核对反馈邮箱")
    if "privacyURL" in contact:
        validate_urls(contact)
    return contact


def validate_contact(contact, config):
    require(isinstance(contact, dict), "发行资料必须是 JSON 对象")
    require(set(contact) <= {"operator", "filing", "filingNotApplicableConfirmed", "privacyURL", "supportURL",
                             "teamID", "externalAIReviewed"}, "发行资料包含未知字段，请勿在此填写凭据")
    for key in ("operator", "privacyURL", "supportURL"):
        value = contact.get(key)
        require(isinstance(value, str) and value.strip() and value.strip() == value and
                not any(c in value for c in ("\r", "\n", "$(", "${", chr(0))), f"缺少有效的 {key}")
    require(isinstance(contact.get("teamID"), str) and re.fullmatch(r"[A-Z0-9]{10}", contact["teamID"]),
            "需要明确指定本次发行的团队")
    # A US-only build makes no declaration about eligibility in mainland China.
    require(config["Territories"] == ["USA"], "本次正式包仅适用于美国商店")
    require("filing" not in contact and "filingNotApplicableConfirmed" not in contact,
            "美区包不接受大陆备案号或豁免声明")
    require(contact["privacyURL"] != contact["supportURL"] and
            all("beta-" not in contact[key].lower() for key in ("privacyURL", "supportURL")),
            "请使用独立的正式隐私政策与支持页面")
    validate_urls(contact)
    if config["ExternalAI"]:
        require(contact.get("externalAIReviewed") is True, "启用外部 AI 前请复核模型范围、隐私和地区要求")
    return contact


def validate_urls(contact):
    for key in ("privacyURL", "supportURL"):
        require(isinstance(contact[key], str) and not any(x in contact[key] for x in ("$(", "${", chr(0))),
                "请检查链接字段")
        try:
            url = urlsplit(contact[key])
            host = (url.hostname or "").rstrip(".").lower()
            valid = bool(url.scheme == "https" and "." in host and url.username is None and url.password is None
                         and not url.query and not url.fragment and url.port in (None, 443)
                         and not re.search(r"[\s<>\\]", contact[key])
                         and not host.endswith((".test", ".invalid", ".local", ".example", ".localhost"))
                         and not any(host == x or host.endswith("." + x)
                                     for x in ("example.com", "example.org", "example.net")))
            try:
                valid &= ipaddress.ip_address(host).is_global
            except ValueError:
                valid &= all(part and not part.startswith("-") and not part.endswith("-")
                             for part in host.encode("idna").decode().split("."))
        except (ValueError, UnicodeError):
            valid = False
        require(valid, f"请填写正式、公开可访问的 HTTPS 地址 {key}")


def distribution_options(team):
    # Export locally first. Uploading an internally restricted beta cannot be undone.
    return dict(method="app-store-connect", destination="export", teamID=team, signingStyle="automatic",
                manageAppVersionAndBuildNumber=False, testFlightInternalTestingOnly=False, uploadSymbols=True)


def run_build(cmd, root):
    log = root / "build.log"
    with log.open("wb") as stream:
        result = subprocess.run(cmd, cwd=root, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        lines = log.read_text(errors="replace").splitlines()
        issues = [line for line in lines if "error:" in line.lower() or "failed" in line.lower()]
        raise SystemExit("\n".join(line[:500] for line in (issues or lines)[-20:]))


def build_mobile(root, config, contact, team=None):
    archive = root / "Release.xcarchive"
    signing = ["BRACKET_PUBLIC_TEAM=" + team] if team else ["CODE_SIGNING_ALLOWED=NO"]
    run_build(["xcodebuild", "-project", root / PROJECT, "-scheme", PHONE_NAME,
               "-configuration", "Release", "-destination", "generic/platform=iOS", "-jobs", "2",
               "-derivedDataPath", root / "Derived", "-archivePath", archive, *signing, "archive"], root)
    verify_mobile(archive / "Products/Applications", config, contact)
    if team:
        options = root / "ExportOptions.plist"
        write(options, distribution_options(team))
        run_build(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", root / "Export",
                   "-exportOptionsPlist", options], root)
        return root / "Export"


def check_ipa_paths(package):
    # Verify the archive structure before extraction, including when reviewing a previous export.
    with zipfile.ZipFile(package) as archive:
        seen = set()
        for entry in archive.infolist():
            name = Path(entry.filename)
            kind = stat.S_IFMT(entry.external_attr >> 16)
            require(not name.is_absolute() and ".." not in name.parts and name.parts and
                    kind in (0, stat.S_IFDIR, stat.S_IFREG) and name not in seen, "归档含有非预期路径")
            seen.add(name)
        require(any(name.parts[0] == "Payload" for name in seen), "找不到 App Store 载荷")


def verify_export(folder, root, config, contact, team):
    ipas = list(folder.glob("*.ipa"))
    require(len(ipas) == 1 and not ipas[0].is_symlink(), "需要唯一的公开版 IPA 文件")
    require(read(folder / "PublicExport.plist") == distribution_options(team), "导出选项不匹配，拒绝内部测试包")
    if (folder / "ExportOptions.plist").exists():
        actual = read(folder / "ExportOptions.plist")
        require(not actual.get("testFlightInternalTestingOnly") and actual.get("method") == "app-store-connect",
                "Xcode 导出结果仅适用于内部测试或不属于 App Store")
    payload = root / "unpacked"
    check_ipa_paths(ipas[0])
    subprocess.run(["ditto", "-x", "-k", ipas[0], payload], check=True)
    require(not any(p.is_symlink() for p in payload.rglob("*")), "归档含有非预期的链接")
    verify_mobile(payload / "Payload", config, contact, team)
    return ipas[0]


def deliver(package, upload):
    key = os.getenv("BRACKET_ASC_KEY_ID", "")
    issuer = os.getenv("BRACKET_ASC_ISSUER_ID", "")
    require(re.fullmatch(r"[A-Z0-9]{10}", key) and re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", issuer),
            "需要在本机配置 App Store Connect API 认证，不要把密钥放入仓库。")
    auth = ["--api-key", key, "--api-issuer", issuer]
    subprocess.run(["xcrun", "altool", "--validate-app", package, *auth], check=True)
    if upload:
        subprocess.run(["xcrun", "altool", "--upload-package", package, "--wait", *auth], check=True)


def describe(config, contact):
    print(f"括号清单 {config['MarketingVersion']} ({config['Build']}) · 个人开发者 · 免费")
    print("拟首发地区", "、".join(STOREFRONTS[code] for code in config["Territories"]))
    print("公开版", PHONE, MAC, CLOUD, sep="\n  ")
    print("智能助手", "默认本机，可选自带 API Key 直连" if config["ExternalAI"] else "仅本机")
    print("请在 App Store Connect 核对仅美国、免费及团队信息。")
    if not contact:
        print("尚未提供发行资料。离线检查可继续，不能签名导出或上传。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("plan", "check", "export", "validate", "upload"))
    parser.add_argument("--target", choices=("all", "phone", "mac"), help="check 默认构建手机、手表和 Mac")
    parser.add_argument("--metadata", type=Path, help="仓库外的发行信息 JSON")
    parser.add_argument("--package", type=Path, help="export 的新目录，或 validate / upload 的输入目录")
    args = parser.parse_args()
    config = settings()
    contact = None
    if args.metadata:
        path = args.metadata.expanduser().resolve()
        require(not path.is_relative_to(ROOT), "发行信息保存在仓库外")
        contact = validate_contact(json.loads(path.read_text()), config)
    describe(config, contact)
    signed = args.action in ("export", "validate", "upload")
    require(not args.target or args.action == "check", "--target 仅用于本地检查")
    require(not args.package or signed, "--package 只用于正式分发")
    team = None
    if signed:
        require(contact and args.package, "需明确指定 --metadata、--package。不会自动创建账号、标识或描述文件。")
        require_line("release/1.0")
        folder = args.package.expanduser().resolve()
        require(not folder.is_relative_to(ROOT), "分发包请放在仓库外")
        from cloud_project import paid_team
        team = paid_team()
        require(team == contact.get("teamID"), "请确认本机使用的付费开发团队与发行信息一致")
        if args.action == "export":
            require(not folder.exists(), "不可覆盖已有分发包")
            require(not subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT), "请先完成代码验收和提交")
    with tempfile.TemporaryDirectory(prefix="bracket-public-") as temp:
        root = Path(temp)
        if args.action in ("validate", "upload"):
            package = verify_export(folder, root, config, contact, team)
            deliver(package, upload=args.action == "upload")
            return
        stage(root)
        prepare_plists(root, config, contact)
        prepare_project(root, config)
        validate_project(root)
        print("通过 临时工程、六份隐私清单与权限配置", flush=True)
        if args.action == "plan":
            return
        if args.target != "mac":
            print("正在归档 iPhone、Apple Watch 及扩展…", flush=True)
            exported = build_mobile(root, config, contact, team)
            if team:
                # Xcode may add unrelated inferred options to the summary.
                # Preserve the actual input options alongside the package, not those inferred defaults.
                shutil.copyfile(root / "ExportOptions.plist", exported / "PublicExport.plist")
                verify_export(exported, root, config, contact, team)
                shutil.copytree(exported, folder)
                shutil.copytree(root / "Release.xcarchive", folder / "Release.xcarchive", symlinks=True)
                print("本地导出成功，尚未上传")
                return
        if args.target != "phone":
            print("正在构建 Mac 公开版…", flush=True)
            output = root / "out"
            run_build(["zsh", root / "scripts/build-macos.zsh", output, "--public-cn"], root)
            verify_mac(output, config, contact)
        print("离线检查完成。未安装、未上传、未改动个人版。")


if __name__ == "__main__":
    main()
