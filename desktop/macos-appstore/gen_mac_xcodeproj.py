#!/usr/bin/env python3
"""Generate desktop/macos-appstore/SpikeConnectMac.xcodeproj for Mac App Store / macOS TestFlight."""
import hashlib
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
TAURI_CONF = HERE.parent / "src-tauri" / "tauri.conf.json"
VERSION = json.loads(TAURI_CONF.read_text())["version"]
PROJ_DIR = HERE / "SpikeConnectMac.xcodeproj"
SCHEME_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def generate():
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEME_DIR.mkdir(parents=True, exist_ok=True)

    ID_PROJECT = uid("mac:project")
    ID_MAIN_GROUP = uid("mac:group:main")
    ID_PRODUCTS_GROUP = uid("mac:group:products")
    ID_TARGET = uid("mac:target:app")
    ID_PRODUCT = uid("mac:product:app")

    ID_MAIN_C_REF = uid("mac:file:main.c")
    ID_MAIN_C_BUILD = uid("mac:build:main.c")
    ID_ASSETS_REF = uid("mac:file:Assets.xcassets")
    ID_ASSETS_BUILD = uid("mac:build:Assets.xcassets")
    ID_INFO_PLIST_REF = uid("mac:file:Info.plist")
    ID_ENTITLEMENTS_REF = uid("mac:file:entitlements.mas.plist")

    ID_SOURCES_PHASE = uid("mac:phase:sources")
    ID_RESOURCES_PHASE = uid("mac:phase:resources")
    ID_EMBED_RUST_PHASE = uid("mac:phase:embed_rust")

    ID_PROJ_CFG_LIST = uid("mac:cfglist:project")
    ID_PROJ_DEBUG = uid("mac:cfg:project:debug")
    ID_PROJ_RELEASE = uid("mac:cfg:project:release")

    ID_TARGET_CFG_LIST = uid("mac:cfglist:target")
    ID_TARGET_DEBUG = uid("mac:cfg:target:debug")
    ID_TARGET_RELEASE = uid("mac:cfg:target:release")

    copy_script = (
        r'set -euo pipefail\n'
        r'RUST_BIN=\"${SRCROOT}/../src-tauri/target/universal-apple-darwin/release/spike-desktop-mas\"\n'
        r'if [ ! -f \"$RUST_BIN\" ]; then\n'
        r'  echo \"error: Missing Universal MAS binary at $RUST_BIN\" >&2\n'
        r'  exit 1\n'
        r'fi\n'
        r'cp \"$RUST_BIN\" \"${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}\"\n'
        r'chmod +x \"${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}\"\n'
    )

    pbx = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
\t\t{ID_MAIN_C_BUILD} /* main.c in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_MAIN_C_REF} /* main.c */; }};
\t\t{ID_ASSETS_BUILD} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {ID_ASSETS_REF} /* Assets.xcassets */; }};
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
\t\t{ID_PRODUCT} /* Spike Connect.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "Spike Connect.app"; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{ID_MAIN_C_REF} /* main.c */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.c.c; path = main.c; sourceTree = "<group>"; }};
\t\t{ID_ASSETS_REF} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>"; }};
\t\t{ID_INFO_PLIST_REF} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; }};
\t\t{ID_ENTITLEMENTS_REF} /* entitlements.mas.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = "../src-tauri/entitlements.mas.plist"; sourceTree = "<group>"; }};
/* End PBXFileReference section */

