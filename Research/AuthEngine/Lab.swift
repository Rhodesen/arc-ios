import UIKit
import Security

@main
final class App: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let win = UIWindow(frame: UIScreen.main.bounds)
        win.rootViewController = Lab()
        win.makeKeyAndVisible()
        window = win
        return true
    }
}

private enum CredentialStore {
    struct Failure: Error {}
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "arca.auth.session.v1",
         kSecAttrAccount as String: "single",
         kSecAttrSynchronizable as String: false]
    }
    static func load() throws -> [String: Any]? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(dict.keys) == ["origin","token","adsid","record"] else { throw Failure() }
        return dict
    }
    static func save(_ dict: [String: Any]) throws {
        guard Set(dict.keys) == ["origin","token","adsid","record"] else { throw Failure() }
        let changes: [String: Any] = [
            kSecValueData as String: try JSONSerialization.data(withJSONObject: dict),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(changes) { _, v in v } as CFDictionary,nil) == errSecSuccess else { throw Failure() }
        } else if status != errSecSuccess { throw Failure() }
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw Failure() }
    }
}

private func progress(_ n: Int32) {
    DispatchQueue.main.async { Lab.current?.progress(Int(n)) }
}
private func authenticate(_ input: Data) -> Data? {
    guard let result = String(decoding: input, as: UTF8.self).withCString({ arca_run($0, progress) }) else { return nil }
    defer { arca_free(result) }
    return Data(bytes: result, count: strlen(result))
}

final class Lab: UIViewController {
    static weak var current: Lab?
    let address = UITextField(), email = UITextField(), password = UITextField(), code = UITextField()
    let status = UILabel(), disclosure = UILabel()
    let login = UIButton(type: .system), verify = UIButton(type: .system), cancel = UIButton(type: .system)
    let forget = UIButton(type: .system), restore = UIButton(type: .system)
    let cover = UIView()
    var busy = false, stopping = false
    let stages = ["检查设置","Mac 辅助服务","Apple 账户","输入验证码","Apple 验证码校验","开发者令牌","开发者团队","验证码未通过，请重试","团队权限查询"]
    let defaultOrigin = "https://ani.sidestore.io"

