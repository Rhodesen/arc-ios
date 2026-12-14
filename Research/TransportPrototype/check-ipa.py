"""Check final zip, Info.plist and unsigned, thin arm64 iPhone Mach-O before publishing."""
import hashlib
import plistlib
import re
import stat
import struct
import sys
import zipfile
from pathlib import Path


def require(condition, label):
    if not condition:
        raise ValueError(label)


def inspect_binary(data):
    magic, cpu, _, kind, count, length = struct.unpack_from("<6I", data)
    require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 2), "Expected arm64 MH_EXECUTE")
    offset = 32
    end = offset + length
    require(end <= len(data), "Truncated Mach-O")
    device = False
    for _ in range(count):
        cmd, size = struct.unpack_from("<II", data, offset)
        require(size >= 8 and offset + size <= end, "Invalid load command")
        require(cmd != 0x1D, "Unexpected LC_CODE_SIGNATURE")
        if cmd == 0x32:
            require(size >= 24 and struct.unpack_from("<I", data, offset + 8)[0] == 2, "Expected iOS device")
            device = True
        offset += size
    require(offset == end and device, "Missing iOS build version")


def verify(path):
    root = "Payload/TransportLab.app/"
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(set(names)) == len(names) and archive.testzip() is None, "Invalid ZIP")
        for entry in archive.infolist():
            name = entry.filename
            require(name in ("Payload/", root, root + "Info.plist", root + "TransportLab", root + "PkgInfo", root + "Notices.txt"),
                    "Unexpected resource, signature or profile")
            require(not stat.S_ISLNK(entry.external_attr >> 16), "Symbolic link")
            data = archive.read(entry)
            if name == root + "Notices.txt":
                # Upstream licenses contain public copyright contacts. Pin the exact bytes.
                require(hashlib.sha256(data).hexdigest() == "3ae4d0a29b34d796a41079c90b395d588a0cd86b9d6d23f3b9b28216305bd469", "Dependency notices changed")
                continue
            require(not re.search(rb"/(?:Users|home)/[^/]+/|BEGIN [^\n]*PRIVATE KEY|github_pat_|gh[pousr]_[A-Za-z0-9]{20,}", data),
                    "Private marker in bundle")
            for match in re.finditer(rb"[\w.+-]{1,64}@[\w.-]{1,255}\.[a-zA-Z]{2,}", data):
                # Public upstream attribution embedded by ring 0.17.14 ARM assembly.
                # Only this exact contact in the executable is recognized.
                digest = hashlib.sha256(match.group()).hexdigest()
                require(name == root + "TransportLab" and
                        digest == "46434cca93b7ebb58778f471b7f6069230ab252ea6175d60cd2c5afaa51c295f",
                        f"Unrecognized contact marker at offset {match.start()}, length {len(match.group())}")
        require(root + "Notices.txt" in names, "Missing licenses")
        info = plistlib.loads(archive.read(root + "Info.plist"))
        require(info["CFBundleIdentifier"] == "org.example.ArcaTransportLab", "Unexpected bundle ID")
        require(info["CFBundleExecutable"] == "TransportLab" and info["CFBundlePackageType"] == "APPL", "Invalid app")
        require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "Wrong platform")
        require(archive.getinfo(root + "TransportLab").external_attr >> 16 & 0o111, "Not executable")
        scene = info["UIApplicationSceneManifest"]["UISceneConfigurations"]["UIWindowSceneSessionRoleApplication"]
        require(scene[0]["UISceneDelegateClassName"] == "TransportLab.LabScene", "Missing scene delegate")
        pairing = "org.example.arca.mobiledevicepairing"
        require(any({"com.apple.property-list", "public.xml", pairing} <= set(entry["LSItemContentTypes"])
                    and entry["LSHandlerRank"] == "Alternate" for entry in info["CFBundleDocumentTypes"]), "Missing document handlers")
        require(any(entry["UTTypeIdentifier"] == pairing and
                    set(entry["UTTypeTagSpecification"]["public.filename-extension"]) == {"mobiledevicepairing","mobiledevicepair"}
                    for entry in info["UTImportedTypeDeclarations"]), "Missing pairing extensions")
        require(info["LSSupportsOpeningDocumentsInPlace"] and not info.get("UIFileSharingEnabled"), "Unexpected document access")
        require(not info.get("CFBundleURLTypes"), "Unexpected URL scheme")
        inspect_binary(archive.read(root + "TransportLab"))
    print("Verified unsigned arm64 iPhone IPA", path.stat().st_size, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
