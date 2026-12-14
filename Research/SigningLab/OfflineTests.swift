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
        let key=try Data(contentsOf:root.appendingPathComponent("bundle"))
        for _ in 1...2{
            let done=key.withUnsafeBytes{p5_sign(pkg.app.path,root.path,1,$0.bindMemory(to:UInt8.self).baseAddress,Int32(key.count))}
            try check(done==1,"zsign")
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
