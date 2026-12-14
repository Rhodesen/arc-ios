import UIKit

final class Account: UITableViewController {
    private let link: Connection
    private let sections = ["Apple Account", "Signing & Certificates", "App IDs",
                            "Refresh & Shortcuts", "Settings", "Diagnostics"]
    private let icons = ["person.crop.circle", "checkmark.seal", "rectangle.stack",
                         "arrow.clockwise", "gearshape", "waveform.path.ecg"]
    private let values = ["未登录 · 登录暂不可用", "未获取", "未获取", "暂未开放", "外观", ""]

    init(_ link: Connection) {
        self.link = link
        super.init(style: .insetGrouped)
        title = "Account"
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = DS.paper
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let i = path.row
        let c = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        c.backgroundColor = DS.card
        c.textLabel?.text = sections[i]
        c.textLabel?.textColor = DS.ink
        c.detailTextLabel?.text = i == 5 ? link.pairing + " · " + link.status : values[i]
        c.detailTextLabel?.textColor = DS.secondary
        c.imageView?.image = UIImage(systemName: icons[i])
        if [2,4,5].contains(i) { c.accessoryType = .disclosureIndicator }
        else { c.selectionStyle = .none }
        return c
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        switch path.row {
        case 2: navigationController?.pushViewController(Self.ids(), animated: true)
        case 4:
            let picker = UIAlertController(title: "外观", message: nil, preferredStyle: .alert)
            for (title, style) in [("跟随系统", UIUserInterfaceStyle.unspecified), ("浅色", .light), ("深色", .dark)] {
                picker.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                    self?.view.window?.overrideUserInterfaceStyle = style
                    UserDefaults.standard.set(style.rawValue, forKey: "appearance")
                })
            }
            picker.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(picker, animated: true)
        case 5: Self.diagnostics(link, from: self)
        default: break
        }
    }
    static func ids() -> UIViewController {
        let vc = UIViewController()
        vc.title = "App IDs"
        vc.view.backgroundColor = DS.paper
        let content = DS.text("注册额度未获取\n\nApp IDs 用于注册应用标识，与设备上的原生应用安装名额分开计算。", 16)
        vc.view.pin(content, inset: 30)
        return vc
    }
    static func diagnostics(_ link: Connection, from host: UIViewController) {
        let panel = UIAlertController(title: "Diagnostics", message: link.pairing + " · " + link.status, preferredStyle: .alert)
        #if ARCA_RP
        if link.pairing == "已有配对记录" {
            panel.message = link.pairing + " · " + link.status + "\n请确认当前代理将此地址回送到本机。"
            panel.addTextField { field in
                field.keyboardType = .decimalPad
                field.text = "10.7.0.1"
            }
            panel.addAction(UIAlertAction(title: "只读验证", style: .default) { [weak panel] _ in
                if let address = panel?.textFields?.first?.text { link.check(address: address) }
            })
        }
        #endif
        panel.addAction(UIAlertAction(title: "关闭", style: .cancel))
        host.present(panel, animated: true)
    }
}
