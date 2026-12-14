import Security
import UniformTypeIdentifiers
import UIKit
import Network

@main
final class LabApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = LabController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

final class LabController: UIViewController {
    private let manager = TransportManager()
    private let monitor = NWPathMonitor()
    private var paths = PathChanges<NWPath>()
    private var activeTrace: ProbeTrace?
    private enum StopSource: String { case user, path, editing, background, resume }
    private var generation = 0
    private var pendingChange: Task<Void, Never>?
    private var busy = false
    private var lastGood: Endpoint?
    private var history = [String]()
    private let target = UITextField()
    private let port = UITextField()
    private let pairing = UILabel()
    private let traceLabel = UILabel()
    private let selectedName = UILabel()
    private var activePicker: UIDocumentPickerViewController?
    private var processingFile = false
    private var importSteps = [String]()
    private var importWatch: Timer?
    private let status = UILabel()
    private let failure = UILabel()
    private let log = UILabel()
    private let cover = UIView()
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .onDrag
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        let title = UILabel()
        title.text = "Arca Transport Lab · D9"
        title.font = .preferredFont(forTextStyle: .title1)
        title.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(title)
        let note = UILabel()
        note.text = "默认候选 · 10.7.0.1，端口 62078。仅在确认是本机 Device IP 后测试。自定义地址请直接修改下方输入框。L3 不验证身份。"
        note.numberOfLines = 0
        stack.addArrangedSubview(note)
        for field in [target, port] {
            field.placeholder = field === target ? "Device IPv4" : "Port"
            field.keyboardType = field === target ? .decimalPad : .numberPad
            field.borderStyle = .roundedRect
            field.autocorrectionType = .no
            field.addTarget(self, action: #selector(edited), for: .editingChanged)
            stack.addArrangedSubview(field)
        }
        target.text = "10.7.0.1"
        target.accessibilityLabel = "Device IPv4"
        port.accessibilityLabel = "Port"
        port.text = "62078"
        status.text = "等待测试 · 尚无协议结果"
        failure.text = "最近失败 · 无"
        for label in [status, failure, log] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
        }
        stack.addArrangedSubview(status)
        stack.addArrangedSubview(failure)
        pairing.numberOfLines = 0
        stack.addArrangedSubview(pairing)
        refreshRecord()
        let hint = UILabel()
        hint.numberOfLines = 0
        hint.text = "轻点一个本机配对文件。识别成功后替换旧副本，原文件不变。"
        stack.addArrangedSubview(hint)
        button("本地导入配对文件", #selector(openLocalPicker))
        selectedName.lineBreakMode = .byTruncatingMiddle
        selectedName.accessibilityIdentifier = "LocalFilename"
        selectedName.isHidden = true
        stack.addArrangedSubview(selectedName)
        traceLabel.numberOfLines = 0
        traceLabel.accessibilityIdentifier = "ImportTrace"
        traceLabel.font = .preferredFont(forTextStyle: .footnote)
        traceLabel.text = "导入记录 · 等待操作"
        stack.addArrangedSubview(traceLabel)
        button("删除本地副本", #selector(deleteRecord))
        let scope = UILabel()
        scope.numberOfLines = 0
        scope.text = "仅识别文件结构，版本与来源未知。下方连接测试不使用配对文件。卸载前请删除钥匙串副本。"
        stack.addArrangedSubview(scope)
        button("Test connection", #selector(runTest))
        button("Cancel", #selector(cancel))
        button("Retry", #selector(runTest))
        button("Clear logs", #selector(clear))
        button("Copy sanitized diagnostics", #selector(copyReport))
        stack.addArrangedSubview(log)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        view.addSubview(cover)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.pathUpdated(path) }
        }
        monitor.start(queue: DispatchQueue(label: "LabPath"))
    }

    deinit { monitor.cancel() }

    private func button(_ title: String, _ action: Selector) {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.addTarget(self, action: action, for: .touchUpInside)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        stack.addArrangedSubview(b)
    }

    private func record(_ result: Outcome, milliseconds: Int = 0, trace: ProbeTrace? = nil, source: StopSource? = nil) {
        let line = result.report(milliseconds: milliseconds)
        status.text = line + (result == .matched ? " · QueryType 匹配 com.apple.mobile.lockdown，未认证" : " · 未验证协议")
        if result != .matched { failure.text = "最近失败 · " + result.advice }
        let detail = trace?.summary ?? ""
        let stop = source.map { " cancel=" + $0.rawValue } ?? ""
        let entry = "D9 " + line + stop + (detail.isEmpty ? "" : "\n" + detail)
        history = Array((history + [entry]).suffix(12))
        log.text = history.joined(separator: "\n")
    }

    @objc private func runTest() {
        guard !busy, cover.isHidden else { return }
        view.endEditing(true)
        guard let host = target.text, !host.isEmpty else { return record(.noEndpoint) }
        guard let endpoint = Endpoint(host, port.text ?? "") else { return record(.configuration) }
        let trace = ProbeTrace()
        activeTrace = trace
        busy = true
        generation += 1
        let ticket = generation
        let existing = lastGood == endpoint ? endpoint : nil
        status.text = "L0 · 检查当前输入的候选端点…"
        let start = ProcessInfo.processInfo.systemUptime
        Task {
            await pendingChange?.value
            guard ticket == generation else { return }
            let results = await manager.run([], existing: existing, manual: endpoint, trace: trace)
            guard ticket == generation else { return }
            activeTrace = nil
            busy = false
            let result = results.last ?? .noEndpoint
            lastGood = result == .matched ? endpoint : nil
            record(result, milliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000), trace: trace)
        }
    }

    private func reset(_ reason: Outcome, source: StopSource, active: Bool? = nil) {
        if busy { record(reason, trace: activeTrace, source: source) }
        activeTrace = nil
        generation += 1
        lastGood = nil
        busy = false
        let previous = pendingChange
        pendingChange = Task { [manager] in
            await previous?.value
            await manager.invalidate(reason)
            if let active { await manager.setActive(active) }
        }
    }

    @objc private func edited() {
        reset(.changed, source: .editing)
        status.text = "输入已变更 · 等待测试"
    }

    private func pathUpdated(_ path: NWPath) {
        guard paths.update(path) else { return }
        reset(.changed, source: .path)
        status.text = "网络变化 · 确认目标仍属于本人后点 Retry"
    }

    @objc private func pause() {
        cover.isHidden = false
        reset(.changed, source: .background, active: false)
        status.text = "已暂停 · 返回后请重新测试"
    }

    @objc private func resume() {
        cover.isHidden = true
        reset(.changed, source: .resume, active: true)
    }

    @objc private func cancel() {
        guard busy else { return }
        reset(.cancelled, source: .user)
    }

    @objc private func clear() {
        history.removeAll()
        log.text = nil
        failure.text = "最近失败 · 无"
    }

    @objc private func copyReport() {
        guard !history.isEmpty else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": history.joined(separator: "\n")]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        UIAccessibility.post(notification: .announcement, argument: "已复制脱敏诊断")
    }
}

private extension Outcome {
    var advice: String {
        switch self {
        case .noEndpoint: return "填写已确认的设备目标"
        case .configuration: return "核对 IPv4 与端口（1–65535）"
        case .refused: return "连接被拒绝，核对端口"
        case .connectTimeout: return "连接超时，核对路径"
        case .responseTimeout: return "已连接，等待协议响应超时"
        case .closedBeforeRequest: return "请求发送前连接已关闭，核对设备目标与回环路径"
        case .emptyReply: return "本地写入后未收到响应，无法判断是否需要配对"
        case .interrupted: return "连接中断，请复制下方阶段诊断"
        case .invalid, .oversized: return "响应无效或超限，核对协议"
        case .permission: return "系统拒绝访问，请检查权限"
        case .pairing: return "对端返回配对相关错误，停止测试"
        case .unreachable: return "端点不可达，核对目标与路由"
        case .cancelled: return "已取消"
        case .changed: return "路径已变更，请重新确认"
        case .unsupported: return "当前系统不支持所需连接"
        case .inactive: return "返回前台后再试"
        case .busy: return "等待当前测试结束"
        case .loopbackStopped: return "回送服务未运行"
        case .peerUnavailable: return "本地 peer 不可用"
        case .portBusy: return "端口占用，请核对已有服务"
        case .matched: return "类型匹配"
        }
    }
}

extension LabController: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private func refreshRecord() {
        var query = LocalRecord.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        if result == errSecItemNotFound {
            pairing.text = "未导入 · 未认证"
        } else if result == errSecSuccess, let bytes = item as? Data, let kind = RecordKind.inspect(bytes) {
            pairing.text = "本机保存 · " + kind.rawValue + " · 未认证"
        } else {
            pairing.text = "本机记录不可读 · 未认证"
        }
    }

    private func step(_ text: String) {
        importSteps.append(text)
        traceLabel.text = importSteps.enumerated().map { "\($0.offset + 1) · \($0.element)" }.joined(separator: "\n")
        view.layoutIfNeeded()
        if let scroll = stack.superview as? UIScrollView {
            let frame = traceLabel.convert(traceLabel.bounds, to: scroll)
            scroll.scrollRectToVisible(frame, animated: false)
        }
    }

    @objc private func openLocalPicker() {
        view.endEditing(true)
        guard !processingFile, activePicker == nil, presentedViewController == nil, view.window != nil else {
            step("已有操作进行中，请等待")
            return
        }
        selectedName.isHidden = true
        selectedName.text = nil
        importSteps.removeAll()
        step("已点击导入")
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        picker.delegate = self
        activePicker = picker
        step("已设置代理 · 正在展示")
        present(picker, animated:true) {
            guard self.activePicker === picker else { return }
            picker.presentationController?.delegate = self
            self.step("选择器已展示 · 等待系统回调")
        }
        importWatch = Timer.scheduledTimer(timeInterval: 60, target: self,
            selector: #selector(checkPicker), userInfo: nil, repeats: false)
    }

    @objc private func checkPicker() {
        guard let picker = activePicker else { return }
        guard picker.presentingViewController != nil else {
            endPicker()
            step("选择器已关闭，未收到文件")
            return
        }
        let linked = picker.delegate === self
        step(linked ? "代理仍在 · 未收到文件" : "选择器代理失效")
        let alert = UIAlertController(title:"系统还没有返回文件",
            message:"尚未收到文件。若点选后一直停留，请结束选择。原记录未改变。",
            preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"继续选择",style:.cancel))
        alert.addAction(UIAlertAction(title:"结束选择",style:.default) { _ in
            guard self.activePicker === picker else { return }
            self.endPicker()
            self.step("已结束 · 系统未返回文件")
            self.dismiss(animated:true)
        })
        if picker.presentedViewController == nil { picker.present(alert,animated:true) }
    }

    private func endPicker() {
        importWatch?.invalidate()
        importWatch = nil
        activePicker = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === activePicker {
            endPicker()
            step("已取消 · 未收到文件")
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === activePicker else { return } // duplicate after interactive dismissal
        endPicker()
        step("已取消 · 未更改记录")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === activePicker else {
            step("忽略过期选择 · 未读取")
            return
        }
        endPicker()
        step("已收到文件回调 · 代理有效")
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
            step("未读取 · 请只选择一个文件")
            return
        }
        // UIKit owns the import URL. Finish the bounded read before returning
        // from the delegate. Only immutable bytes cross into the background.
        selectedName.text = url.lastPathComponent
        selectedName.isHidden = false
        let bytes: Data
        do {
            bytes = try LocalRecord.readCopy(url, report:step)
            step("读取成功 · \(bytes.count) 字节")
        } catch {
            step("停止 · " + ImportFailure.classify(error, fallback:.read).rawValue)
            return
        }
        processingFile = true
        DispatchQueue.global(qos: .userInitiated).async {
            func report(_ line: String) {
                DispatchQueue.main.async { self.step(line) }
            }
            do {
                try ImportFile.process(bytes, report:report, save:LocalRecord.save)
            } catch {
                report("停止 · " + ImportFailure.classify(error, fallback:.read).rawValue)
            }
            DispatchQueue.main.async {
                self.processingFile = false
                self.refreshRecord()
            }
        }
    }

    @objc private func deleteRecord() {
        guard !processingFile else { step("正在导入，请稍后删除"); return }
        let alert = UIAlertController(title:"删除钥匙串副本？", message:"原文件不受影响。", preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"取消",style:.cancel))
        alert.addAction(UIAlertAction(title:"删除",style:.destructive) { _ in
            let status = SecItemDelete(LocalRecord.query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound {
                self.selectedName.text = nil
                self.selectedName.isHidden = true
                self.importSteps.removeAll()
                self.step("本机副本已删除")
                self.refreshRecord()
            }
            else { self.pairing.text = "删除失败，请解锁后重试" }
        })
        present(alert,animated:true)
    }
}

private enum LocalRecord {
    static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"Arca.TransportLab.local",
         kSecAttrAccount as String:"record",
         kSecAttrSynchronizable as String:false]
    }

    static func readCopy(_ url: URL, report: (String) -> Void) throws -> Data {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let temp = fm.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard parent == temp || parent.hasPrefix(temp + "/") else { throw ImportFailure.permission }
        let attributes = try fm.attributesOfItem(atPath:url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ImportFailure.unavailable }
        report("已确认应用临时副本")
        let result = Result { try ImportFile.read(url) }
        do { try fm.removeItem(at:url) }
        catch {
            report("临时副本清理失败 · 不保存")
            throw ImportFailure.permission
        }
        return try result.get()
    }

    static func save(_ bytes: Data) throws {
        let attributes: [String:Any] = [kSecValueData as String:bytes,
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes){_,new in new} as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw ImportFailure.storage }
        var check = query
        check[kSecReturnData as String] = true
        var stored: CFTypeRef?
        guard SecItemCopyMatching(check as CFDictionary,&stored) == errSecSuccess,
              (stored as? Data) == bytes else { throw ImportFailure.verify }
    }
}
