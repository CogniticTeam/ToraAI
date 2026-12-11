#!/usr/bin/env python3
"""Run the real SwiftUI views with isolated HTTP/credential fixtures, never a production login bypass.

The iPad simulator exercises expanded-phone policy; it cannot certify Duo's physical status capsule.
"""
import argparse
import json
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser()
parser.add_argument("--destination", default="platform=iOS Simulator,name=iPad mini (A17 Pro)")
parser.add_argument("--only-testing", action="append", default=[], help="Run only a test identifier such as InteractionTests/SidebarUITests/testComposerOuterWhitespaceDismissesKeyboard")
parser.add_argument("--keep-recordings", action="store_true", help="Keep native UI screen recordings, including successful tests")
args = parser.parse_args()
source = pathlib.Path(__file__).resolve().parent
subprocess.run(["bash", str(source / "prepare-qq-sdk.sh")], check=True)
workspace = pathlib.Path(tempfile.mkdtemp(prefix="tora-interaction-"))
shutil.copytree(source / ".qq-sdk", workspace / ".qq-sdk")
shutil.copytree(source / "Covey", workspace / "Covey")
shutil.copytree(source / "Covey.xcodeproj", workspace / "Covey.xcodeproj")
shutil.copytree(source / "Configuration", workspace / "Configuration")
for folder in ["Shared", "CoveyWidgets", "CoveyShare", "scripts"]:
    shutil.copytree(source / folder, workspace / folder)
shutil.copyfile(source / "InteractionTests/FixtureApp.swift", workspace / "Covey/CoveyApp.swift")
test_dir = workspace / "InteractionTests"
test_dir.mkdir()
shutil.copyfile(source / "InteractionTests/SidebarUITests.swift", test_dir / "SidebarUITests.swift")

# Only the temporary test host treats a tablet's full window as an expanded phone.
probe = workspace / "Covey/WindowGeometryReader.swift"
probe.write_text(probe.read_text().replace(
    "isPhone: UIDevice.current.userInterfaceIdiom == .phone || window.traitCollection.userInterfaceIdiom == .phone,",
    "isPhone: true, // Isolated expanded-phone interaction fixture"))

project = workspace / "Covey.xcodeproj/project.pbxproj"
data = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(project)]))
objects = data["objects"]
app = "A10000000000000000000006"
root = objects[data["rootObject"]]
host_entitlements = workspace / "InteractionHost.entitlements"
host_identity = "TORAUI0000.com.cogniticteam.tora.interactionhost"
host_entitlements.write_bytes(plistlib.dumps({
    "application-identifier": host_identity,
    "keychain-access-groups": [host_identity],
    "com.apple.developer.team-identifier": "TORAUI0000",
    "com.apple.security.application-groups": ["group.com.cogniticteam.tora"],
    "get-task-allow": True,
}))
for obj in objects.values():
    settings = obj.get("buildSettings", {})
    if "PRODUCT_BUNDLE_IDENTIFIER" in settings:
        # Extensions keep their suffix so they stay nested under the host's bundle identifier.
        suffix = settings["PRODUCT_BUNDLE_IDENTIFIER"].removeprefix("com.cogniticteam.tora")
        settings["PRODUCT_BUNDLE_IDENTIFIER"] = "com.cogniticteam.tora.interactionhost" + suffix
        # An isolated ad-hoc simulator identity is needed to exercise the real Keychain.
        # No developer certificate, provisioning update, or production access group is used.
        settings["CODE_SIGNING_ALLOWED"] = "YES"
        settings["CODE_SIGN_IDENTITY"] = "-"
        settings["CODE_SIGN_STYLE"] = "Manual"
        settings["DEVELOPMENT_TEAM"] = ""
        if suffix:
            # The share extension keeps only its App Group entitlement; the widget extension needs none.
            if "CODE_SIGN_ENTITLEMENTS" in settings:
                settings["CODE_SIGN_ENTITLEMENTS"] = str(workspace / "Configuration/CoveyShare.entitlements")
        else:
            settings["CODE_SIGN_ENTITLEMENTS"] = str(host_entitlements)
            settings["INFOPLIST_KEY_CFBundleDisplayName"] = "Covey UI Test"

