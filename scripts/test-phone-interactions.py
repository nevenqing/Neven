#!/usr/bin/env python3
"""Run UI flows on a dedicated iPhone simulator. No production targets or accounts."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import threading
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

os.chdir(Path(__file__).resolve().parents[1])
if len(sys.argv) < 2:
    sys.exit("Usage: python3 scripts/test-phone-interactions.py SIMULATOR_UDID [testName ...]")
device = sys.argv[1]
inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
if not any(row["udid"] == device and "iPhone" in row.get("deviceTypeIdentifier", "")
           for runtime in inventory["devices"].values() for row in runtime):
    sys.exit("Please choose an available iPhone simulator")
base = Path(os.environ.get("PHONE_INTERACTIONS_OUT", "build/phone-interactions")) / "UITest"
base.mkdir(parents=True, exist_ok=True)
sources = base / "fixture-files.txt"
subprocess.run(["zsh", "-euc", 'out=$1; source scripts/stage-phone-fixture.zsh', "stage", str(base)],
               check=True, env={**os.environ, "FIXTURE_SOURCES_LIST": str(sources)})
class ReaderFixture(BaseHTTPRequestHandler):
    """A synthetic page and a deterministic missing-page response on loopback only."""
    def do_GET(self):
        if self.path != "/article":
            self.send_error(404)
            return
        page = b"<!doctype html><title>Reader</title><p>Fixture article</p>" + b"<p>Another paragraph</p>" * 45
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)


server = ThreadingHTTPServer(("127.0.0.1", 0), ReaderFixture)
threading.Thread(target=server.serve_forever, daemon=True).start()
tests = Path("Tests/PhoneInteractionFlow.swift").read_text().replace("__LOCAL_URL__", f"http://127.0.0.1:{server.server_port}")

shutil.copyfile("iOS/GestureShortcuts.plist", base / "GestureShortcuts.plist")
fixture_inputs = [Path("PhoneInboxView.swift"), Path("PhoneWatchVoiceInbox.swift"), Path("GestureShortcuts.plist")]
fixture_inputs += [Path(path).relative_to(base) for path in sources.read_text().splitlines()]
fixture_inputs += [Path("InboxSnapshots.app/MarkdownDocument.js"), Path("InboxSnapshots.app/markdown-it.min.js")]

# Use the production module images in native menus, just like the screenshot fixture.
shutil.copytree("iOS/NevenSymbols.xcassets", base / "NevenSymbols.xcassets", dirs_exist_ok=True)
for brand in ("FlowWeChat.imageset", "FlowLark.imageset",
              "ProviderDeepSeek.imageset", "ProviderQwen.imageset", "ProviderGLM.imageset"):
    shutil.copytree(Path("iOS/Assets.xcassets") / brand, base / "NevenSymbols.xcassets" / brand, dirs_exist_ok=True)
fixture_inputs.append(Path("NevenSymbols.xcassets"))

# Exercise the same static menu SpringBoard will read, without production
# background modes, app groups or URL handlers in the isolated test app.
manifest = plistlib.loads(Path("iOS/Phone-Info.plist").read_bytes())
items = manifest["UIApplicationShortcutItems"]
assert [item["UIApplicationShortcutItemTitle"] for item in items] == ["添加笔记", "添加任务", "添加收藏"]
(base / "HomeActions.plist").write_bytes(plistlib.dumps({"UIApplicationShortcutItems": items,
                                                           "UTExportedTypeDeclarations": manifest["UTExportedTypeDeclarations"]}))

make_movie = (not sys.argv[2:] or "testVideo" in sys.argv[2:]) and shutil.which("ffmpeg")
if make_movie:
    # Silent synthetic test pattern. No files from the user library are read.
    movie = Path("VideoFixture.mp4")
    subprocess.run(["ffmpeg", "-nostdin", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
                    "testsrc2=size=320x180:rate=12:duration=5", "-an", "-c:v", "libx264",
                    "-preset", "ultrafast", "-threads", "1", str(base / movie)], check=True)
    fixture_inputs.append(movie)
    tests = tests.replace("__MOVIE__", "ready")
(base / "WalkthroughUI.swift").write_text(tests)

# A simulator-only project lives in build/. It does not link the real recorder or
# install additional targets or entitlements in the user's Xcode project.
prj=base/'Audit.xcodeproj'
prj.mkdir(exist_ok=True)
objects={}
def put(kind,**kwargs):
    key=f'BE{len(objects)+1:022X}'
    objects[key]=dict(isa=kind,**kwargs)
    return key
def configs(settings):
    configurations=[put('XCBuildConfiguration',name=name,buildSettings=settings) for name in ['Debug','Release']]
    return put('XCConfigurationList',buildConfigurations=configurations,defaultConfigurationIsVisible='0',defaultConfigurationName="Debug")
defs=configs(dict(ALWAYS_SEARCH_USER_PATHS='NO',SWIFT_VERSION='5.0',IPHONEOS_DEPLOYMENT_TARGET='17.0',SDKROOT='iphoneos',SWIFT_OPTIMIZATION_LEVEL='-Onone',TARGETED_DEVICE_FAMILY='1',GENERATE_INFOPLIST_FILE='YES',CURRENT_PROJECT_VERSION='1',MARKETING_VERSION='1.0',SUPPORTED_PLATFORMS='iphonesimulator',SWIFT_ACTIVE_COMPILATION_CONDITIONS='PHONE_INBOX_SNAPSHOTS'))
files=[];products=[];targets=[]
group=put('PBXGroup',children=files,sourceTree='<group>')
files.append(put('PBXGroup',name='Products',children=products,sourceTree='<group>'))
project=put('PBXProject',buildConfigurationList=defs,developmentRegion='zh-Hans',knownRegions=['zh-Hans','en','Base'],mainGroup=group,productRefGroup=files[0],targets=targets,compatibilityVersion='Xcode 14.0',projectDirPath='',projectRoot='',attributes={})
for name,test in [('Walkthrough',False),('WalkthroughUI',True)]:
    product=name+('.xctest' if test else '.app')
    productID=put('PBXFileReference',explicitFileType='wrapper.cfbundle' if test else 'wrapper.application',path=product,sourceTree='BUILT_PRODUCTS_DIR')
    products.append(productID)
    src=[];res=[]
    inputs = [Path("WalkthroughUI.swift")] if test else fixture_inputs
    for path in inputs:
        f=put('PBXFileReference',lastKnownFileType={'.swift': 'sourcecode.swift', '.xcassets': 'folder.assetcatalog'}.get(path.suffix, 'text'),path=str(path),sourceTree='<group>')
        files.append(f)
        (src if path.suffix=='.swift' else res).append(put('PBXBuildFile',fileRef=f))
    phases=[put('PBX'+label+'BuildPhase',buildActionMask='2147483647',files=buildfiles,runOnlyForDeploymentPostprocessing='0') for label,buildfiles in [('Sources',src),('Frameworks',[]),('Resources',res)]]
    deps=[]
    settings=dict(PRODUCT_NAME='$(TARGET_NAME)',PRODUCT_BUNDLE_IDENTIFIER='org.suishouji.fixture.'+name)
    if test:
        proxy=put('PBXContainerItemProxy',containerPortal=project,proxyType='1',remoteGlobalIDString=targets[0],remoteInfo='Walkthrough')
        deps=[put('PBXTargetDependency',target=targets[0],targetProxy=proxy)]
        settings['TEST_TARGET_NAME']='Walkthrough'
    else:
        settings.update(INFOPLIST_FILE='HomeActions.plist',INFOPLIST_KEY_UIApplicationSceneManifest_Generation='YES',INFOPLIST_KEY_UILaunchScreen_Generation='YES')
    t=put('PBXNativeTarget',buildConfigurationList=configs(settings),buildPhases=phases,dependencies=deps,name=name,productName=name,productReference=productID,productType='com.apple.product-type.'+('bundle.ui-testing' if test else 'application'))
    targets.append(t)
objects[project]['attributes']={'TargetAttributes':{targets[1]:{'TestTargetID':targets[0]}}}
(prj/'project.pbxproj').write_text(json.dumps(dict(archiveVersion='1',classes={},objectVersion='56',objects=objects,rootObject=project)))
scheme=prj/'xcshareddata/xcschemes';scheme.mkdir(parents=True,exist_ok=True)
def ref(i):
    n=['Walkthrough','WalkthroughUI'][i]
    ext='app' if not i else 'xctest'
    return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{targets[i]}" BuildableName="{n}.{ext}" BlueprintName="{n}" ReferencedContainer="container:Audit.xcodeproj"/>'
(scheme/'Walkthrough.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{ref(0)}</BuildActionEntry>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{ref(1)}</BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO" parallelizable="NO">{ref(1)}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug"><BuildableProductRunnable runnableDebuggingMode="0">{ref(0)}</BuildableProductRunnable></LaunchAction>
</Scheme>''')

only = ["-only-testing:WalkthroughUI/WalkthroughUI/" + name for name in sys.argv[2:]]
result = subprocess.run(["xcodebuild", "ONLY_ACTIVE_ARCH=YES", "-project", str(prj),
                         "-scheme", "Walkthrough", "-destination", "platform=iOS Simulator,id=" + device,
                         "-derivedDataPath", str(base.parent / "DerivedData"),
                         "-parallel-testing-enabled", "NO", "-jobs", "3", *only, "test"])
server.shutdown()
server.server_close()
sys.exit(result.returncode)
