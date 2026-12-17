import UIKit

/// Native grouped detail view for an installed application.
@MainActor
final class AppDetailViewController: UITableViewController {

    private let appID: String
    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private var app: InstalledAppItem? {
        environment.store.installedApps.first(where: { $0.id == appID })
    }

    init(appID: String, environment: ArcaEnvironment) {
        self.appID = appID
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
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "MetaCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ActionCell")

        refreshHeader()
        observerID = environment.addObserver { [weak self] in
            self?.refreshHeader()
            self?.tableView.reloadData()
        }
    }

    private func refreshHeader() {
        title = app?.name ?? "应用详情"
        guard let app else {
            tableView.tableHeaderView = nil
            return
        }

        let header = UIView()
        let iconView = UIImageView()
        iconView.layer.cornerCurve = .continuous
        iconView.layer.cornerRadius = 15
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        switch app.icon {
        case .previewSymbol(let name, let tintHex, let backdropHex):
            iconView.image = ArcaTheme.renderPreviewAppIcon(
                symbol: name,
                tint: ArcaTheme.colorFromHex(tintHex),
                backdrop: ArcaTheme.colorFromHex(backdropHex),
                size: 64
            )
        case .systemFallback(let name):
            iconView.image = ArcaTheme.renderPreviewAppIcon(symbol: name, tint: .white, backdrop: ArcaTheme.accent, size: 64)
        }

        let nameLabel = ArcaTheme.label(app.name, style: .title2, weight: .bold)
        let versionLabel = ArcaTheme.label("版本 \(app.version) · \(app.bundleIdentifier)", style: .footnote, color: ArcaTheme.secondaryText)

        let textCol = UIStackView(arrangedSubviews: [nameLabel, versionLabel])
        textCol.axis = .vertical
        textCol.spacing = 4

        let row = UIStackView(arrangedSubviews: [iconView, textCol])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 64),
            iconView.heightAnchor.constraint(equalToConstant: 64),
            row.topAnchor.constraint(equalTo: header.topAnchor, constant: 16),
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -20),
            row.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
        ])

        let targetWidth = max(view.bounds.width, 320)
        let fitted = header.systemLayoutSizeFitting(
            CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        header.frame = CGRect(origin: .zero, size: fitted)
        tableView.tableHeaderView = header
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        app == nil ? 0 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 4 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "签名与有效期" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let app else { return UITableViewCell() }

        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "MetaCell", for: indexPath)
            var cfg = UIListContentConfiguration.valueCell()
            switch indexPath.row {
            case 0:
                cfg.text = "剩余有效期"
                cfg.secondaryText = app.expirySummaryText
                if app.remainingDays <= 0 {
                    cfg.secondaryTextProperties.color = ArcaTheme.errorStatus
                } else if app.isExpiringSoon {
                    cfg.secondaryTextProperties.color = ArcaTheme.warningStatus
                }
            case 1:
                cfg.text = "签名团队"
                cfg.secondaryText = app.teamName
            case 2:
                cfg.text = "Bundle ID"
                cfg.secondaryText = app.bundleIdentifier
            default:
                cfg.text = "续签状态"
                switch app.renewalState {
                case .idle: cfg.secondaryText = "待命"
                case .renewing(_, let stage): cfg.secondaryText = stage
                case .completed(let note): cfg.secondaryText = note
                case .unavailable(let reason): cfg.secondaryText = reason
                }
            }
            cell.contentConfiguration = cfg
            cell.selectionStyle = .none
            return cell
        } else {
            let cell = tableView.dequeueReusableCell(withIdentifier: "ActionCell", for: indexPath)
            var cfg = cell.defaultContentConfiguration()
            let isRenewing: Bool
            if case .renewing = app.renewalState { isRenewing = true } else { isRenewing = false }
            cfg.text = isRenewing ? "正在执行续签..." : "立即续签此应用"
            cfg.image = UIImage(systemName: "arrow.clockwise")
            cfg.textProperties.color = (environment.store.canRenew && !isRenewing) ? ArcaTheme.accent : ArcaTheme.tertiaryText
            cfg.imageProperties.tintColor = (environment.store.canRenew && !isRenewing) ? ArcaTheme.accent : ArcaTheme.tertiaryText
            cell.contentConfiguration = cfg
            cell.selectionStyle = (environment.store.canRenew && !isRenewing) ? .default : .none
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, let app, environment.store.canRenew else { return }
        ArcaTheme.lightImpactHaptic()
        environment.store.renewApp(id: app.id)
    }
}
