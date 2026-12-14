import Foundation
func rejects(_ operation:() throws->Void)throws{
    do {try operation()}catch{return}
    throw Issue("Negative test accepted")
}
@main enum Suite {
    static func main()throws{
        let root=URL(fileURLWithPath:fm.currentDirectoryPath)
        let identities=["org.example.probe","org.example.probe.share"]
        let plans=try planIDs(team:"fixture",bundles:identities,response:["appIds":[Dict](),"availableQuantity":2])
        let first:Dict=["identifier":plans[0].mapped,"appIdId":"A"]
        let partial=try planIDs(team:"fixture",bundles:identities,response:["appIds":[first],"availableQuantity":1])
        precondition(partial[0].existing=="A" && partial[1].mapped==plans[1].mapped)
        for source:Dict in [["appIds":[Dict]()],["appIds":[first],"availableQuantity":0],["appIds":[first,first],"availableQuantity":2]]{
            try rejects{_=try planIDs(team:"fixture",bundles:identities,response:source)}
        }
        let cert=try Data(contentsOf:root.appendingPathComponent("leaf"))
        try recovery(cert)
        var desc:Dict=["TeamIdentifier":["A"],"ApplicationIdentifierPrefix":["A"],"ExpirationDate":Date().addingTimeInterval(60),"CreationDate":Date().addingTimeInterval(-60),"ProvisionedDevices":["test"],"DeveloperCertificates":[cert],"Entitlements":["application-identifier":"A.bundle","com.apple.developer.team-identifier":"A","get-task-allow":true,"keychain-access-groups":["A.*"]] as Dict]
        _=try validate(desc,team:"A",device:"test",bundle:"bundle",cert:cert)
        for k in Array(desc.keys){
            var invalid=desc
            invalid.removeValue(forKey:k)
            try rejects{_=try validate(invalid,team:"A",device:"test",bundle:"bundle",cert:cert)}
        }
        desc["ExpirationDate"]=Date().addingTimeInterval(-2)
        try rejects{_=try validate(desc,team:"A",device:"test",bundle:"bundle",cert:cert)}
        try rejects{_=try profile(Data(contentsOf:root.appendingPathComponent("0.profile")))}
        print("Quota, mapping recovery and profile constraints passed")
        for i in 0...6{
            let dir=root.appendingPathComponent("bad\(i)")
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            precondition(p5_unpack("\(i).zip",dir.path)==0)
        }
        print("Seven unsafe ZIP cases rejected")
        let input=root.appendingPathComponent("source.ipa")
        let original=try Data(contentsOf:input)
        let pkg=try Package(input:input,work:root)
        try pkg.checkRights()
        precondition(pkg.parts.count==2 && pkg.images.count==4)
        let stripped=try Package(input:input,work:root.appendingPathComponent("stripped"),remove:["Share.appex"])
        precondition(stripped.parts.count==1 && stripped.images.count==3)
        let key=try Data(contentsOf:root.appendingPathComponent("bundle"))
        for _ in 1...2{
            let done=key.withUnsafeBytes{p5_sign(pkg.app.path,root.path,2,$0.bindMemory(to:UInt8.self).baseAddress,Int32(key.count))}
            try check(done==1,"zsign")
            for url in pkg.images {try Image(Data(contentsOf:url)).verify(cert)}
            let embedded=try Data(contentsOf:pkg.parts[1].folder.appendingPathComponent("embedded.mobileprovision"))
            try check(try embedded==Data(contentsOf:root.appendingPathComponent("1.profile")),"wrong extension profile")
            var data=try Data(contentsOf:pkg.parts[0].executable)
            let image=try Image(data)
            guard let ent=image.slots[5],let der=image.slots[7] else{throw Issue("missing rights")}
            try image.verify(cert,files:[1:Data(contentsOf:pkg.app.appendingPathComponent("Info.plist")),3:Data(contentsOf:pkg.app.appendingPathComponent("_CodeSignature/CodeResources")),5:ent,7:der])
            data[1024]^=1
            try rejects{try Image(data).verify(cert)}
        }
        _=try repack(pkg.root,root)
        try check(try Data(contentsOf:input)==original,"input changed")
        print("arm64 signed twice, CMS, page and special hashes, tamper, round trip and source preservation passed")
    }
}

final class MemoryVault:Vault {
    var values=[String:Data]()
    func read(_ id:String)throws->Data?{values[id]}
    func store(_ data:Data,_ id:String)throws{values[id]=data}
}
final class SyntheticPortal:DeveloperAPI{
    var remaining=2
    var writes=[String]()
    var registered=[Dict]()
    var certs=[Dict]()
    func call(_ op:String,_ team:String,_ args:Dict,_ consent:Bool)throws->Dict {
        if consent{writes.append(op)}
        switch op {
        case "teams":return ["teams":[["teamId":"FixtureTeam"]]]
        case "ids":return ["availableQuantity":remaining,"appIds":registered]
        case "certs":return ["certificates":certs]
        case "profiles":return ["provisioningProfiles":[Dict]()]
        case "devices":return ["devices":[["deviceNumber":"fixture"]]]
        case "register":
            var row=args
            row["appIdId"]="test"
            registered.append(row)
            remaining-=1
            throw Issue("lost response")
        default:throw Issue("server unavailable")
        }
    }
}
func recovery(_ cert:Data)throws{
    let portal=SyntheticPortal(), vault=MemoryVault()
    let client=Materials(api:portal,vault:vault)
    func preflight()throws->Snapshot{try client.preflight(["org.example.demo"],device:"fixture")}
    let plan=try preflight()
    precondition(portal.writes.isEmpty)
    portal.remaining=1
    try rejects{_=try client.confirmed(plan)}
    precondition(portal.writes.isEmpty)
    try rejects{_=try client.confirmed(preflight())}
    try rejects{_=try client.confirmed(preflight())}
    precondition(portal.writes==["issue"])
    portal.certs=[["certContent":cert]]
    let noKey=try preflight()
    precondition(noKey.identity==nil)
    vault.values["FixtureTeam.key"]=try Data(contentsOf:URL(fileURLWithPath:"private.der"))
    let ready=try preflight()
    precondition(ready.identity != nil)
    try rejects{_=try client.confirmed(ready)}
    let synced=try preflight()
    precondition(synced.plans[0].existing=="test")
    try rejects{_=try client.confirmed(synced)}
    precondition(portal.writes==["issue","register","profile"])
    print("No writes on drift, no double CSR, lost registration recovered and certificate reused")
}
