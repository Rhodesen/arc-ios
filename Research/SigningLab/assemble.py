from pathlib import Path
import zipfile,plistlib,hashlib,sys
base=Path(__file__).resolve().parent
sign=Path("../zsign")
crypto=Path("../openssl-3.5.10")
app=Path("Payload/ArcaAuth.app")
info=plistlib.loads((app/"Info.plist").read_bytes())
info.update(CFBundleDisplayName="Arca P05",CFBundleVersion="2",CFBundleShortVersionString="0.5.0")
(app/"Info.plist").write_bytes(plistlib.dumps(info))
with (app/"Notices.txt").open("a") as f:
    f.write("\nzsign 9299685 (adapted in build)\n"+(sign/"LICENSE").read_text())
    f.write("\nMiniZip\n"+(sign/"src/third-party/minizip/unzip.h").read_text().split("#ifndef")[0])
    f.write("\nOpenSSL 3.5.10\n"+(crypto/"LICENSE.txt").read_text())
info.update(CFBundleName="Probe",CFBundleDisplayName="Arca Probe",CFBundleExecutable="Probe",CFBundleIdentifier="org.example.arca.probe")
with zipfile.ZipFile(app/"Probe.fixture","w",zipfile.ZIP_DEFLATED) as z:
    z.writestr("Payload/Probe.app/Info.plist",plistlib.dumps(info))
    z.write("Probe","Payload/Probe.app/Probe")
with zipfile.ZipFile("Arca-P05.ipa","w",zipfile.ZIP_DEFLATED) as z:
    for file in ("Info.plist","ArcaAuth","Notices.txt","Probe.fixture"):
        z.write(app/file)
