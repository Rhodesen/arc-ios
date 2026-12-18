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
            self?.reloadTableSafelyAfterTransition()
        }
    }

    private func refreshHeader() {
        title = app?.name ?? L("App Details")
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
        iconView.contentMode = .scaleAspectFill
        iconView.layer.minificationFilter = .trilinear
        iconView.image = ArcaTheme.resolveAppIcon(app.icon, size: 64)

        let nameLabel = ArcaTheme.label(app.name, style: .title2, weight: .bold)
        let versionLabel = ArcaTheme.label("\(L("Version")) \(app.version) · \(app.bundleIdentifier)", style: .footnote, color: ArcaTheme.secondaryText)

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
        section == 0 ? L("Signing & Validity") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let app else { return UITableViewCell() }

        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "MetaCell", for: indexPath)
            var cfg = UIListContentConfiguration.valueCell()
            switch indexPath.row {
            case 0:
                cfg.text = L("Remaining Validity")
                let status = app.validityStatus()
                cfg.secondaryText = status.detailText
                switch status {
                case .expired:
                    cfg.secondaryTextProperties.color = ArcaTheme.errorStatus
                case .expiringSoon:
                    cfg.secondaryTextProperties.color = ArcaTheme.warningStatus
                case .valid, .unknown:
                    break
                }
            case 1:
                cfg.text = L("Signing Team")
                cfg.secondaryText = app.teamName
            case 2:
                cfg.text = L("Bundle ID")
                cfg.secondaryText = app.bundleIdentifier
            default:
                cfg.text = L("Refresh Status")
                switch app.renewalState {
                case .idle: cfg.secondaryText = L("Ready")
                case .renewing(_, let stage): cfg.secondaryText = stage
                case .succeeded(let note): cfg.secondaryText = note
                case .failed(let reason): cfg.secondaryText = reason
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
            cfg.text = isRenewing ? L("Refreshing…") : L("Refresh This App Now")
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