/* Begin PBXGroup section */
\t\t{ID_MAIN_GROUP} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ID_MAIN_C_REF} /* main.c */,
\t\t\t\t{ID_ASSETS_REF} /* Assets.xcassets */,
\t\t\t\t{ID_INFO_PLIST_REF} /* Info.plist */,
\t\t\t\t{ID_ENTITLEMENTS_REF} /* entitlements.mas.plist */,
\t\t\t\t{ID_PRODUCTS_GROUP} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_PRODUCTS_GROUP} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ID_PRODUCT} /* Spike Connect.app */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{ID_TARGET} /* SpikeConnectMac */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ID_TARGET_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnectMac" */;
\t\t\tbuildPhases = (
\t\t\t\t{ID_SOURCES_PHASE} /* Sources */,
\t\t\t\t{ID_RESOURCES_PHASE} /* Resources */,
\t\t\t\t{ID_EMBED_RUST_PHASE} /* Embed Universal Rust Tauri Binary */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = SpikeConnectMac;
\t\t\tproductName = "Spike Connect";
\t\t\tproductReference = {ID_PRODUCT} /* Spike Connect.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{ID_PROJECT} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{ID_TARGET} = {{
\t\t\t\t\t\tProvisioningStyle = Automatic;
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {ID_PROJ_CFG_LIST} /* Build configuration list for PBXProject "SpikeConnectMac" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {ID_MAIN_GROUP};
\t\t\tproductRefGroup = {ID_PRODUCTS_GROUP} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{ID_TARGET} /* SpikeConnectMac */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{ID_RESOURCES_PHASE} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ID_ASSETS_BUILD} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXShellScriptBuildPhase section */
\t\t{ID_EMBED_RUST_PHASE} /* Embed Universal Rust Tauri Binary */ = {{
\t\t\tisa = PBXShellScriptBuildPhase;
\t\t\talwaysOutOfDate = 1;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\tinputPaths = (
\t\t\t);
\t\t\tname = "Embed Universal Rust Tauri Binary";
\t\t\toutputPaths = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t\tshellPath = /bin/bash;
\t\t\tshellScript = "{copy_script}";
\t\t}};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{ID_SOURCES_PHASE} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ID_MAIN_C_BUILD} /* main.c in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
\t\t{ID_PROJ_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tARCHS = "arm64 x86_64";
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 12.0;
\t\t\t\tONLY_ACTIVE_ARCH = NO;
\t\t\t\tSDKROOT = macosx;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_PROJ_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tARCHS = "arm64 x86_64";
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 12.0;
\t\t\t\tONLY_ACTIVE_ARCH = NO;
\t\t\t\tSDKROOT = macosx;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ID_TARGET_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = "../src-tauri/entitlements.mas.plist";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tENABLE_APP_SANDBOX = YES;
\t\t\t\tENABLE_HARDENED_RUNTIME = YES;
\t\t\t\tINFOPLIST_FILE = Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "@executable_path/../Frameworks";
\t\t\t\tMARKETING_VERSION = {VERSION};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect;
\t\t\t\tPRODUCT_NAME = "Spike Connect";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_TARGET_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = "../src-tauri/entitlements.mas.plist";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tENABLE_APP_SANDBOX = YES;
\t\t\t\tENABLE_HARDENED_RUNTIME = YES;
\t\t\t\tINFOPLIST_FILE = Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "@executable_path/../Frameworks";
\t\t\t\tMARKETING_VERSION = {VERSION};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect;
\t\t\t\tPRODUCT_NAME = "Spike Connect";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{ID_PROJ_CFG_LIST} /* Build configuration list for PBXProject "SpikeConnectMac" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_PROJ_DEBUG} /* Debug */,
\t\t\t\t{ID_PROJ_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ID_TARGET_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnectMac" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_TARGET_DEBUG} /* Debug */,
\t\t\t\t{ID_TARGET_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {ID_PROJECT} /* Project object */;
}}
"""
    (PROJ_DIR / "project.pbxproj").write_text(pbx)

    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{ID_TARGET}" BuildableName = "Spike Connect.app" BlueprintName = "SpikeConnectMac" ReferencedContainer = "container:SpikeConnectMac.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
"""
    (SCHEME_DIR / "SpikeConnectMac.xcscheme").write_text(scheme)
    print(f"Generated {PROJ_DIR} (version={VERSION}, team=7C6MVG63ZN)")


if __name__ == "__main__":
    generate()
