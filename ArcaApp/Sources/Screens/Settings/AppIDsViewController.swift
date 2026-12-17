import UIKit

/// App IDs quota & registered identifiers management screen (P05 Read-Only Portal Query).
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
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppIDRow")

        if environment.realEngine != nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = ArcaTheme.accent
            refresh.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
            refreshControl = refresh

            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"),
                style: .plain,
                target: self,
                action: #selector(refreshTriggered)
            )
            navigationItem.rightBarButtonItem?.tintColor = ArcaTheme.accent
        }

        observerID = environment.addObserver { [weak self] in
            self?.syncRefreshState()
            self?.tableView.reloadData()
        }

        // On-demand readonly fetch when signed in and not yet loaded
        if let engine = environment.realEngine,
           environment.store.account.isSignedIn,
           environment.store.appIDQuota.used == nil,
           !engine.isRefreshingResources {
            engine.refreshDeveloperResources()
        }
    }

    @objc private func refreshTriggered() {
        ArcaTheme.lightImpactHaptic()
        environment.realEngine?.refreshDeveloperResources()
    }

    private func syncRefreshState() {
        guard let engine = environment.realEngine else { return }
        if !engine.isRefreshingResources {
            refreshControl?.endRefreshing()
        }
        navigationItem.rightBarButtonItem?.isEnabled = !engine.isRefreshingResources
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
        if let err = environment.realEngine?.lastResourceError {
            return "最近一次只读查询失败：\(err)"
        }
        if environment.realEngine != nil {
            return "列表来自 Apple 开发者门户实时只读查询（下拉或点击右上角刷新）。不会擅自创建或删除 App ID。"
        }
        if environment.store.mode == .debugPreview {
            return "当前列表为独立界面预览数据。"
        }
        return "尚未连接 P05 开发者资源服务。"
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
                } else if let used = quota.used {
                    cfg.secondaryText = "活跃 \(used) 个（未返回固定上限）"
                } else if environment.realEngine?.isRefreshingResources == true {
                    cfg.secondaryText = "查询中…"
                } else {
                    cfg.secondaryText = "未获取"
                }
            } else {
                cfg.text = "数据来源"
                if environment.realEngine != nil {
                    cfg.secondaryText = environment.store.account.isSignedIn ? "Apple 开发者门户（只读）" : "需先登录 Apple 账户"
                } else {
                    cfg.secondaryText = environment.store.mode == .debugPreview ? "界面预览数据" : "待连接 P05 资源服务"
                }
            }
            cell.contentConfiguration = cfg
            return cell
        }

        if quota.records.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            if environment.realEngine?.isRefreshingResources == true {
                cfg.text = "正在向 Apple 开发者门户查询 App IDs…"
            } else if environment.realEngine != nil && !environment.store.account.isSignedIn {
                cfg.text = "请先登录 Apple 账户后再查询 App IDs"
            } else {
                cfg.text = "暂无已获取的 App ID 记录"
            }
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
