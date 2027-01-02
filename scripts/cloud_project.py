"""Shared signing and source manifest for the private CloudKit helper and isolated pilot."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import os

ROOT = Path(__file__).resolve().parents[1]
CONTAINER = 'iCloud.com.neven.dotlist'
SHARED = ('CaptureStore CaptureMarkdown CaptureFolderSync CaptureBrowseCatalog ContextInsight '
          'LocalInsights Classifier CaptureDeadline TaskRecurrence MainlandChinaHolidays RecordAttachmentPicker').split()
SOURCES = ['Sources/Shared/' + n + '.swift' for n in SHARED] + [
    'Sources/macOS/IdeaSortPlan.swift', 'Sources/Cloud/CloudReplica.swift', 'Sources/Cloud/PrivateCloud.swift']


def paid_team():
    team = os.getenv('DOT_TEAM_ID')
    if not team:
        team = subprocess.run(['git', 'config', '--local', '--get', 'neven.cloudTeam'], cwd=ROOT,
                              capture_output=True, text=True).stdout.strip()
    if not re.fullmatch(r'[A-Z0-9]{10}', team or ''):
        raise RuntimeError('请设置本机的付费开发团队 DOT_TEAM_ID 或 git config --local neven.cloudTeam')
    return team


def verify_mobile(app, team):
    """Check the signed products, not just the requested capabilities."""
    main = "com.neven.dotlist.mobile"
    expected = {main + suffix for suffix in ("", ".today", ".share", ".watchkitapp", ".watchkitapp.widgets")}
    actual = set()
    for bundle in [app, *app.rglob("*.appex"), *app.rglob("*.app")]:
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        ident = info['CFBundleIdentifier']
        ent = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', bundle]))
        if (ident in actual or ent.get('com.apple.developer.team-identifier') != team or
                ent.get('application-identifier') != team + '.' + ident):
            raise RuntimeError('移动端签名身份不匹配')
        if ident in (main, main + '.share') and ent.get('com.apple.security.application-groups') != ['group.' + main + '.capture']:
            raise RuntimeError('分享扩展未连接到新应用')
        if ident == main and (ent.get('com.apple.developer.icloud-container-identifiers') != [CONTAINER] or
                              ent.get('com.apple.developer.icloud-services') != ['CloudKit'] or
                              ent.get('com.apple.developer.icloud-container-environment') != 'Production' or
                              not ent.get('aps-environment')):
            raise RuntimeError('手机端正式 CloudKit 权限缺失')
        if bool(ent.get('com.apple.developer.weatherkit')) != (ident == main):
            raise RuntimeError('WeatherKit 应仅授权给手机主应用')
        if ident.endswith('.watchkitapp') and info.get('WKCompanionAppBundleIdentifier') != main:
            raise RuntimeError('手表未配对到新应用')
        actual.add(ident)
    if actual != expected:
        raise RuntimeError('手机或手表扩展不完整')


def build(platform, root, team, trial, phone, *, public_trial=False):
    relay = trial is None
    if public_trial and (relay or platform not in ('mac', 'iphone')):
        raise ValueError("The public CloudKit trial must use a dedicated development zone")
    if relay and (platform != 'mac' or not team):
        raise ValueError("The cloud helper requires a provisioned Mac")
    name = 'CloudRelay' if relay else 'Pilot'
    config = 'Release' if relay else 'Debug'
    sources = SOURCES + (['Sources/CloudRelay/CloudRelayMain.swift', 'Sources/Shared/DiaryWeather.swift'] if relay else ['Tests/CloudTrialApp.swift'])
    mac = platform == 'mac'
    work = root / platform
    work.mkdir(parents=True, exist_ok=True)
    proj = work / (name + '.xcodeproj')
    proj.mkdir(exist_ok=True)
    bundle = 'com.neven.dotlist.sync' if relay else 'com.neven.dotlist.cloudtrial.' + platform
    container = CONTAINER
    if public_trial:
        from public_release import MAC, PHONE, CLOUD
        bundle = MAC if mac else PHONE
        container = CLOUD
        if container != 'iCloud.com.neven.bracketlist' or not bundle.startswith('com.neven.bracketlist.'):
            raise ValueError("Incorrect public CloudKit trial identity")
        sources.append('Sources/Shared/PublicEdition.swift')
    ent = {'com.apple.developer.icloud-container-identifiers': [container],
           'com.apple.developer.icloud-services': ['CloudKit'],
           'com.apple.developer.icloud-container-environment': 'Production' if relay else 'Development'}
    if relay:
        ent['com.apple.developer.weatherkit'] = True
    if mac and not relay:
        ent.update({'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True})
    push = not (mac and public_trial)
    if push:
        ent['com.apple.developer.aps-environment' if mac else 'aps-environment'] = 'development'
    (work / 'Pilot.entitlements').write_bytes(plistlib.dumps(ent))
    settings = dict(ALWAYS_SEARCH_USER_PATHS='NO', PRODUCT_NAME=name, PRODUCT_BUNDLE_IDENTIFIER=bundle,
                    SWIFT_VERSION='5.0', SWIFT_ACTIVE_COMPILATION_CONDITIONS='BRACKET_CLOUD',
                    GENERATE_INFOPLIST_FILE='YES', INFOPLIST_KEY_CFBundleDisplayName='括号同步验证',
                    CURRENT_PROJECT_VERSION='1', MARKETING_VERSION='1.0',
                    MACOSX_DEPLOYMENT_TARGET='14.0', IPHONEOS_DEPLOYMENT_TARGET='17.0',
                    CODE_SIGN_STYLE='Automatic', CODE_SIGN_ENTITLEMENTS='Pilot.entitlements',
                    SDKROOT='macosx' if mac else 'iphoneos', SWIFT_OPTIMIZATION_LEVEL='-Onone')
    if public_trial:
        # Connect only to Pilot-<UUID> via connectCloud. Do not enable automatic
        # subscription management or publish a helper for the normal record zone.
        settings.update(SWIFT_ACTIVE_COMPILATION_CONDITIONS='BRACKET_CLOUD BRACKET_PUBLIC_CN',
                        INFOPLIST_KEY_CFBundleDisplayName='括号内测验证')
    if relay:
        settings.update(INFOPLIST_KEY_LSUIElement='YES', INFOPLIST_KEY_CFBundleDisplayName='括号清单同步',
                        SWIFT_OPTIMIZATION_LEVEL='-O', SWIFT_ACTIVE_COMPILATION_CONDITIONS='BRACKET_CLOUD CLOUD_RELAY',
                        SWIFT_MODULE_NAME=name)
    if not mac:
        settings.update(TARGETED_DEVICE_FAMILY='1', INFOPLIST_KEY_UILaunchScreen_Generation='YES',
                        INFOPLIST_KEY_UIApplicationSceneManifest_Generation='YES')
    if team:
        settings['DEVELOPMENT_TEAM'] = team
    else:
        settings['CODE_SIGNING_ALLOWED'] = 'NO'
    # No pre-existing Xcode project, user preferences, data directories or extension IDs.
    objects = {}
    def obj(isa, **fields):
        ident = '%024X' % (len(objects) + 1)
        objects[ident] = dict(isa=isa, **fields)
        return ident
    def configs(opts):
        entry = obj('XCBuildConfiguration', name=config, buildSettings=opts)
        return obj('XCConfigurationList', buildConfigurations=[entry], defaultConfigurationName=config)
    if not relay:
        (work / 'Trial.swift').write_text('let trialID = "' + str(trial) + '"\n')
    for source in sources:
        shutil.copyfile(ROOT / source, work / Path(source).name)
    refs = [obj('PBXFileReference', path=Path(p).name, sourceTree='<group>', lastKnownFileType='sourcecode.swift')
            for p in sources + ([] if relay else ['Trial.swift'])]
    phase = obj('PBXSourcesBuildPhase', files=[obj('PBXBuildFile', fileRef=r) for r in refs],
                buildActionMask='2147483647', runOnlyForDeploymentPostprocessing='0')
    app = obj('PBXFileReference', path=name + '.app', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.application')
    target = obj('PBXNativeTarget', name=name, productName=name, productReference=app,
                 buildConfigurationList=configs(settings), buildPhases=[phase], dependencies=[],
                 productType='com.apple.product-type.application')
    group = obj('PBXGroup', children=refs + [app], sourceTree='<group>')
    capabilities = {'com.apple.iCloud': {'enabled': '1'}}
    if relay:
        capabilities['com.apple.WeatherKit'] = {'enabled': '1'}
    if push:
        capabilities['com.apple.Push'] = {'enabled': '1'}
    project = obj('PBXProject', mainGroup=group, targets=[target], projectDirPath='', projectRoot='',
                  compatibilityVersion='Xcode 14.0', buildConfigurationList=configs({}), developmentRegion='en',
                  attributes={'TargetAttributes': {target: {'SystemCapabilities': capabilities}}})
    pbx = dict(archiveVersion='1', objectVersion='56', classes={}, objects=objects, rootObject=project)
    (proj / 'project.pbxproj').write_bytes(plistlib.dumps(pbx))
    cmd = ['xcodebuild', '-project', str(proj), '-scheme', name, '-configuration', config,
           '-derivedDataPath', str(work / 'DD'), '-jobs', '3', 'COMPILER_INDEX_STORE_ENABLE=NO',
           '-destination', 'platform=macOS' if mac else ('platform=iOS,id=' + phone if phone else 'generic/platform=iOS')]
    if team:
        cmd += ['-allowProvisioningUpdates']
        if not public_trial:
            cmd += ['-allowProvisioningDeviceRegistration']
    subprocess.run(cmd + ['build'], check=True, cwd=work)
    product = work / 'DD/Build/Products' / (config if mac else 'Debug-iphoneos') / (name + '.app')
    if team:
        subprocess.run(['codesign', '--verify', '--strict', product], check=True)
        signed = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', product]))
        if (signed.get('com.apple.developer.team-identifier') != team or
                signed.get('application-identifier', signed.get('com.apple.application-identifier')) != team + '.' + bundle or
                any(signed.get(k) != v for k, v in ent.items())):
            raise RuntimeError('Unexpected CloudKit signing scope')
    print(platform, product, 'signed' if team else 'unsigned')
    return product


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    cli.add_argument('work', type=Path)
    cli.add_argument('output', type=Path)
    args = cli.parse_args()
    built = build('mac', args.work.resolve(), paid_team(), None, None)
    # The enclosing app may be rebuilt into the same work directory. Only
    # refresh our exact nested helper, never merge stale signed contents.
    if args.output.exists():
        if (args.output.resolve() != args.output.absolute() or args.output.name != "CloudRelay.app" or
                args.output.parent.name != "Helpers" or args.output.parent.parent.name != "Contents"):
            raise RuntimeError("意外的 CloudKit 组件输出路径")
        existing = plistlib.loads((args.output / "Contents/Info.plist").read_bytes())
        if existing.get("CFBundleIdentifier") != "com.neven.dotlist.sync":
            raise RuntimeError("CloudKit 组件标识与已有内容不符")
        shutil.rmtree(args.output)
    shutil.copytree(built, args.output, symlinks=True)
