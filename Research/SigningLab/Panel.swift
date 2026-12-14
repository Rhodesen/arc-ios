import UniformTypeIdentifiers

struct SigningVault:Vault {
    func query(_ id:String)->Dict {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"arca.signing.v1",
         kSecAttrAccount as String:id,kSecAttrSynchronizable as String:false]
    }
    func read(_ id:String)throws->Data? {
        var q=query(id)
        q[kSecReturnData as String]=true
        var value:CFTypeRef?
        let s=SecItemCopyMatching(q as CFDictionary,&value)
        if s==errSecItemNotFound{return nil}
        guard s==errSecSuccess,let data=value as? Data else{throw Issue("签名钥匙串读取失败")}
        return data
    }
    func store(_ data:Data,_ id:String)throws{
        let q=query(id)
        let attrs:Dict=[kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,kSecValueData as String:data]
        var code=SecItemAdd(q.merging(attrs){_,v in v} as CFDictionary,nil)
        if code==errSecDuplicateItem && !id.hasSuffix(".key") {
            code=SecItemUpdate(q as CFDictionary,attrs as CFDictionary)
        }
        try check(code==errSecSuccess,"签名材料未安全存储，已停止")
    }
}

extension Lab {
    @objc func signingLab(){
        guard !busy else{return}
        do{
            guard let saved=try CredentialStore.load() else{throw Issue("未找到 P04 会话，请检查覆盖安装时的签名身份和 Bundle ID。")}
            let panel=SigningPanel()
            panel.manager=Materials(api:Portal(saved:saved),vault:SigningVault())
            panel.modalPresentationStyle = .fullScreen
            present(panel,animated:true)
        }catch{status.text=(error as? Issue)?.text ?? "钥匙串不可用"}
    }
}
final class SigningPanel:UIViewController, UIDocumentPickerDelegate {
    var manager:Materials!
    let label=UILabel(), buttons=UIStackView()
    var work:URL?
    var working=false
    weak var exportPicker:UIDocumentPickerViewController?
    let queue=DispatchQueue(label:"arca.sign.local")
    let sample=Bundle.main.url(forResource:"Probe",withExtension:"fixture")
    override func viewDidLoad(){
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let stack=UIStackView()
        stack.axis = .vertical
        stack.spacing=12
        stack.translatesAutoresizingMaskIntoConstraints=false
        view.addSubview(stack)
        let scroll=UIScrollView()
        label.numberOfLines=0
        label.translatesAutoresizingMaskIntoConstraints=false
        scroll.addSubview(label)
        buttons.axis = .vertical
        stack.addArrangedSubview(scroll)
        stack.addArrangedSubview(buttons)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20),
            stack.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor,constant:12),
            stack.bottomAnchor.constraint(equalTo:view.safeAreaLayoutGuide.bottomAnchor,constant:-12),
            label.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            label.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),
            label.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),
            label.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor)])
        label.text="P05 · 本地签名\n首次建议使用自有测试应用。预检只读，确认后才可写入。只导入有权签名的可信 IPA。输出包含设备描述文件，请仅保存在本机。"
        reset()
    }
    func clear(){buttons.arrangedSubviews.forEach{$0.removeFromSuperview()}}
    func add(_ name:String,_ action:@escaping ()->Void){
        let b=UIButton(type:.system)
        b.setTitle(name,for:.normal)
        b.addAction(UIAction{_ in action()},for:.touchUpInside)
        buttons.addArrangedSubview(b)
    }
    func reset(){
        working=false
        clear()
        if let folder=work{
            do {try fm.removeItem(at:folder);work=nil}
            catch{label.text=(label.text ?? "")+"\n临时目录清理失败，请重新启动应用。"}
        }
        add("预检自有测试应用"){[weak self] in
            guard let self,let sample=self.sample else{return}
            self.prepare(sample)
        }
        add("导入 IPA"){[weak self] in
            let picker=UIDocumentPickerViewController(forOpeningContentTypes:[.item],asCopy:false)
            picker.delegate=self
            self?.present(picker,animated:true)
        }
        add("返回账户"){[weak self] in self?.dismiss(animated:true)}
    }
    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController){label.text="已取消";reset()}
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]){
        if controller === exportPicker {
            label.text="已导出。未执行安装。"
            reset()
        }else if let url=urls.first {prepare(url)}
        else{label.text="没有文件";reset()}
    }
    static var base:URL{fm.temporaryDirectory.appendingPathComponent("ArcaP05")}
    static func cleanup(){
        if fm.fileExists(atPath:base.path){do{try fm.removeItem(at:base)}catch{return}}
    }
    func fail(_ error:Error){
        let message=(error as? Issue)?.text ?? "本地文件处理失败，检查格式、权限和空间。"
        DispatchQueue.main.async{self.label.text=message; self.reset()}
    }
    func prepare(_ input:URL){
        guard !working else{return}
        working=true
        clear()
        label.text="正在检查 IPA 和本机签名条件…"
        let folder=Self.base.appendingPathComponent(UUID().uuidString)
        work=folder
        queue.async {
            do {
                try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
                let scoped=input.startAccessingSecurityScopedResource()
                defer{if scoped{input.stopAccessingSecurityScopedResource()}}
                let copy=folder.appendingPathComponent("input.ipa")
                let size=try input.resourceValues(forKeys:[.fileSizeKey]).fileSize
                try check((size ?? Int.max)<=268435456,"输入文件过大或未下载到本机")
                try fm.copyItem(at:input,to:copy)
                let pkg=try Package(input:copy,work:folder)
                DispatchQueue.main.async{self.choose(pkg,copy,1,[])}
            }catch{self.fail(error)}
        }
    }
    func choose(_ pkg:Package,_ copy:URL,_ i:Int,_ removed:Set<String>){
        clear()
        if i<pkg.parts.count {
            let ext=pkg.parts[i]
            label.text="扩展 \(ext.id)\n移除将禁用该扩展提供的小组件、分享等对应功能，依赖它的应用也可能异常。"
            add("保留"){[weak self] in self?.choose(pkg,copy,i+1,removed)}
            add("仅从输出中移除"){[weak self] in self?.choose(pkg,copy,i+1,removed.union([ext.folder.lastPathComponent]))}
            add("取消"){[weak self] in self?.reset()}
            return
        }
        label.text="只读同步证书、App IDs、设备和描述文件…"
        queue.async{
            do{
                var plan=pkg
                if !removed.isEmpty {
                    try fm.removeItem(at:pkg.root)
                    plan=try Package(input:copy,work:pkg.work,remove:removed)
                }
                try plan.checkRights()
                guard let file=Bundle.main.url(forResource:"embedded",withExtension:"mobileprovision"),
                      let ids=try profile(Data(contentsOf:file))["ProvisionedDevices"] as? [String],ids.count==1 else{
                    throw Issue("当前签名描述文件无法唯一确定本机，请使用仅含本机的开发描述文件。未写入账户。")
                }
                let final=plan
                let snapshot=try self.manager.preflight(final.parts.map{$0.id},device:ids[0])
                DispatchQueue.main.async{self.review(final,snapshot)}
            }catch{self.fail(error)}
        }
    }
    func review(_ pkg:Package,_ snapshot:Snapshot){
        label.text="预检完成 · 尚未写入\n"+snapshot.summary+"\n只授权以上操作，失败时已完成的注册可能保留。"
        add("确认上述账户操作并签名"){[weak self] in
            guard let self,self.buttons.arrangedSubviews.count>0 else{return}
            self.clear()
            self.label.text="重新核对资源、获取材料并在本机签名…"
            self.queue.async{
                do{
                    let (identity,profiles)=try self.manager.confirmed(snapshot)
                    let output=try pkg.sign(snapshot,identity,profiles)
                    DispatchQueue.main.async{
                        self.label.text="签名和输出校验通过。未安装、未验证运行。"
                        self.add("保存签名 IPA"){[weak self] in
                            let picker=UIDocumentPickerViewController(forExporting:[output],asCopy:true)
                            self?.exportPicker=picker
                            picker.delegate=self
                            self?.present(picker,animated:true)
                        }
                        self.add("丢弃输出并返回"){[weak self] in self?.reset()}
                    }
                }catch{self.fail(error)}
            }
        }
        add("取消，不写入"){[weak self] in self?.label.text="已取消，未写入账户";self?.reset()}
    }
}