    override func viewDidLoad() {
        super.viewDidLoad()
        Lab.current = self
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20)])
        scroll.keyboardDismissMode = .interactive
        let title = UILabel()
        title.text = "Arca · P04"
        title.font = .preferredFont(forTextStyle: .title2)
        disclosure.text = "辅助服务可见 IP、随机注册标识及注册材料。密码、验证码和开发者会话仅用于 Apple。重启后沿用获准地址，不自动换服。"
        disclosure.font = .preferredFont(forTextStyle: .footnote)
        disclosure.numberOfLines = 0
        status.numberOfLines = 0
        status.text = "尚未登录"
        for (field, hint) in [(address,"Mac V3 服务 HTTPS 地址"),(email,"Apple ID"),(password,"密码"),(code,"六位验证码")] {
            field.placeholder = hint
            field.borderStyle = .roundedRect
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
        }
        address.text = defaultOrigin
        address.keyboardType = .URL
        email.keyboardType = .emailAddress
        email.textContentType = .username
        password.isSecureTextEntry = true
        password.textContentType = .password
        code.keyboardType = .numberPad
        code.textContentType = .oneTimeCode
        code.isSecureTextEntry = true
        for (button,label,action) in [(login,"登录",#selector(startLogin)),(verify,"提交验证码",#selector(submit)),(cancel,"取消",#selector(stop)),(restore,"重新验证已保存会话",#selector(resumeSession)),(forget,"清除本机会话及注册记录",#selector(clearSession))] {
            button.setTitle(label, for: .normal)
            button.addTarget(self, action: action, for: .touchUpInside)
        }
        for item: UIView in [title,status,code,verify,cancel,address,email,password,login,disclosure,restore,forget] {
            stack.addArrangedSubview(item)
        }
        setBusy(false)
        cover.backgroundColor = .systemBackground
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleHeight,.flexibleWidth]
        cover.isHidden = true
        view.addSubview(cover)
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showContent), name: UIApplication.didBecomeActiveNotification, object: nil)
        resumeSession()
    }
    @objc func hide() { cover.isHidden = false }
    @objc func showContent() { cover.isHidden = true }
    func setBusy(_ active: Bool) {
        busy = active
        stopping = false
        cancel.isHidden = !active
        code.isHidden = true
        verify.isHidden = true
        for item: UIView in [login,password,email,restore,forget,address] { item.isHidden = active }
    }
    @objc func resumeSession() {
        guard !busy else { return }
        do {
            guard let saved = try CredentialStore.load(), let origin = saved["origin"] as? String else {
                restore.isHidden = true
                forget.isHidden = true
                return
            }
            address.text = origin
            execute(saved, restore: true)
        } catch { status.text = "无法读取钥匙串，请在解锁后重试。" }
    }
    @objc func startLogin() {
        guard !busy, let host = address.text, !host.isEmpty, email.hasText, password.hasText else {
            status.text = "请填写服务地址、Apple ID 和密码。"; return
        }
        view.endEditing(true)
        do {
            let saved = try CredentialStore.load()
            if let saved, saved["origin"] as? String != host {
                status.text = "当前记录已绑定其他服务。换服前请先清除本机会话。"
                return
            }
            let alert = UIAlertController(title:"允许使用此辅助服务？",message:host + "\n\n" + (disclosure.text ?? "") + "\n仅使用你信任的服务。成功后仅保存令牌、账户标识和注册材料到本机钥匙串。",preferredStyle:.alert)
            alert.addAction(UIAlertAction(title:"取消",style:.cancel){ _ in self.password.text = nil })
            alert.addAction(UIAlertAction(title:"同意并登录",style:.default){ _ in
                guard self.address.text == host else { return }
                self.execute(saved,restore:false)
            })
            present(alert,animated:true)
        } catch { status.text = "无法读取已绑定的服务，已停止登录。" }
    }
    func execute(_ saved: [String:Any]?,restore: Bool) {
        let object: [String:Any] = ["origin":address.text ?? "","email":restore ? "" : email.text ?? "",
            "password":restore ? "" : password.text ?? "","saved":saved as Any? ?? NSNull(),"restore":restore,"consent":true]
        password.text = nil
        code.text = nil
        view.endEditing(true)
        do {
            let input = try JSONSerialization.data(withJSONObject:object)
            setBusy(true)
            status.text = restore ? "正在验证已保存会话…" : "正在登录…"
            DispatchQueue.global(qos:.userInitiated).async {
                let reply = authenticate(input)
                DispatchQueue.main.async { self.finish(reply,restored:restore) }
            }
        } catch { status.text = "登录参数错误。" }
    }
    func progress(_ n:Int) {
        if stopping { arca_cancel(); return }
        guard busy, stages.indices.contains(n) else { return }
        status.text = stages[n]
        if n == 3 || n == 7 {
            verify.isHidden = false
            code.isHidden = false
            code.becomeFirstResponder()
        }
    }
    @objc func submit() {
        guard let value = code.text, value.withCString({ arca_code($0) }) == 1 else {
            status.text = "请输入六位数字验证码。"; return
        }
        view.endEditing(true)
        code.text = nil
        code.isHidden = true
        verify.isHidden = true
    }
    @objc func stop() {
        stopping = true
        arca_cancel()
        status.text = "正在取消…"
    }
    @objc func clearSession() {
        let sheet = UIAlertController(title:"清除此设备的授权记录？",message:"下一次需重新登录。不会吊销证书。",preferredStyle:.alert)
        sheet.addAction(UIAlertAction(title:"取消",style:.cancel))
        sheet.addAction(UIAlertAction(title:"清除",style:.destructive){ _ in
            do {
                try CredentialStore.remove()
                self.status.text = "本机记录已清除"
                self.email.text = nil
                self.password.text = nil
                self.restore.isHidden = true
                self.forget.isHidden = true
            } catch { self.status.text = "钥匙串清除失败。" }
        })
        present(sheet,animated:true)
    }
    func finish(_ data:Data?,restored:Bool) {
        let stopped = stopping
        setBusy(false)
        code.text = nil
        view.endEditing(true)
        do {
            guard !stopped else { status.text = "已取消"; return }
            guard let data, let result = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
                status.text = "认证引擎未返回有效结果。"; return
            }
            if result["cancelled"] != nil { status.text = "已取消"; return }
            if result["timeout"] != nil { status.text = "请求超时，请稍后重试。"; return }
            if let n = result["failed"] as? Int, stages.indices.contains(n) {
                let number = result["code"] as? Int ?? 0
                let hint = number == 503 ? "服务暂不可用" : number == 401 ? "授权遭拒" : number == -80046 ? "认证材料被拒" : number == 429 ? "请求受限" : "未通过"
                status.text = stages[n] + " · " + hint + (number == 0 ? "" : " (\(number))") + (restored ? "\n会话未验证，记录未删除。可重试或重新登录。" : "")
                return
            }
            guard let saved = result["saved"] as? [String:Any], let teams = result["teams"] as? [[String:Any]], let checks = result["checks"] as? [Int] else { status.text = "未取得完整团队响应。"; return }
            var lines = [restored ? "会话恢复，团队查询成功" : "团队查询成功"]
            if teams.isEmpty { lines.append("Apple 未返回可用团队。") }
            for team in teams {
                let kind = ["free":"免费","paid":"付费"][team["type"] as? String ?? ""] ?? "类型未知"
                lines.append((team["name"] as? String ?? "未返回名称") + " · " + kind)
            }
            if !teams.isEmpty {
                lines.append("首个团队 · 只读检查")
                for (i,name) in ["证书","App IDs","描述文件"].enumerated() {
                    let value = checks.indices.contains(i) ? checks[i] : 0
                    let text = value == 1 ? "可读取" : value == 0 ? "未确认" : value == -1 ? "辅助服务失败" : "失败 \(value)"
                    lines.append(name + " · " + text)
                }
            }
            do { try CredentialStore.save(saved); lines.append("钥匙串已保存") }
            catch { lines.append("钥匙串保存失败，下次可能需要重新登录。") }
            email.text = nil
            status.text = lines.joined(separator:"\n")
        } catch { status.text = "认证结果无法解析。" }
    }
}
