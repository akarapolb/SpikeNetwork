#!/usr/bin/env python3
"""Generate ios/SpikeConnect.xcodeproj cleanly and deterministically.

Targets:
- SpikeConnect (iOS / iPadOS SwiftUI app, links SpikeEngine.xcframework + embeds WebRTC.xcframework)
- SpikeNotificationService (UNNotificationServiceExtension, links SpikeEngine.xcframework)
- SpikeConnectTests (XCTest unit test bundle hosted in SpikeConnect)
"""
import hashlib
import os
from pathlib import Path

IOS_DIR = Path(__file__).resolve().parent
PROJ_DIR = IOS_DIR / "SpikeConnect.xcodeproj"
SCHEME_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"

SWIFT_SOURCES = [
    "SpikeConnect/App/SpikeConnectApp.swift",
    "SpikeConnect/Engine/Bridge.swift",
    "SpikeConnect/Engine/Models.swift",
    "SpikeConnect/Engine/KeychainLock.swift",
    "SpikeConnect/Engine/AppModel.swift",
    "SpikeConnect/Calls/CallManager.swift",
    "SpikeConnect/Calls/CallView.swift",
    "SpikeConnect/Push/PushManager.swift",
    "SpikeConnect/Theme/Theme.swift",
    "SpikeConnect/Theme/Components.swift",
    "SpikeConnect/Views/GateView.swift",
    "SpikeConnect/Views/MainTabView.swift",
    "SpikeConnect/Views/ChatsView.swift",
    "SpikeConnect/Views/ConversationView.swift",
    "SpikeConnect/Views/ContactsView.swift",
    "SpikeConnect/Views/GroupsView.swift",
    "SpikeConnect/Views/AgentsView.swift",
    "SpikeConnect/Views/DevicesView.swift",
    "SpikeConnect/Views/SettingsView.swift",
    "SpikeConnect/Views/QRScannerView.swift",
    "SpikeConnect/Views/BackupView.swift",
    "SpikeConnect/Views/OwnNotesView.swift",
]

NSE_SOURCES = [
    "SpikeNotificationService/NotificationService.swift",
]

TEST_SOURCES = [
    "SpikeConnectTests/SpikeConnectTests.swift",
]

RESOURCES = [
    ("SpikeConnect/Resources/Assets.xcassets", "folder.assetcatalog"),
    ("SpikeConnect/Resources/Fonts/geist_regular.ttf", "file"),
    ("SpikeConnect/Resources/Fonts/geist_medium.ttf", "file"),
    ("SpikeConnect/Resources/Fonts/geist_semibold.ttf", "file"),
    ("SpikeConnect/Resources/Fonts/geist_mono_regular.ttf", "file"),
    ("SpikeConnect/Resources/Fonts/geist_mono_medium.ttf", "file"),
]

