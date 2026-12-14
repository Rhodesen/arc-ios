import Foundation

typealias Dict = [String:Any]
struct Issue: Error { let text:String; init(_ message:String){ text=message } }
func check(_ valid:Bool,_ message:String) throws { if !valid { throw Issue(message) } }
func parsed(_ data:Data) throws -> Dict {
    guard let result = try PropertyListSerialization.propertyList(from:data,format:nil) as? Dict else { throw Issue("属性列表无效") }
    return result
}
func xml(_ dict:Dict) throws -> Data { try PropertyListSerialization.data(fromPropertyList:dict,format:.xml,options:0) }
func sha(_ data:Data) -> Data {
    var digest=[UInt8](repeating:0,count:32)
    data.withUnsafeBytes { p5_sha($0.bindMemory(to:UInt8.self).baseAddress,Int32(data.count),&digest) }
    return Data(digest)
}
func shortHash(_ s:String)->String { sha(Data(s.utf8)).prefix(10).map{String(format:"%02x",$0)}.joined() }
func buffer(_ limit:Int,_ action:(UnsafeMutablePointer<UInt8>,Int32)->Int32) throws -> Data {
    var b=Data(count:limit)
    let n=b.withUnsafeMutableBytes { action($0.bindMemory(to:UInt8.self).baseAddress!,Int32(limit)) }
    try check(n>0 && n<=limit,"加密材料或描述文件签名无法验证")
    b.count=Int(n)
    return b
}
func profile(_ data:Data) throws -> Dict {
    try check(!data.isEmpty && data.count<=4194304,"描述文件长度无效")
    return try parsed(buffer(4194304){ out,cap in
        data.withUnsafeBytes {p5_profile($0.bindMemory(to:UInt8.self).baseAddress,Int32(data.count),out,cap)}
    })
}
func validLeaf(_ key:Data,_ cert:Data)->Bool{
    key.withUnsafeBytes { k in cert.withUnsafeBytes { c in
        p5_match(k.bindMemory(to:UInt8.self).baseAddress,Int32(key.count),c.bindMemory(to:UInt8.self).baseAddress,Int32(cert.count))==1
    }}
}
func bytes(_ value:Any?)->Data? {
    if let d=value as? Data {return d}
    if let s=value as? String {return Data(base64Encoded:s,options:.ignoreUnknownCharacters)}
    return nil
}
protocol Vault {
    func read(_ id:String)throws->Data?
    func store(_ data:Data,_ id:String)throws
}
protocol DeveloperAPI {
    func call(_ op:String,_ team:String,_ args:Dict,_ consent:Bool)throws->Dict
}
struct CertificateQuota:Error {}
struct Portal:DeveloperAPI {
    let saved:Dict
    func call(_ op:String,_ team:String,_ args:Dict,_ consent:Bool)throws->Dict {
        let input:Dict=["op":op,"team":team,"params":try xml(args).base64EncodedString(),"saved":saved,"confirmed":consent]
        let data=try JSONSerialization.data(withJSONObject:input)
        guard let p=String(decoding:data,as:UTF8.self).withCString({arca_portal($0)}) else{throw Issue("会话不可用")}
        defer {arca_free(p)}
        guard let obj=try JSONSerialization.jsonObject(with:Data(bytes:p,count:strlen(p))) as? Dict else {throw Issue("服务响应无效")}
        if let n=obj["error"] as? Int {
            if op=="issue" && [35,7460].contains(n){throw CertificateQuota()}
            throw Issue("\(op) 未确认（\(n)）。停止写入，请重新预检，不会自动重试。")
        }
        guard let raw=bytes(obj["result"]) else{throw Issue("未收到有效响应")}
        return try parsed(raw)
    }
}
struct TargetID:Equatable {
    let original:String
    let mapped:String
    let existing:String?
}
func planIDs(team:String,bundles:[String],response:Dict,now:Date=Date())throws->[TargetID] {
    guard let root=bundles.first, let rows=response["appIds"] as? [Dict] else{throw Issue("未获取 App IDs")}
    try check(Set(bundles).count==bundles.count,"Bundle ID 重复")
    let prefix="org.arca.a"+shortHash(team+"|"+root)
    let plan=try bundles.map { id -> TargetID in
        try check((id==root || id.hasPrefix(root+".")) && id.utf8.count<=255 && id.range(of:"^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$",options:.regularExpression) != nil,"扩展标识与主应用不一致")
        let mapped=prefix+id.dropFirst(root.count)
        try check(mapped.count<=255,"映射标识过长")
        let matches=rows.filter{($0["identifier"] as? String)==mapped}
        let found=matches.first?["appIdId"] as? String
        try check(matches.isEmpty || (matches.count==1 && found?.isEmpty==false),"注册记录不完整")
        if let date=matches.first?["expirationDate"] as? Date {try check(date>now,"已有 App ID 已过期，请等待 Apple 刷新额度")}
        return TargetID(original:id,mapped:mapped,existing:found)
    }
    let needed=plan.filter{$0.existing==nil}.count
    if needed>0 {
        guard let available=response["availableQuantity"] as? Int else{throw Issue("Apple 未返回剩余额度，已停止注册")}
        try check(needed<=available,"需 \(needed) 个 App IDs，剩余 \(available)，未写入")
    }
    return plan
}
struct Identity {
    let key:Data
    let cert:Data
}
struct Snapshot {
    let team:String,device:String
    let plans:[TargetID]
    let identity:Identity?
    let needsDevice:Bool
    let cached:[String:Data]
    let count:Int,registered:Int
    let available:Int?
    let expiry:Date?

