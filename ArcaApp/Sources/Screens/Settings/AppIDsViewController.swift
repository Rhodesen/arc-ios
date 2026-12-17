import UIKit

/// App IDs quota & registered identifiers management screen (P05 integration seam).
@MainActor
final class AppIDsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let observerID {
            let env = environment
            Task { @MainActor in
                env.removeObserver(observerID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "App IDs"
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppIDRow")

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 2 }
        let records = environment.store.appIDQuota.records
        return max(records.count, 1)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "配额概览" : "已注册标识符"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if environment.store.mode == .debugPreview {
            return "当前列表为独立界面预览数据。接入 P05 开发者资源模块后，将展示 Apple 开发者账户中的真实 App IDs 与过期时间。"
        }
        return "接入 P04 账户认证与 P05 签名资源查询后，将从 Apple 开发者门户读取真实 App IDs，不会虚构配额。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AppIDRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        cell.accessoryType = .none
        cell.accessoryView = nil

        let quota = environment.store.appIDQuota
        if indexPath.section == 0 {
            var cfg = UIListContentConfiguration.valueCell()
            if indexPath.row == 0 {
                cfg.text = "当前使用量"
                if let used = quota.used, let limit = quota.limit {
                    cfg.secondaryText = "\(used) / \(limit)"
                } else {
                    cfg.secondaryText = "未获取"
                }
            } else {
                cfg.text = "数据来源"
                cfg.secondaryText = environment.store.mode == .debugPreview ? "界面预览数据" : "待连接 P05 资源服务"
            }
            cell.contentConfiguration = cfg
            return cell
        }

        if quota.records.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            cfg.text = "暂无已获取的 App ID 记录"
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        let record = quota.records[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = record.name
        cfg.secondaryText = record.identifier
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)

        if let days = record.remainingDays() {
            let badge = ArcaTheme.label(
                days <= 0 ? "EXPIRED" : "\(days) 天",
                style: .footnote,
                weight: .medium,
                color: days <= 0 ? ArcaTheme.errorStatus : (days <= 2 ? ArcaTheme.warningStatus : ArcaTheme.secondaryText),
                lines: 1
            )
            badge.sizeToFit()
            cell.accessoryView = badge
        } else {
            cell.accessoryView = nil
        }

        cell.contentConfiguration = cfg
        return cell
    }
}
