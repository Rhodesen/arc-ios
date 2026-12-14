// Compiled beside the private D13 adapters, without the lab view controller.
import UIKit
import Security
import Network

final class Connection {
    var update: (() -> Void)?
    private(set) var pairing = "未检查"
    private(set) var status = "回环未验证"
    private(set) var verified = false
    private var monitor = NWPathMonitor()
    private var last: NWPath?
    #if ARCA_RP
    private var current: RPAttempt?
    private var lookup: RPDiscovery?
    #endif

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            if let old = self.last, old != path { self.invalidate() }
            self.last = path
        }
        monitor.start(queue: .main)
        NotificationCenter.default.addObserver(self, selector: #selector(invalidate),
                                              name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                              name: UIApplication.didBecomeActiveNotification, object: nil)
        reload()
    }
    deinit { monitor.cancel() }

    private func record() -> Data? {
        var query = LocalRecord.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        guard result == errSecSuccess else {
            pairing = result == errSecItemNotFound ? "未配对" : "配对记录暂不可读"
            return nil
        }
        guard let data = item as? Data, let kind = RecordKind.inspect(data), kind != .classic else {
            pairing = "无可用的 RP 记录"
            return nil
        }
        pairing = "已有配对记录"
        return data
    }
    @objc private func reload() {
        if record() == nil { invalidate() } else { update?() }
    }
    @objc private func invalidate() {
        #if ARCA_RP
        current?.stop()
        current = nil
        lookup?.stop()
        lookup = nil
        #endif
        verified = false
        status = "回环未验证"
        update?()
    }

    #if ARCA_RP
    func check(address: String) {
        guard current == nil, lookup == nil, let ip = IPv4Address(address),
              let data = record() else { update?(); return }
        verified = false
        status = "正在检查回环"
        update?()
        let discovery = RPDiscovery()
        lookup = discovery
        discovery.find { [weak self] port in
            guard let self else { return }
            self.lookup = nil
            let job = RPAttempt(mode: .read, store: { _ in false }, update: { _,_ in })
            self.current = job
            let number = ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = job.run(data, number, UInt16(port ?? 49152))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.current === job else { return }
                    self.current = nil
                    self.verified = result == 0
                    self.status = self.verified ? "回环验证通过" : "回环未通过"
                    self.update?()
                }
            }
        }
    }
    #endif
}