def add(number, value):
    key = f"B{number:023X}"
    objects[key] = value
    return key

product = add(1, {"isa": "PBXFileReference", "explicitFileType": "wrapper.cfbundle", "path": "InteractionTests.xctest", "sourceTree": "BUILT_PRODUCTS_DIR"})
group = add(2, {"isa": "PBXFileSystemSynchronizedRootGroup", "path": "InteractionTests", "sourceTree": "<group>"})
sources = add(3, {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
frameworks = add(4, {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
settings = {"GENERATE_INFOPLIST_FILE": "YES", "PRODUCT_BUNDLE_IDENTIFIER": "com.cogniticteam.tora.interactiontests", "PRODUCT_NAME": "$(TARGET_NAME)", "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "26.0", "TARGETED_DEVICE_FAMILY": "1,2", "SWIFT_VERSION": "5.0", "TEST_TARGET_NAME": "Covey", "CODE_SIGNING_ALLOWED": "YES", "CODE_SIGN_IDENTITY": "-", "CODE_SIGN_STYLE": "Manual", "DEVELOPMENT_TEAM": ""}
configs = [add(i, {"isa": "XCBuildConfiguration", "name": name, "buildSettings": settings.copy()}) for i, name in [(5, "Debug"), (6, "Release")]]
config_list = add(7, {"isa": "XCConfigurationList", "buildConfigurations": configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Debug"})
proxy = add(8, {"isa": "PBXContainerItemProxy", "containerPortal": data["rootObject"], "proxyType": 1, "remoteGlobalIDString": app, "remoteInfo": "Covey"})
dependency = add(9, {"isa": "PBXTargetDependency", "target": app, "targetProxy": proxy})
target = add(10, {"isa": "PBXNativeTarget", "buildConfigurationList": config_list, "buildPhases": [sources, frameworks], "buildRules": [], "dependencies": [dependency], "fileSystemSynchronizedGroups": [group], "name": "InteractionTests", "productName": "InteractionTests", "productReference": product, "productType": "com.apple.product-type.bundle.ui-testing"})
root["targets"].append(target)
root["attributes"]["TargetAttributes"][target] = {"CreatedOnToolsVersion": "27.2", "TestTargetID": app}
objects[root["mainGroup"]]["children"].append(group)
objects[root["productRefGroup"]]["children"].append(product)
project.write_bytes(plistlib.dumps(data))
scheme = workspace / "Covey.xcodeproj/xcshareddata/xcschemes/Covey.xcscheme"
xml = ET.parse(scheme)
if args.keep_recordings:
    xml.find("TestAction").set("systemAttachmentLifetime", "keepAlways")
    xml.find("TestAction").set("preferredScreenCaptureFormat", "screenRecording")
testables = ET.SubElement(xml.find("TestAction"), "Testables")
test = ET.SubElement(testables, "TestableReference", {"skipped": "NO"})
ET.SubElement(test, "BuildableReference", {"BuildableIdentifier": "primary", "BlueprintIdentifier": target, "BuildableName": "InteractionTests.xctest", "BlueprintName": "InteractionTests", "ReferencedContainer": "container:Covey.xcodeproj"})
xml.write(scheme, encoding="UTF-8", xml_declaration=True)
print(f"Isolated native UI test workspace: {workspace}", flush=True)
subprocess.run(["xcodebuild", "test", "-project", str(workspace / "Covey.xcodeproj"), "-scheme", "Covey", "-destination", args.destination, "-derivedDataPath", str(workspace / "build"), "-resultBundlePath", str(workspace / "results.xcresult"), "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"] + ["-only-testing:" + name for name in args.only_testing], check=True)
