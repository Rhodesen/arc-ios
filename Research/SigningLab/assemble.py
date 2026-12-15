from pathlib import Path
import plistlib, zipfile

base = Path(__file__).resolve().parent
sign = Path("../zsign")
crypto = Path("../openssl-3.5.10")
app = Path("Payload/ArcaAuth.app")

info = plistlib.loads((app / "Info.plist").read_bytes())
# Preserve P04 CFBundleIdentifier ("org.example.arca.authlab") for Keychain continuity.
assert info["CFBundleIdentifier"] == "org.example.arca.authlab", "Unexpected bundle ID"

info.update(
    CFBundleDisplayName="Arca P05",
    CFBundleVersion="4",
    CFBundleShortVersionString="0.5.0",
    NSLocalNetworkUsageDescription="仅连接你明确确认的本机回环端点以通过可信设备服务识别本机 UDID。",
    NSBonjourServices=["_remotepairing._tcp"],
    LSSupportsOpeningDocumentsInPlace=True,
    UIApplicationSceneManifest={
        "UIApplicationSupportsMultipleScenes": False,
        "UISceneConfigurations": {
            "UIWindowSceneSessionRoleApplication": [
                {
                    "UISceneConfigurationName": "Default",
                    "UISceneDelegateClassName": "ArcaSigningScene",
                }
            ]
        },
    },
    CFBundleDocumentTypes=[
        {
            "CFBundleTypeName": "iOS App",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ["com.apple.itunes.ipa"],
        },
        {
            "CFBundleTypeName": "Pairing Record",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": [
                "com.apple.property-list",
                "public.xml",
                "org.example.arca.mobiledevicepairing",
            ],
        },
    ],
    UTImportedTypeDeclarations=[
        {
            "UTTypeIdentifier": "com.apple.itunes.ipa",
            "UTTypeDescription": "iOS App",
            "UTTypeConformsTo": ["public.data"],
            "UTTypeTagSpecification": {
                "public.filename-extension": "ipa",
                "public.mime-type": "application/x-ios-app",
            },
        },
        {
            "UTTypeIdentifier": "org.example.arca.mobiledevicepairing",
            "UTTypeDescription": "Mobile Device Pairing Record",
            "UTTypeConformsTo": ["com.apple.property-list", "public.data"],
            "UTTypeTagSpecification": {
                "public.filename-extension": [
                    "mobiledevicepairing",
                    "mobiledevicepair",
                ]
            },
        },
    ],
)
assert not info.get("UIFileSharingEnabled"), "Do not expose app Documents via UIFileSharingEnabled"
(app / "Info.plist").write_bytes(plistlib.dumps(info))

with (app / "Notices.txt").open("a") as f:
    f.write("\nzsign 9299685 (adapted in build)\n" + (sign / "LICENSE").read_text())
    f.write(
        "\nMiniZip\n"
        + (sign / "src/third-party/minizip/unzip.h").read_text().split("#ifndef")[0]
    )
    f.write("\nOpenSSL 3.5.10\n" + (crypto / "LICENSE.txt").read_text())

# Build clean Probe.fixture Info.plist without host document/scene/bonjour declarations
probe_info = dict(
    CFBundleName="Probe",
    CFBundleDisplayName="Arca Probe",
    CFBundleExecutable="Probe",
    CFBundleIdentifier="org.example.arca.probe",
    CFBundleVersion="4",
    CFBundleShortVersionString="0.5.0",
    CFBundlePackageType="APPL",
    CFBundleSupportedPlatforms=["iPhoneOS"],
    MinimumOSVersion="16.0",
    UIDeviceFamily=[1],
    LSRequiresIPhoneOS=True,
    UILaunchScreen={},
    UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait"],
)
with zipfile.ZipFile(app / "Probe.fixture", "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Payload/Probe.app/Info.plist", plistlib.dumps(probe_info))
    z.write("Probe", "Payload/Probe.app/Probe")

with zipfile.ZipFile("Arca-P05.ipa", "w", zipfile.ZIP_DEFLATED) as z:
    for file in ("Info.plist", "ArcaAuth", "Notices.txt", "Probe.fixture"):
        z.write(app / file)

# Self-check assembled IPA metadata
with zipfile.ZipFile("Arca-P05.ipa", "r") as z:
    names = sorted(z.namelist())
    assert names == [
        "Payload/ArcaAuth.app/ArcaAuth",
        "Payload/ArcaAuth.app/Info.plist",
        "Payload/ArcaAuth.app/Notices.txt",
        "Payload/ArcaAuth.app/Probe.fixture",
    ], f"Unexpected IPA entries: {names}"
    check_info = plistlib.loads(z.read("Payload/ArcaAuth.app/Info.plist"))
    assert check_info["CFBundleIdentifier"] == "org.example.arca.authlab"
    assert "_remotepairing._tcp" in check_info["NSBonjourServices"]
    assert check_info["LSSupportsOpeningDocumentsInPlace"] is True
    doc_types = [
        t for d in check_info["CFBundleDocumentTypes"] for t in d["LSItemContentTypes"]
    ]
    assert "com.apple.itunes.ipa" in doc_types
    assert "org.example.arca.mobiledevicepairing" in doc_types
    ut_ids = [u["UTTypeIdentifier"] for u in check_info["UTImportedTypeDeclarations"]]
    assert "com.apple.itunes.ipa" in ut_ids
    assert "org.example.arca.mobiledevicepairing" in ut_ids
    scene_cfgs = check_info["UIApplicationSceneManifest"]["UISceneConfigurations"][
        "UIWindowSceneSessionRoleApplication"
    ]
    assert scene_cfgs[0]["UISceneDelegateClassName"] == "ArcaSigningScene"
