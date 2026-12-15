import plistlib,zipfile,pathlib,stat
p=pathlib.Path
info=dict(CFBundleIdentifier="org.example.probe",CFBundleExecutable="Probe",CFBundleVersion="1",CFBundleName="Probe")
with zipfile.ZipFile("source.ipa","w") as z:
    z.writestr("Payload/Probe.app/Info.plist",plistlib.dumps(info))
    z.write("Probe","Payload/Probe.app/Probe")
    z.writestr("Payload/Probe.app/text","local")
    for folder,exe,suffix in [("PlugIns/Share.appex","Probe",".share"),("Frameworks/Embed.framework","Embed",".framework")]:
        path="Payload/Probe.app/"+folder+"/"
        z.write(exe,path+exe)
        ext_info=dict(info,CFBundleIdentifier=info["CFBundleIdentifier"]+suffix,CFBundleExecutable=exe)
        if folder.endswith(".appex"):
            ext_info["NSExtension"]={"NSExtensionPointIdentifier":"com.apple.share-services"}
        z.writestr(path+"Info.plist",plistlib.dumps(ext_info))
    z.write("Embed","Payload/Probe.app/Frameworks/Local.dylib")
for i,name in enumerate(["../escape","/absolute","Payload/../test","Payload/a\\b","Payload/item","Payload/link","Payload/big"]):
    with zipfile.ZipFile(str(i)+".zip","w",compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("Payload/valid","ok")
        if i==4:z.writestr(name,"test")
        if i==5:
            name=zipfile.ZipInfo(name)
            name.external_attr=(stat.S_IFLNK|0o777)<<16
        z.writestr(name,b'x'*(2097152 if i==6 else 2))
p("0.plist").write_bytes(plistlib.dumps({"TeamIdentifier":["FIXTURE"],"Entitlements":{"application-identifier":"FIXTURE.org.example.probe"}}))
p("1.plist").write_bytes(p("0.plist").read_bytes().replace(b"org.example.probe",b"org.example.probe.share"))
