"""Assemble only the auth lab and dependency notices."""
from pathlib import Path
import json, plistlib, sys, zipfile
app=Path("Payload/ArcaAuth.app")
app.mkdir(parents=True,exist_ok=True)
info=dict(CFBundleName="ArcaAuth",CFBundleDisplayName="Arca P04",CFBundleExecutable="ArcaAuth",
          CFBundleIdentifier="org.example.arca.authlab",CFBundleVersion="1",CFBundleShortVersionString="0.4.0",
          CFBundlePackageType="APPL",CFBundleSupportedPlatforms=["iPhoneOS"],MinimumOSVersion="16.0",
          UIDeviceFamily=[1],LSRequiresIPhoneOS=True,UILaunchScreen={},
          UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait"])
(app/"Info.plist").write_bytes(plistlib.dumps(info))
mit=Path("isideload-LICENSE").read_text()
texts=["isideload · adapted for Arca P04",mit]
for pkg in json.load(open("dependencies.json"))["packages"]:
    name=pkg["name"]
    if name=="arca-auth-policy":continue
    if not pkg["license"]:sys.exit("Missing license identifier")
    texts.append(name+" "+pkg["version"]+" · "+pkg["license"])
    folder=Path(pkg["manifest_path"]).parent
    files=[p for p in folder.iterdir() if p.is_file() and p.name.lower().startswith(("license","copying","notice","licence"))]
    if name=="plist-macro" and not files:
        texts.extend(["Jackson Coxson",mit[mit.index("Permission is hereby granted"):]])
    elif not files:sys.exit("Missing notice: "+name)
    texts.extend(x.read_text(errors="replace") for x in sorted(files))
(app/"Notices.txt").write_text("\n\n".join(texts))
exe=app/"ArcaAuth"
data=exe.read_bytes()
if any(p in data for p in [b"/Users/",b"BEGIN PRIVATE KEY",b"ani.iloader.app",b"DEBUG_SENSITIVE"]):
    sys.exit("unexpected binary marker")
with zipfile.ZipFile("Arca-P04.ipa","w",zipfile.ZIP_DEFLATED) as z:
    for name in ("ArcaAuth","Info.plist","Notices.txt"):
        z.write(app/name)