XCFRAMEWORK_PATH = "Frameworks/SpikeEngine.xcframework"
WEBRTC_PATH = "Frameworks/WebRTC.xcframework"
INFO_PLIST_PATH = "SpikeConnect/App/Info.plist"
NSE_INFO_PLIST_PATH = "SpikeNotificationService/Info.plist"


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def generate():
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEME_DIR.mkdir(parents=True, exist_ok=True)

    has_webrtc = (IOS_DIR / WEBRTC_PATH).exists()

    ID_PROJECT = uid("project")
    ID_MAIN_GROUP = uid("group:main")
    ID_PRODUCTS_GROUP = uid("group:products")
    ID_FRAMEWORKS_GROUP = uid("group:frameworks")
    ID_APP_GROUP = uid("group:app")
    ID_NSE_GROUP = uid("group:nse")
    ID_TESTS_GROUP = uid("group:tests")
    ID_RESOURCES_GROUP = uid("group:resources")

    ID_APP_TARGET = uid("target:app")
    ID_NSE_TARGET = uid("target:nse")
    ID_TESTS_TARGET = uid("target:tests")

    ID_APP_PRODUCT = uid("product:app")
    ID_NSE_PRODUCT = uid("product:nse")
    ID_TESTS_PRODUCT = uid("product:tests")

    ID_APP_SOURCES_PHASE = uid("phase:app:sources")
    ID_APP_FRAMEWORKS_PHASE = uid("phase:app:frameworks")
    ID_APP_RESOURCES_PHASE = uid("phase:app:resources")
    ID_APP_EMBED_FW_PHASE = uid("phase:app:embed_frameworks")
    ID_APP_EMBED_EXT_PHASE = uid("phase:app:embed_extensions")

    ID_NSE_SOURCES_PHASE = uid("phase:nse:sources")
    ID_NSE_FRAMEWORKS_PHASE = uid("phase:nse:frameworks")
    ID_NSE_RESOURCES_PHASE = uid("phase:nse:resources")

    ID_TESTS_SOURCES_PHASE = uid("phase:tests:sources")
    ID_TESTS_FRAMEWORKS_PHASE = uid("phase:tests:frameworks")
    ID_TESTS_RESOURCES_PHASE = uid("phase:tests:resources")

    ID_TEST_DEPENDENCY = uid("dep:tests->app")
    ID_TEST_PROXY = uid("proxy:tests->app")
    ID_NSE_DEPENDENCY = uid("dep:app->nse")
    ID_NSE_PROXY = uid("proxy:app->nse")

    ID_PROJ_CFG_LIST = uid("cfglist:project")
    ID_PROJ_DEBUG = uid("cfg:project:debug")
    ID_PROJ_RELEASE = uid("cfg:project:release")

    ID_APP_CFG_LIST = uid("cfglist:app")
    ID_APP_DEBUG = uid("cfg:app:debug")
    ID_APP_RELEASE = uid("cfg:app:release")

    ID_NSE_CFG_LIST = uid("cfglist:nse")
    ID_NSE_DEBUG = uid("cfg:nse:debug")
    ID_NSE_RELEASE = uid("cfg:nse:release")

    ID_TESTS_CFG_LIST = uid("cfglist:tests")
    ID_TESTS_DEBUG = uid("cfg:tests:debug")
    ID_TESTS_RELEASE = uid("cfg:tests:release")

    ID_XCFRAMEWORK_REF = uid("fileref:xcframework")
    ID_XCFRAMEWORK_BF_APP = uid("buildfile:xcframework:app")
    ID_XCFRAMEWORK_BF_NSE = uid("buildfile:xcframework:nse")

    ID_WEBRTC_REF = uid("fileref:webrtc")
    ID_WEBRTC_BF_APP = uid("buildfile:webrtc:app")
    ID_WEBRTC_EMBED_BF = uid("buildfile:webrtc:embed")

    ID_NSE_EMBED_BF = uid("buildfile:nse:embed")

    ID_INFO_PLIST_REF = uid("fileref:infoplist")
    ID_NSE_INFO_PLIST_REF = uid("fileref:nse:infoplist")

    file_refs = []
    build_files = []

    def add_sources(paths, tag):
        bfs, refs = [], []
        for rel in paths:
            fref = uid(f"fileref:{rel}")
            bf = uid(f"buildfile:{tag}:{rel}")
            name = os.path.basename(rel)
            file_refs.append(
                f'\t\t{fref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = "<group>"; }};'
            )
            build_files.append(
                f'\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
            )
            bfs.append((bf, name))
            refs.append((fref, name))
        return bfs, refs

    app_source_bfs, app_source_refs = add_sources(SWIFT_SOURCES, "app")
    nse_source_bfs, nse_source_refs = add_sources(NSE_SOURCES, "nse")
    test_source_bfs, test_source_refs = add_sources(TEST_SOURCES, "tests")

    res_bfs, res_refs = [], []
    for rel, ftype in RESOURCES:
        fref = uid(f"fileref:{rel}")
        bf = uid(f"buildfile:{rel}")
        name = os.path.basename(rel)
        file_refs.append(
            f'\t\t{fref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; name = "{name}"; path = "{rel}"; sourceTree = "<group>"; }};'
        )
        build_files.append(
            f'\t\t{bf} /* {name} in Resources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
        )
        res_bfs.append((bf, name))
        res_refs.append((fref, name))

    file_refs.append(
        f'\t\t{ID_INFO_PLIST_REF} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = "{INFO_PLIST_PATH}"; sourceTree = "<group>"; }};'
    )
    file_refs.append(
        f'\t\t{ID_NSE_INFO_PLIST_REF} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = "{NSE_INFO_PLIST_PATH}"; sourceTree = "<group>"; }};'
    )
    file_refs.append(
        f'\t\t{ID_XCFRAMEWORK_REF} /* SpikeEngine.xcframework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; name = SpikeEngine.xcframework; path = "{XCFRAMEWORK_PATH}"; sourceTree = "<group>"; }};'
    )
    if has_webrtc:
        file_refs.append(
            f'\t\t{ID_WEBRTC_REF} /* WebRTC.xcframework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; name = WebRTC.xcframework; path = "{WEBRTC_PATH}"; sourceTree = "<group>"; }};'
        )

    file_refs.append(
        f'\t\t{ID_APP_PRODUCT} /* SpikeConnect.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = SpikeConnect.app; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )
    file_refs.append(
        f'\t\t{ID_NSE_PRODUCT} /* SpikeNotificationService.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = SpikeNotificationService.appex; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )
    file_refs.append(
        f'\t\t{ID_TESTS_PRODUCT} /* SpikeConnectTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = SpikeConnectTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )

    build_files.append(
        f'\t\t{ID_XCFRAMEWORK_BF_APP} /* SpikeEngine.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {ID_XCFRAMEWORK_REF} /* SpikeEngine.xcframework */; }};'
    )
    build_files.append(
        f'\t\t{ID_XCFRAMEWORK_BF_NSE} /* SpikeEngine.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {ID_XCFRAMEWORK_REF} /* SpikeEngine.xcframework */; }};'
    )
    build_files.append(
        f'\t\t{ID_NSE_EMBED_BF} /* SpikeNotificationService.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {ID_NSE_PRODUCT} /* SpikeNotificationService.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};'
    )
    if has_webrtc:
        build_files.append(
            f'\t\t{ID_WEBRTC_BF_APP} /* WebRTC.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {ID_WEBRTC_REF} /* WebRTC.xcframework */; }};'
        )
        build_files.append(
            f'\t\t{ID_WEBRTC_EMBED_BF} /* WebRTC.xcframework in Embed Frameworks */ = {{isa = PBXBuildFile; fileRef = {ID_WEBRTC_REF} /* WebRTC.xcframework */; settings = {{ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy, ); }}; }};'
        )

    def fmt_list(items, suffix=""):
        return "\n".join(f"\t\t\t\t{i} /* {n}{suffix} */," for i, n in items)

    app_fw_files = [(ID_XCFRAMEWORK_BF_APP, "SpikeEngine.xcframework")]
    fw_group_children = [(ID_XCFRAMEWORK_REF, "SpikeEngine.xcframework")]
    embed_fw_files = []
    if has_webrtc:
        app_fw_files.append((ID_WEBRTC_BF_APP, "WebRTC.xcframework"))
        fw_group_children.append((ID_WEBRTC_REF, "WebRTC.xcframework"))
        embed_fw_files.append((ID_WEBRTC_EMBED_BF, "WebRTC.xcframework"))

    pbxproj = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{ID_TEST_PROXY} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {ID_PROJECT} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {ID_APP_TARGET};
\t\t\tremoteInfo = SpikeConnect;
\t\t}};
\t\t{ID_NSE_PROXY} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {ID_PROJECT} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {ID_NSE_TARGET};
\t\t\tremoteInfo = SpikeNotificationService;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
\t\t{ID_APP_EMBED_FW_PHASE} /* Embed Frameworks */ = {{
\t\t\tisa = PBXCopyFilesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tdstPath = "";
\t\t\tdstSubfolderSpec = 10;
\t\t\tfiles = (
{fmt_list(embed_fw_files, " in Embed Frameworks")}
\t\t\t);
\t\t\tname = "Embed Frameworks";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_APP_EMBED_EXT_PHASE} /* Embed Foundation Extensions */ = {{
\t\t\tisa = PBXCopyFilesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tdstPath = "";
\t\t\tdstSubfolderSpec = 13;
\t\t\tfiles = (
\t\t\t\t{ID_NSE_EMBED_BF} /* SpikeNotificationService.appex in Embed Foundation Extensions */,
\t\t\t);
\t\t\tname = "Embed Foundation Extensions";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{ID_APP_FRAMEWORKS_PHASE} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{fmt_list(app_fw_files, " in Frameworks")}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_NSE_FRAMEWORKS_PHASE} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ID_XCFRAMEWORK_BF_NSE} /* SpikeEngine.xcframework in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_TESTS_FRAMEWORKS_PHASE} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{ID_MAIN_GROUP} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ID_APP_GROUP} /* SpikeConnect */,
\t\t\t\t{ID_NSE_GROUP} /* SpikeNotificationService */,
\t\t\t\t{ID_TESTS_GROUP} /* SpikeConnectTests */,
\t\t\t\t{ID_FRAMEWORKS_GROUP} /* Frameworks */,
\t\t\t\t{ID_PRODUCTS_GROUP} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_APP_GROUP} /* SpikeConnect */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{fmt_list(app_source_refs)}
\t\t\t\t{ID_INFO_PLIST_REF} /* Info.plist */,
\t\t\t\t{ID_RESOURCES_GROUP} /* Resources */,
\t\t\t);
\t\t\tname = SpikeConnect;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_NSE_GROUP} /* SpikeNotificationService */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{fmt_list(nse_source_refs)}
\t\t\t\t{ID_NSE_INFO_PLIST_REF} /* Info.plist */,
\t\t\t);
\t\t\tname = SpikeNotificationService;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_RESOURCES_GROUP} /* Resources */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{fmt_list(res_refs)}
\t\t\t);
\t\t\tname = Resources;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_TESTS_GROUP} /* SpikeConnectTests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{fmt_list(test_source_refs)}
\t\t\t);
\t\t\tname = SpikeConnectTests;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ID_FRAMEWORKS_GROUP} /* Frameworks */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{fmt_list(fw_group_children)}
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t\tname = Frameworks;
\t\t}};
\t\t{ID_PRODUCTS_GROUP} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ID_APP_PRODUCT} /* SpikeConnect.app */,
\t\t\t\t{ID_NSE_PRODUCT} /* SpikeNotificationService.appex */,
\t\t\t\t{ID_TESTS_PRODUCT} /* SpikeConnectTests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{ID_APP_TARGET} /* SpikeConnect */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ID_APP_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnect" */;
\t\t\tbuildPhases = (
\t\t\t\t{ID_APP_SOURCES_PHASE} /* Sources */,
\t\t\t\t{ID_APP_FRAMEWORKS_PHASE} /* Frameworks */,
\t\t\t\t{ID_APP_RESOURCES_PHASE} /* Resources */,
\t\t\t\t{ID_APP_EMBED_FW_PHASE} /* Embed Frameworks */,
\t\t\t\t{ID_APP_EMBED_EXT_PHASE} /* Embed Foundation Extensions */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{ID_NSE_DEPENDENCY} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = SpikeConnect;
\t\t\tproductName = SpikeConnect;
\t\t\tproductReference = {ID_APP_PRODUCT} /* SpikeConnect.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{ID_NSE_TARGET} /* SpikeNotificationService */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ID_NSE_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeNotificationService" */;
\t\t\tbuildPhases = (
\t\t\t\t{ID_NSE_SOURCES_PHASE} /* Sources */,
\t\t\t\t{ID_NSE_FRAMEWORKS_PHASE} /* Frameworks */,
\t\t\t\t{ID_NSE_RESOURCES_PHASE} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = SpikeNotificationService;
\t\t\tproductName = SpikeNotificationService;
\t\t\tproductReference = {ID_NSE_PRODUCT} /* SpikeNotificationService.appex */;
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};
\t\t{ID_TESTS_TARGET} /* SpikeConnectTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ID_TESTS_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnectTests" */;
\t\t\tbuildPhases = (
\t\t\t\t{ID_TESTS_SOURCES_PHASE} /* Sources */,
\t\t\t\t{ID_TESTS_FRAMEWORKS_PHASE} /* Frameworks */,
\t\t\t\t{ID_TESTS_RESOURCES_PHASE} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{ID_TEST_DEPENDENCY} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = SpikeConnectTests;
\t\t\tproductName = SpikeConnectTests;
\t\t\tproductReference = {ID_TESTS_PRODUCT} /* SpikeConnectTests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{ID_PROJECT} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{ID_APP_TARGET} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t}};
\t\t\t\t\t{ID_NSE_TARGET} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t}};
\t\t\t\t\t{ID_TESTS_TARGET} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t\tTestTargetID = {ID_APP_TARGET};
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {ID_PROJ_CFG_LIST} /* Build configuration list for PBXProject "SpikeConnect" */;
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
\t\t\t\t{ID_APP_TARGET} /* SpikeConnect */,
\t\t\t\t{ID_NSE_TARGET} /* SpikeNotificationService */,
\t\t\t\t{ID_TESTS_TARGET} /* SpikeConnectTests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{ID_APP_RESOURCES_PHASE} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{fmt_list(res_bfs, " in Resources")}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_NSE_RESOURCES_PHASE} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_TESTS_RESOURCES_PHASE} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{ID_APP_SOURCES_PHASE} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{fmt_list(app_source_bfs, " in Sources")}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_NSE_SOURCES_PHASE} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{fmt_list(nse_source_bfs, " in Sources")}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ID_TESTS_SOURCES_PHASE} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{fmt_list(test_source_bfs, " in Sources")}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{ID_NSE_DEPENDENCY} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {ID_NSE_TARGET} /* SpikeNotificationService */;
\t\t\ttargetProxy = {ID_NSE_PROXY} /* PBXContainerItemProxy */;
\t\t}};
\t\t{ID_TEST_DEPENDENCY} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {ID_APP_TARGET} /* SpikeConnect */;
\t\t\ttargetProxy = {ID_TEST_PROXY} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{ID_PROJ_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_PROJ_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tENABLE_NS_ASSERTIONS = NO;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ID_APP_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tENABLE_PREVIEWS = YES;
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(PROJECT_DIR)/Frameworks",
\t\t\t\t);
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = SpikeConnect/App/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tOTHER_LDFLAGS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"-lresolv",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_APP_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tENABLE_PREVIEWS = YES;
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(PROJECT_DIR)/Frameworks",
\t\t\t\t);
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = SpikeConnect/App/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tOTHER_LDFLAGS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"-lresolv",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ID_NSE_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tAPPLICATION_EXTENSION_API_ONLY = YES;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(PROJECT_DIR)/Frameworks",
\t\t\t\t);
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = SpikeNotificationService/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@executable_path/../../Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tOTHER_LDFLAGS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"-lresolv",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect.notificationservice;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_NSE_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tAPPLICATION_EXTENSION_API_ONLY = YES;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(PROJECT_DIR)/Frameworks",
\t\t\t\t);
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = SpikeNotificationService/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@executable_path/../../Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tOTHER_LDFLAGS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"-lresolv",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect.notificationservice;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ID_TESTS_DEBUG} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect.tests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/SpikeConnect.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/SpikeConnect";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ID_TESTS_RELEASE} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = 7C6MVG63ZN;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tMARKETING_VERSION = 0.3.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = network.spike.connect.tests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/SpikeConnect.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/SpikeConnect";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{ID_PROJ_CFG_LIST} /* Build configuration list for PBXProject "SpikeConnect" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_PROJ_DEBUG} /* Debug */,
\t\t\t\t{ID_PROJ_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{ID_APP_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnect" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_APP_DEBUG} /* Debug */,
\t\t\t\t{ID_APP_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{ID_NSE_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeNotificationService" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_NSE_DEBUG} /* Debug */,
\t\t\t\t{ID_NSE_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{ID_TESTS_CFG_LIST} /* Build configuration list for PBXNativeTarget "SpikeConnectTests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_TESTS_DEBUG} /* Debug */,
\t\t\t\t{ID_TESTS_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {ID_PROJECT} /* Project object */;
}}
"""

    (PROJ_DIR / "project.pbxproj").write_text(pbxproj, encoding="utf-8")

    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ID_APP_TARGET}"
               BuildableName = "SpikeConnect.app"
               BlueprintName = "SpikeConnect"
               ReferencedContainer = "container:SpikeConnect.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ID_TESTS_TARGET}"
               BuildableName = "SpikeConnectTests.xctest"
               BlueprintName = "SpikeConnectTests"
               ReferencedContainer = "container:SpikeConnect.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ID_APP_TARGET}"
            BuildableName = "SpikeConnect.app"
            BlueprintName = "SpikeConnect"
            ReferencedContainer = "container:SpikeConnect.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ID_APP_TARGET}"
            BuildableName = "SpikeConnect.app"
            BlueprintName = "SpikeConnect"
            ReferencedContainer = "container:SpikeConnect.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    (SCHEME_DIR / "SpikeConnect.xcscheme").write_text(scheme, encoding="utf-8")
    print(f"Generated {PROJ_DIR} (WebRTC={has_webrtc}, NotificationServiceExtension=True)")


if __name__ == "__main__":
    generate()
