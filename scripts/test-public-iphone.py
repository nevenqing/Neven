"""Exercise the staged public app (not a fixture) on a new iPhone simulator."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import public_release as release


def add_ui_target(root):
    project = root / release.PROJECT
    path = project / "project.pbxproj"
    data = release.read(path)
    objects = data["objects"]
    main = objects[data["rootObject"]]
    source = "PublicReleaseUI"
    app = next(t for t in main["targets"] if objects[t]["name"] == release.PHONE_NAME)
    shutil.copyfile(release.ROOT / "Tests" / (source + ".swift"), root / "iOS" / (source + ".swift"))

    def put(isa, **kwargs):
        key = f"CC{len(objects)+1:022X}"
        assert key not in objects
        objects[key] = dict(isa=isa, **kwargs)
        return key

    file = put("PBXFileReference", path=source + ".swift", sourceTree="SOURCE_ROOT", lastKnownFileType="sourcecode.swift")
    product = put("PBXFileReference", path=source + ".xctest", sourceTree="BUILT_PRODUCTS_DIR",
                  explicitFileType="wrapper.cfbundle")
    objects[main["mainGroup"]]["children"].extend([file, product])
    phases = [put("PBX" + name + "BuildPhase", buildActionMask="2147483647",
                  files=files, runOnlyForDeploymentPostprocessing="0")
              for name, files in [("Sources", [put("PBXBuildFile", fileRef=file)]), ("Frameworks", []), ("Resources", [])]]
    settings = dict(PRODUCT_NAME=source, PRODUCT_BUNDLE_IDENTIFIER=release.BASE + ".uitests", SWIFT_VERSION="5.0",
                    GENERATE_INFOPLIST_FILE="YES", TEST_TARGET_NAME=release.PHONE_NAME, TARGETED_DEVICE_FAMILY="1",
                    ALWAYS_SEARCH_USER_PATHS="NO", SUPPORTED_PLATFORMS="iphonesimulator")
    configs = [put("XCBuildConfiguration", name=name, buildSettings=settings) for name in ("Debug", "Release")]
    config = put("XCConfigurationList", buildConfigurations=configs, defaultConfigurationIsVisible="0",
                 defaultConfigurationName="Debug")
    proxy = put("PBXContainerItemProxy", containerPortal=data["rootObject"], proxyType="1",
                remoteGlobalIDString=app, remoteInfo=release.PHONE_NAME)
    test = put("PBXNativeTarget", name=source, productName=source, productReference=product,
               buildConfigurationList=config, buildPhases=phases, productType="com.apple.product-type.bundle.ui-testing",
               dependencies=[put("PBXTargetDependency", target=app, targetProxy=proxy)])
    main["targets"].append(test)
    main.setdefault("attributes", {}).setdefault("TargetAttributes", {})[test] = {"TestTargetID": app}
    release.write(path, data)

    def ref(target, name):
        return (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" '
                f'BuildableName="{name}" BlueprintName="{objects[target]["name"]}" '
                f'ReferencedContainer="container:{project.name}"/>')

    phone = ref(app, "SuishouJi.app")
    tests = ref(test, source + ".xctest")
    (project / "xcshareddata/xcschemes/PublicUI.xcscheme").write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForArchiving="NO">{phone}</BuildActionEntry>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForArchiving="NO">{tests}</BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables>
<TestableReference skipped="NO" parallelizable="NO">{tests}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug"><BuildableProductRunnable runnableDebuggingMode="0">
{phone}</BuildableProductRunnable></LaunchAction></Scheme>""")


def run(root):
    config = release.settings()
    assert config["ExternalAI"] is True
    release.stage(root)
    release.prepare_project(root, config)
    release.prepare_plists(root, config, None)
    release.validate_project(root)
    add_ui_target(root)
    runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"]))["runtimes"]
    compatible = [x for x in runtimes if ".iOS-" in x["identifier"] and x["isAvailable"]
                  and int(x["version"].split(".")[0]) >= 26]
    if not compatible:
        raise SystemExit("需要安装 iOS 26 或更新版本的模拟器")
    runtime = min(compatible, key=lambda x: tuple(map(int, x["version"].split("."))))
    sim = ["xcrun", "simctl"]

    def perform(command, timeout):
        with (root / "log").open("wb") as f:
            result = subprocess.run(command, stdout=f, stderr=subprocess.STDOUT, cwd=root, timeout=timeout)
        lines = (root / "log").read_text(errors="replace").splitlines()
        if result.returncode:
            print("\n".join(s[:400] for s in lines if "error:" in s or " failed" in s)[-3300:])
            print("\n".join(s[:250] for s in lines[-35:]))
            raise SystemExit(result.returncode)
        print("\n".join(s for s in lines if "Test Case" in s or "TEST SUCCEEDED" in s), flush=True)

    # Finish compilation before the first boot. Some simulator runtimes start a
    # full metadata index on a blank phone, which can stall installation.
    print("单独编译公开版和测试程序", flush=True)
    cmd = ["xcodebuild", "-project", root / release.PROJECT, "-scheme", "PublicUI",
           "-derivedDataPath", root / "Derived", "-parallel-testing-enabled", "NO", "-jobs", "2"]
    perform([*cmd, "-destination", "generic/platform=iOS Simulator", "ONLY_ACTIVE_ARCH=YES",
             "ARCHS=arm64", "build-for-testing"], 900)
    products = root / "Derived/Build/Products/Debug-iphonesimulator"
    app = next(x for x in products.glob("*.app") if release.read(x / "Info.plist")["CFBundleIdentifier"] == release.PHONE)
    uid = subprocess.check_output([*sim, "create", "Bracket-Public-UI", "com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro",
                                   runtime["identifier"]], text=True).strip()
    try:
        print("新建空白模拟器，系统版本", runtime["version"], flush=True)
        perform([*sim, "bootstatus", uid, "-b"], 300)
        perform([*sim, "install", uid, app], 120)
        print("已安装公开版，测试首次打开、本机与自带密钥入口、保存、重启和查找", flush=True)
        perform([*cmd, "-destination", "platform=iOS Simulator,id=" + uid + ",arch=arm64",
                 "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "300",
                 "ONLY_ACTIVE_ARCH=YES", "ARCHS=arm64", "test-without-building"], 480)
    finally:
        subprocess.run([*sim, "shutdown", uid], stderr=subprocess.DEVNULL)
        subprocess.run([*sim, "delete", uid], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="bracket-public-ui-") as tmp:
        run(Path(tmp))
