import Foundation

private func u32(_ data:Data,_ i:Int,_ big:Bool=false)throws->Int{
    try check(i>=0 && i+4<=data.count,"Mach-O 长度异常")
    let v=data.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:i,as:UInt32.self)}
    return Int(big ? UInt32(bigEndian:v) : UInt32(littleEndian:v))
}
struct Image {
    let data:Data
    var slots=[Int:Data]()
    var offset=0
    init(_ d:Data)throws{
        data=d
        try check(try u32(d,0)==0xfeedfacf,"仅支持未加密的单架构 arm64")
        try check(try u32(d,4)==0x0100000c,"架构不支持")
        let n=try u32(d,16),end=try u32(d,20)+32
        try check(n>0 && n<=4096 && end<=d.count,"加载命令异常")
        var pos=32
        for _ in 0..<n {
            let cmd=try u32(d,pos),size=try u32(d,pos+4)
            try check(size>=8 && size%8==0 && pos+size<=end,"加载命令越界")
            if cmd==0x2c || cmd==0x21 {
                let crypt=try u32(d,pos+16)
                try check(size>=20 && crypt==0,"不支持加密应用")
            } else if cmd==0x19 {
                let sections=try u32(d,pos+64)
                try check(size>=72 && 72+80*sections<=size,"分段越界")
                let start=d.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:pos+40,as:UInt64.self)}
                let length=d.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:pos+48,as:UInt64.self)}
                try check(start<=d.count && length<=UInt64(d.count)-start,"文件段越界")
            } else if cmd==0x1d {
                try check(size==16 && offset==0,"重复签名命令")
                offset=try u32(d,pos+8)
                let length=try u32(d,pos+12)
                try check(offset>=end && offset+length<=d.count,"签名范围无效")
                if length>0 {
                    let magic=try u32(d,offset,true), count=try u32(d,offset+8,true)
                    let limit=try u32(d,offset+4,true)
                    try check(magic==0xfade0cc0 && count<=64 && 12+8*count<=limit && limit<=length,"签名结构异常")
                    for i in 0..<count{
                        let type=try u32(d,offset+12+i*8,true)
                        let at=try u32(d,offset+16+i*8,true)
                        let len=try u32(d,offset+at+4,true)
                        try check(at>=12+8*count && len>=8 && at+len<=limit && slots[type]==nil,"签名项越界")
                        slots[type]=d.subdata(in:offset+at..<offset+at+len)
                    }
                }
            }
            pos+=size
        }
        try check(pos==end,"加载命令不完整")
    }
    func inspectRights()throws {
        guard let raw=slots[5] else{try check(slots[7]==nil,"无法核对已有权限");return}
        let rights=try parsed(Data(raw.dropFirst(8)))
        let basic:Set<String>=["application-identifier","com.apple.developer.team-identifier","get-task-allow","keychain-access-groups"]
        try check(Set(rights.keys).isSubset(of:basic),"含 App Groups 或其他高级权限，已在写入前停止")
        if let groups=rights["keychain-access-groups"] as? [String] {
            try check(groups.allSatisfy{$0==rights["application-identifier"] as? String},"不支持共享钥匙串组")
        }
    }
    func verify(_ cert:Data,files:[Int:Data]=[:])throws{
        guard let cd=slots[0],let cms=slots[0x10000],cd.count>=44,cms.count>8 else {throw Issue("缺少完整代码签名")}
        let start=try u32(cd,16,true), count=try u32(cd,28,true), end=try u32(cd,32,true)
        let special=try u32(cd,24,true)
        try check(cd[36]==32 && cd[37]==2 && cd[39]==12 && end==offset && count==(end+4095)/4096 && start+count*32<=cd.count && start>=special*32,"代码目录不匹配")
        for i in 0..<count{
            try check(sha(data.subdata(in:i*4096..<min(end,(i+1)*4096)))==cd[start+i*32..<start+i*32+32],"代码页哈希错误")
        }
        for (i,blob) in files {
            try check(i<=special && sha(blob)==cd[start-i*32..<start-i*32+32],"资源密封哈希错误")
        }
        let ok=cms.withUnsafeBytes { sig in cd.withUnsafeBytes { dir in cert.withUnsafeBytes{leaf in
            p5_cms(sig.bindMemory(to:UInt8.self).baseAddress!+8,Int32(cms.count-8),dir.bindMemory(to:UInt8.self).baseAddress,Int32(cd.count),leaf.bindMemory(to:UInt8.self).baseAddress,Int32(cert.count))
        }}}
        try check(ok==1,"CMS 签名或证书验证失败")
    }
}
let fm=FileManager.default
func contents(_ folder:URL)throws->[URL]{
    try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).sorted{$0.path<$1.path}
}
func files(_ root:URL)throws->[URL]{
    var result=[URL]()
    for path in try contents(root){
        let item=try path.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        try check(item.isSymbolicLink != true,"不允许符号链接")
        if item.isDirectory==true {result += try files(path)}else{result.append(path)}
    }
    return result
}
struct Component {
    let folder:URL, info:Dict, executable:URL, id:String
    init(_ dir:URL)throws{
        folder=dir
        info=try parsed(Data(contentsOf:dir.appendingPathComponent("Info.plist")))
        guard let name=info["CFBundleExecutable"] as? String,!name.isEmpty,!name.contains("/"),name != "..", name != ".",
              let identifier=info["CFBundleIdentifier"] as? String,!identifier.isEmpty else{throw Issue("应用元数据不完整")}
        id=identifier
        executable=dir.appendingPathComponent(name)
        _=try Image(Data(contentsOf:executable,options:.mappedIfSafe))
    }
}
struct Package {
    let work:URL, root:URL, app:URL, parts:[Component], images:[URL]
    init(input:URL,work:URL,remove:Set<String>=[])throws{
        self.work=work
        root=work.appendingPathComponent("source")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        try check(p5_unpack(input.path,root.path)==1,"归档不安全、超限或损坏")
        let payload=try contents(root.appendingPathComponent("Payload"))
        guard payload.count==1,let main=payload.first,main.pathExtension=="app" else{throw Issue("Payload 需要唯一主应用")}
        app=main
        var extensions=[URL]()
        for item in try files(main) where item.lastPathComponent=="Info.plist" {
            let dir=item.deletingLastPathComponent()
            if dir.pathExtension=="appex" {
                let container=dir.deletingLastPathComponent()
                try check(["PlugIns","Extensions"].contains(container.lastPathComponent) && container.deletingLastPathComponent().path==main.path,"嵌套扩展暂不支持")
                if remove.contains(dir.lastPathComponent){try fm.removeItem(at:dir)}else{extensions.append(dir)}
            }
            if dir.pathExtension=="app" && dir.path != main.path {throw Issue("暂不支持嵌套应用")}
        }
        try check(extensions.count<32,"扩展过多")
        parts=try ([main]+extensions).map{try Component($0)}
        var binaries=[URL]()
        for item in try files(main) {
            let d=try Data(contentsOf:item,options:.mappedIfSafe)
            if item.pathExtension=="dylib" || d.starts(with:[0xcf,0xfa,0xed,0xfe]) {
                _=try Image(d)
                binaries.append(item)
            }
            if item.lastPathComponent=="Info.plist" && item.deletingLastPathComponent().pathExtension=="framework" {
                _=try Component(item.deletingLastPathComponent())
            }
        }
        images=binaries
    }
    func checkRights()throws{
        for image in images{try Image(Data(contentsOf:image,options:.mappedIfSafe)).inspectRights()}
    }
    func sign(_ s:Snapshot,_ identity:Identity,_ profiles:[Data])throws->URL{
        try check(s.plans.map{$0.original}==parts.map{$0.id} && profiles.count==parts.count && validLeaf(identity.key,identity.cert),"签名计划已失效")
        let assets=work.appendingPathComponent("assets")
        try fm.createDirectory(at:assets,withIntermediateDirectories:false)
        try identity.cert.write(to:assets.appendingPathComponent("leaf"))
        for (i,part) in parts.enumerated(){
            let target=s.plans[i].mapped
            let ent=try validate(profile(profiles[i]),team:s.team,device:s.device,bundle:target,cert:identity.cert)
            try profiles[i].write(to:assets.appendingPathComponent("\(i).profile"))
            try xml(ent).write(to:assets.appendingPathComponent("\(i).plist"))
            var info=part.info
            info["CFBundleIdentifier"]=target
            if info["WKCompanionAppBundleIdentifier"] != nil {info["WKCompanionAppBundleIdentifier"]=s.plans[0].mapped}
            try xml(info).write(to:part.folder.appendingPathComponent("Info.plist"))
        }
        let signed=identity.key.withUnsafeBytes{p5_sign(app.path,assets.path,Int32(parts.count),$0.bindMemory(to:UInt8.self).baseAddress,Int32(identity.key.count))}
        try check(signed==1,"zsign 签名失败，原包未修改")
        for url in images{
            let image=try Image(Data(contentsOf:url,options:.mappedIfSafe))
            var seals=[Int:Data]()
            if let i=parts.firstIndex(where:{$0.executable.path==url.path}){
                let part=parts[i]
                let profileData=try Data(contentsOf:part.folder.appendingPathComponent("embedded.mobileprovision"))
                try check(profileData==profiles[i],"嵌入的描述文件不一致")
                let info=try Data(contentsOf:part.folder.appendingPathComponent("Info.plist"))
                let resources=try Data(contentsOf:part.folder.appendingPathComponent("_CodeSignature/CodeResources"))
                guard let ent=image.slots[5],let der=image.slots[7] else{throw Issue("权限签名不完整")}
                let rights=try parsed(Data(ent.dropFirst(8)))
                let expected=try parsed(Data(contentsOf:assets.appendingPathComponent("\(i).plist")))
                try check(NSDictionary(dictionary:rights).isEqual(to:expected),"签名权限不一致")
                seals=[1:info,3:resources,5:ent,7:der]
            }
            try image.verify(identity.cert,files:seals)
        }
        return try repack(root,work)
    }
}
func repack(_ root:URL,_ work:URL)throws->URL{
    let output=work.appendingPathComponent("Arca-Signed.ipa")
    let verify=work.appendingPathComponent("checked")
    try fm.createDirectory(at:verify,withIntermediateDirectories:false)
    try check(p5_pack(root.path,output.path,"")==1 && p5_unpack(output.path,verify.path)==1,"封装或 CRC 验证失败")
    func manifest(_ dir:URL)throws->[String:Data] {
        var result=[String:Data]()
        for url in try files(dir){result[String(url.path.dropFirst(dir.path.count))]=sha(try Data(contentsOf:url,options:.mappedIfSafe))}
        return result
    }
    try check(try manifest(verify)==manifest(root),"输出与签名内容不同")
    return output
}