    var summary:String {
        let missing=plans.filter{$0.existing==nil}.count
        let exp=expiry.map{DateFormatter.localizedString(from:$0,dateStyle:.short,timeStyle:.none)} ?? "未返回"
        return "证书 \(count)，\(identity == nil ? "需申请 1 张" : "复用匹配私钥")。不撤销。\nApp IDs 已注册 \(registered)，剩余 \(available.map(String.init) ?? "未知")，最近到期 \(exp)。本次新增 \(missing)（含扩展），复用 \(plans.count-missing)。\n\(needsDevice ? "注册本机" : "复用设备")。最多请求 \(plans.count-cached.count) 份团队描述文件，可能创建或更新。\n"+plans.map{$0.mapped}.joined(separator:"\n")
    }
}
func validate(_ dict:Dict,team:String,device:String,bundle:String,cert:Data)throws->Dict{
    guard let date=dict["ExpirationDate"] as? Date,date>Date(),
          let created=dict["CreationDate"] as? Date,created<=Date(),
          (dict["TeamIdentifier"] as? [String])?.contains(team)==true,
          (dict["ProvisionedDevices"] as? [String])?.contains(where:{$0.caseInsensitiveCompare(device) == .orderedSame})==true,
          (dict["DeveloperCertificates"] as? [Data])?.contains(cert)==true,
          let ent=dict["Entitlements"] as? Dict,let app=ent["application-identifier"] as? String,
          let prefix=(dict["ApplicationIdentifierPrefix"] as? [String])?.first,
          app==prefix+"."+bundle,ent["com.apple.developer.team-identifier"] as? String==team,
          (ent["get-task-allow"] as? Bool)==true else {throw Issue("描述文件的设备、证书、团队、标识、开发权限或有效期不匹配")}
    guard let groups=ent["keychain-access-groups"] as? [String],groups.contains(app)||groups.contains(prefix+".*") else{throw Issue("钥匙串访问组未授权")}
    return ["application-identifier":app,"com.apple.developer.team-identifier":team,"keychain-access-groups":[app],"get-task-allow":true]
}
struct Materials {
    let api:DeveloperAPI, vault:Vault
    func read(_ name:String,_ team:String,_ args:Dict=[:])throws->Dict {try api.call(name,team,args,false)}
    func certificates(_ team:String)throws->[Dict]{
        guard let items=try read("certs",team)["certificates"] as? [Dict] else{throw Issue("证书列表缺失")}
        return items
    }
    func match(_ items:[Dict],_ team:String)throws->Identity?{
        guard let key=try vault.read(team+".key") else{return nil}
        var candidates=items.compactMap{bytes($0["certContent"])}
        if let prior=try vault.read(team+".leaf"),items.contains(where:{bytes($0["certContent"])==prior}){candidates.insert(prior,at:0)}
        guard let cert=candidates.first(where:{validLeaf(key,$0)}) else{return nil}
        return Identity(key:key,cert:cert)
    }
    func preflight(_ ids:[String],device:String)throws->Snapshot{
        guard let teams=try read("teams","")["teams"] as? [Dict], teams.count==1,let team=teams[0]["teamId"] as? String,!team.isEmpty else {throw Issue("需要可唯一确定的开发者团队，未写入")}
        let certs=try certificates(team), identity=try match(certs,team)
        let sync=try read("ids",team), plans=try planIDs(team:team,bundles:ids,response:sync)
        let all=sync["appIds"] as? [Dict] ?? []
        guard let devices=try read("devices",team)["devices"] as? [Dict],!device.isEmpty else{throw Issue("设备列表未返回")}
        let exists=devices.contains{($0["deviceNumber"] as? String)?.caseInsensitiveCompare(device) == .orderedSame}
        let listed=try read("profiles",team,["includeTeamProfiles":true])["provisioningProfiles"] as? [Dict] ?? []
        var cached=[String:Data]()
        if let identity {
            for p in plans where p.existing != nil {
                let id=team+"."+p.mapped
                var candidates=[Data]()
                if let local=try vault.read(id){candidates.append(local)}
                for row in listed where (row["appIdId"] as? String)==p.existing || (row["bundleIdentifier"] as? String)==p.mapped {
                    if let data=bytes(row["encodedProfile"]){candidates.append(data)}
                }
                for value in candidates {
                    do{
                        _=try validate(profile(value),team:team,device:device,bundle:p.mapped,cert:identity.cert)
                        cached[p.mapped]=value
                        break
                    }catch{continue}
                }
            }
        }
        return Snapshot(team:team,device:device,plans:plans,identity:identity,needsDevice:!exists,cached:cached,
            count:certs.count,registered:all.count,available:sync["availableQuantity"] as? Int,
            expiry:all.compactMap{$0["expirationDate"] as? Date}.min())
    }
    private func issue(_ s:Snapshot)throws->Identity{
        if let known=s.identity{return known}
        let t=s.team
        let key:Data
        if let existing=try vault.read(t+".key"){key=existing}
        else {
            key=try buffer(4096){p5_key($0,$1)}
            try vault.store(key,t+".key")
            let reloaded=try vault.read(t+".key")
            try check(reloaded==key,"密钥回读失败")
        }
        let csr=try buffer(4096){out,n in key.withUnsafeBytes{p5_csr($0.bindMemory(to:UInt8.self).baseAddress,Int32(key.count),out,n)}}
        let id=t+".pending"
        try check(try vault.read(id) != Data([1]),"上一次申请结果未知，请先重新同步证书，禁止重复申请")
        try vault.store(Data([1]),id)
        let reply:Dict
        do {reply=try api.call("issue",t,["csrContent":String(decoding:csr,as:UTF8.self),"machineId":UUID().uuidString,"machineName":"Arca"],true)}
        catch is CertificateQuota {
            try vault.store(Data([0]),id)
            throw Issue("Apple 已拒绝申请，证书额度不足。未撤销任何证书。请确认其他工具的使用情况，额度恢复后重新预检。")
        }
        let row=reply["certRequest"] as? Dict ?? [:]
        guard let identity=try match([row]+certificates(t),t) else{throw Issue("申请后未发现匹配私钥的有效证书，请稍后重新预检")}
        try vault.store(identity.cert,t+".leaf")
        try vault.store(Data([0]),id)
        return identity
    }
    func confirmed(_ old:Snapshot)throws->(Identity,[Data]){
        let t=old.team
        let now=try preflight(old.plans.map{$0.original},device:old.device)
        try check(now.team==t && now.plans==old.plans && now.identity?.cert==old.identity?.cert && now.needsDevice==old.needsDevice && now.cached==old.cached && now.count==old.count && now.available==old.available,"资源已变化，请重新预检")
        let identity=try issue(now)
        try vault.store(Data([0]),t+".pending")
        if now.needsDevice {
            let result=try api.call("enroll",t,["deviceNumber":now.device,"name":"Arca iPhone"],true)
            guard let d=result["device"] as? Dict,(d["deviceNumber"] as? String)?.caseInsensitiveCompare(now.device) == .orderedSame else{throw Issue("注册设备后未确认，请重新同步")}
        }
        var profiles=[Data]()
        for p in now.plans{
            if let value=now.cached[p.mapped]{profiles.append(value);continue}
            var id=p.existing
            if id==nil {
                let sync=try planIDs(team:t,bundles:now.plans.map{$0.original},response:read("ids",t))
                id=sync.first{$0.mapped==p.mapped}?.existing
                if id==nil {
                    let response=try api.call("register",t,["identifier":p.mapped,"name":"Arca "+shortHash(p.mapped)],true)
                    guard let row=response["appId"] as? Dict,row["identifier"] as? String==p.mapped else{throw Issue("注册结果未确认，请重新预检")}
                    id=row["appIdId"] as? String
                }
            }
            guard let id,!id.isEmpty else{throw Issue("App ID 未同步")}
            let result=try api.call("profile",t,["appIdId":id],true)
            guard let row=result["provisioningProfile"] as? Dict,let data=bytes(row["encodedProfile"]) else{throw Issue("描述文件未返回")}
            _=try validate(profile(data),team:t,device:now.device,bundle:p.mapped,cert:identity.cert)
            try vault.store(data,t+"."+p.mapped)
            profiles.append(data)
        }
        return (identity,profiles)
    }
}
