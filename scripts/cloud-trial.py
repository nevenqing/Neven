"""Build two development-only pilots, never install or update the personal app."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[1]
CONTAINER = 'iCloud.com.neven.dotlist'
SHARED = ('CaptureStore CaptureMarkdown CaptureFolderSync CaptureBrowseCatalog ContextInsight '
          'LocalInsights Classifier CaptureDeadline TaskRecurrence MainlandChinaHolidays RecordAttachmentPicker').split()
SOURCES = ['Sources/Shared/' + n + '.swift' for n in SHARED] + [
    'Sources/macOS/IdeaSortPlan.swift', 'Sources/Cloud/CloudReplica.swift', 'Sources/Cloud/PrivateCloud.swift',
    'Tests/CloudTrialApp.swift']


def build(platform, root, team, trial, phone):
    mac = platform == 'mac'
    work = root / platform
    work.mkdir(parents=True, exist_ok=True)
    proj = work / 'Pilot.xcodeproj'
    proj.mkdir(exist_ok=True)
    bundle = 'com.neven.dotlist.cloudtrial.' + platform
    ent = {'com.apple.developer.icloud-container-identifiers': [CONTAINER],
           'com.apple.developer.icloud-services': ['CloudKit'],
           'com.apple.developer.icloud-container-environment': 'Development'}
    if mac:
        ent.update({'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True})
    ent['com.apple.developer.aps-environment' if mac else 'aps-environment'] = 'development'
    (work / 'Pilot.entitlements').write_bytes(plistlib.dumps(ent))
    settings = dict(ALWAYS_SEARCH_USER_PATHS='NO', PRODUCT_NAME='Pilot', PRODUCT_BUNDLE_IDENTIFIER=bundle,
                    SWIFT_VERSION='5.0', SWIFT_ACTIVE_COMPILATION_CONDITIONS='BRACKET_CLOUD',
                    GENERATE_INFOPLIST_FILE='YES', INFOPLIST_KEY_CFBundleDisplayName='括号同步验证',
                    CURRENT_PROJECT_VERSION='1', MARKETING_VERSION='1.0',
                    MACOSX_DEPLOYMENT_TARGET='14.0', IPHONEOS_DEPLOYMENT_TARGET='17.0',
                    CODE_SIGN_STYLE='Automatic', CODE_SIGN_ENTITLEMENTS='Pilot.entitlements',
                    SDKROOT='macosx' if mac else 'iphoneos', SWIFT_OPTIMIZATION_LEVEL='-Onone')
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
        config = obj('XCBuildConfiguration', name='Debug', buildSettings=opts)
        return obj('XCConfigurationList', buildConfigurations=[config], defaultConfigurationName='Debug')
    (work / 'Trial.swift').write_text('let trialID = "' + str(trial) + '"\n')
    for source in SOURCES:
        shutil.copyfile(ROOT / source, work / Path(source).name)
    refs = [obj('PBXFileReference', path=Path(p).name, sourceTree='<group>', lastKnownFileType='sourcecode.swift')
            for p in SOURCES + ['Trial.swift']]
    phase = obj('PBXSourcesBuildPhase', files=[obj('PBXBuildFile', fileRef=r) for r in refs],
                buildActionMask='2147483647', runOnlyForDeploymentPostprocessing='0')
    app = obj('PBXFileReference', path='Pilot.app', sourceTree='BUILT_PRODUCTS_DIR', explicitFileType='wrapper.application')
    target = obj('PBXNativeTarget', name='Pilot', productName='Pilot', productReference=app,
                 buildConfigurationList=configs(settings), buildPhases=[phase], dependencies=[],
                 productType='com.apple.product-type.application')
    group = obj('PBXGroup', children=refs + [app], sourceTree='<group>')
    project = obj('PBXProject', mainGroup=group, targets=[target], projectDirPath='', projectRoot='',
                  compatibilityVersion='Xcode 14.0', buildConfigurationList=configs({}), developmentRegion='en',
                  attributes={'TargetAttributes': {target: {'SystemCapabilities': {'com.apple.iCloud': {'enabled': '1'}, 'com.apple.Push': {'enabled': '1'}}}}})
    pbx = dict(archiveVersion='1', objectVersion='56', classes={}, objects=objects, rootObject=project)
    (proj / 'project.pbxproj').write_bytes(plistlib.dumps(pbx))
    cmd = ['xcodebuild', '-project', str(proj), '-scheme', 'Pilot', '-configuration', 'Debug',
           '-derivedDataPath', str(work / 'DD'), '-jobs', '3', 'COMPILER_INDEX_STORE_ENABLE=NO',
           '-destination', 'platform=macOS' if mac else ('platform=iOS,id=' + phone if phone else 'generic/platform=iOS')]
    if team:
        cmd += ['-allowProvisioningUpdates', '-allowProvisioningDeviceRegistration']
    subprocess.run(cmd + ['build'], check=True, cwd=work)
    product = work / 'DD/Build/Products' / ('Debug' if mac else 'Debug-iphoneos') / 'Pilot.app'
    if team:
        subprocess.run(['codesign', '--verify', '--strict', product], check=True)
        signed = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', product]))
        if (signed.get('com.apple.developer.team-identifier') != team or
                signed.get('application-identifier', signed.get('com.apple.application-identifier')) != team + '.' + bundle or
                any(signed.get(k) != v for k, v in ent.items())):
            raise RuntimeError('Unexpected pilot signing scope')
    print(platform, product, 'signed' if team else 'unsigned')


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    cli.add_argument('output', type=Path)
    cli.add_argument('--team')
    cli.add_argument('--phone')
    cli.add_argument('--platform', choices=['mac', 'iphone', 'both'], default='both')
    args = cli.parse_args()
    if args.team and not re.fullmatch('[A-Z0-9]{10}', args.team):
        cli.error('Use an Apple development Team ID')
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=False)
    run = uuid.uuid4()
    print('Isolated zone', run, flush=True)
    for platform in (['mac', 'iphone'] if args.platform == 'both' else [args.platform]):
        build(platform, directory, args.team, run, args.phone)
