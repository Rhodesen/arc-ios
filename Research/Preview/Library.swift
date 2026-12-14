import UIKit

struct AppItem {
    let name: String
    let icon: UIImage
    let remaining: String
    let fraction: Float
}
struct ContainerItem {
    let name: String
    let icon: UIImage
    let instances: Int
}

final class Library: UIViewController {
    var apps: [AppItem] = []
    var containers: [ContainerItem] = []
    var quota: String?
    var refresh: ((Int?) -> Void)?
    let link = Connection()
    private let scroll = UIScrollView()
    private let body = DS.column([], 0)
    private let status = DS.action("", size: 14, tint: DS.secondary, block: nil)
    private let dot = UIView()
    private var tabs: [UIButton] = []
    private(set) var buttons: [UIButton] = []
    private(set) var rows: [UIControl] = []
    private var page = 0
    private let avatar = DS.action("", icon: "person.fill", size: 17, block: nil)
    private let ids = DS.action("App IDs  未获取", icon: "chevron.right", size: 13, tint: DS.secondary, block: nil)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.paper
        let brand = DS.text("Arca", 34, .semibold)
        avatar.isEnabled = true
        avatar.square(44)
        DS.surface(avatar, DS.wash, 22)
        avatar.accessibilityLabel = "Account"
        avatar.addAction(UIAction { [weak self] _ in self?.openAccount() }, for: .touchUpInside)
        let header = DS.row([brand, UIView(), avatar])
        let (dock, controls) = DS.dock { [weak self] i in
            guard let self, self.page != i else { return }
            DS.change(self.body) { self.select(i) }
        }
        tabs = controls
        for v in [header, scroll, dock] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        scroll.addSubview(body)
        body.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        let safe = view.safeAreaLayoutGuide
        let width = dock.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -40)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: DS.margin),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -DS.margin),
            header.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 5),
            scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -14),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * DS.margin),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: DS.margin),
            body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -DS.margin),
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            dock.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            dock.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            width, dock.widthAnchor.constraint(lessThanOrEqualToConstant: 420)
        ])
        status.isEnabled = true
        status.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Account.diagnostics(self.link, from: self)
        }, for: .touchUpInside)
        dot.square(8)
        dot.layer.cornerRadius = 4
        ids.configuration?.imagePlacement = .trailing
        ids.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 10, weight: .semibold)
        ids.isEnabled = true
        ids.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(Account.ids(), animated: true)
        }, for: .touchUpInside)
        link.update = { [weak self] in self?.displayConnection() }
        displayConnection()
        select(0)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        navigationController?.setNeedsStatusBarAppearanceUpdate()
    }

    private func displayConnection() {
        status.configuration?.title = link.status
        status.accessibilityValue = link.pairing
        dot.backgroundColor = link.verified ? DS.sage : DS.secondary.withAlphaComponent(0.55)
        if let account = (presentedViewController as? UINavigationController)?.viewControllers.first as? Account {
            account.tableView.reloadData()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }
    private func openAccount() {
        let nav = UINavigationController(rootViewController: Account(link))
        nav.sheetPresentationController?.prefersGrabberVisible = true
        present(nav, animated: true)
    }
    private func add(_ v: UIView, after: CGFloat = 0) {
        body.addArrangedSubview(v)
        body.setCustomSpacing(after, after: v)
    }

    private func select(_ index: Int) {
        page = index
        for (i, tab) in tabs.enumerated() {
            tab.configuration?.baseForegroundColor = i == index ? DS.forest : DS.secondary
            tab.backgroundColor = i == index ? DS.wash : .clear
            tab.accessibilityTraits = i == index ? [.button, .selected] : .button
        }
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        rows.removeAll()
        scroll.contentOffset = .zero
        if index == 2 {
            add(DS.text("Plugins", 23, .semibold), after: 20)
            add(unavailable("puzzlepiece.extension", "插件管理暂未开放"))
            return
        }
        if index == 0 {
            add(DS.row([dot, status, UIView(), ids], 7), after: 12)
            let line = UIView()
            line.backgroundColor = DS.rule
            line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
            add(line, after: 21)
            #if REVIEW_FIXTURES && targetEnvironment(simulator)
            if !apps.isEmpty { add(DS.text("DEBUG PREVIEW   ·   仅布局样例", 12, .semibold, DS.forest), after: 6) }
            #endif
            let count = DS.row([DS.text(quota ?? "额度未知", 12, .medium, DS.secondary)], 0)
            count.pad(4, 8)
            DS.surface(count, DS.quiet, 10)
            let all = DS.action("Refresh all", icon: "arrow.clockwise", size: 13,
                                block: refresh.map { run in { run(nil) } })
            all.isEnabled = refresh != nil && !apps.isEmpty
            all.accessibilityIdentifier = "all"
            add(DS.row([DS.text("Installed", 22, .semibold), count, UIView(), all], 8), after: 10)
            if apps.isEmpty {
                add(empty(), after: 32)
            } else {
                let list = DS.column([], 0)
                for (i, item) in apps.enumerated() { list.addArrangedSubview(appRow(i, item)) }
                DS.surface(list)
                add(list, after: 30)
            }
        }
        add(DS.text(index == 0 ? "Containers" : "Spaces", 22, .semibold), after: 16)
        if containers.isEmpty {
            add(unavailable("square.on.square", "容器功能暂未开放"))
        } else {
            for i in stride(from: 0, to: containers.count, by: 2) {
                let grid = DS.row([tile(containers[i]), i + 1 < containers.count ? tile(containers[i+1]) : UIView()])
                grid.alignment = .fill
                grid.distribution = .fillEqually
                add(grid, after: 12)
            }
        }
    }

    private func empty() -> UIView {
        let art = UIView()
        art.square(84)
        for (i, angle) in [-0.24, 0.16, 0].enumerated() {
            let plane = UIView(frame: CGRect(x: CGFloat([7, 25, 16][i]), y: CGFloat([11, 14, 21][i]), width: 52, height: 52))
            DS.surface(plane, [DS.wash, DS.sage.withAlphaComponent(0.46), DS.card][i], 15)
            plane.transform = CGAffineTransform(rotationAngle: CGFloat(angle))
            art.addSubview(plane)
            if i == 2 {
                plane.layer.shadowOpacity = 0.09
                plane.layer.shadowRadius = 5
                plane.layer.shadowOffset = CGSize(width: 0, height: 2)
                plane.pin(DS.symbol("square.grid.2x2", 22, tint: DS.sage))
            }
        }
        let account = DS.action("Apple Account", icon: "chevron.right", size: 14) { [weak self] in self?.openAccount() }
        account.configuration?.imagePlacement = .trailing
        account.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 10, weight: .semibold)
        let group = DS.column([art, DS.text("尚未获取应用", 17, .semibold),
                               DS.text("Apple Account 未登录", 14, .regular, DS.secondary), account], 7)
        group.alignment = .center
        group.pad(20, 12)
        DS.surface(group)
        return group
    }
    private func unavailable(_ icon: String, _ message: String) -> UIView {
        let mark = DS.symbol(icon, 19, tint: DS.secondary)
        mark.square(42)
        DS.surface(mark, DS.quiet, 13)
        let row = DS.row([mark, DS.text(message, 15, .regular, DS.secondary)])
        DS.surface(row, DS.card, 19)
        row.pad(17, 16)
        return row
    }
    private func tile(_ item: ContainerItem) -> UIView {
        let icon = UIImageView(image: item.icon)
        icon.square(38)
        let v = DS.column([icon, DS.text(item.name, 16, .semibold), DS.text("\(item.instances) 个实例", 13, .regular, DS.secondary)], 6)
        v.alignment = .leading
        v.pad(16, 16)
        DS.surface(v)
        return v
    }
    private func appRow(_ i: Int, _ item: AppItem) -> UIView {
        let control = UIControl()
        control.tag = i
        control.isAccessibilityElement = true
        control.accessibilityLabel = item.name + " " + item.remaining
        control.accessibilityTraits = .button
        control.addAction(UIAction { [weak self] _ in self?.detail(i) }, for: .touchUpInside)
        control.addInteraction(UIContextMenuInteraction(delegate: self))
        let mark = UIImageView(image: item.icon)
        mark.square(46)
        let progress = UIProgressView(progressViewStyle: .bar)
        progress.progressTintColor = DS.sage
        progress.trackTintColor = DS.quiet
        progress.progress = item.fraction
        let info = DS.column([DS.text(item.name, 16, .semibold), DS.text(item.remaining, 13, .regular, DS.secondary), progress], 4)
        let content = DS.row([mark, info])
        content.isUserInteractionEnabled = false
        control.pin(content)
        let refreshButton = DS.action("Refresh", size: 13, block: refresh.map { run in { run(i) } })
        refreshButton.widthAnchor.constraint(equalToConstant: 84).isActive = true
        refreshButton.accessibilityLabel = "Refresh " + item.name
        let capsule = UIView()
        capsule.isUserInteractionEnabled = false
        DS.surface(capsule, DS.wash, 15)
        let buttonArea = UIView()
        buttonArea.pin(capsule)
        buttonArea.pin(refreshButton)
        capsule.transform = CGAffineTransform(scaleX: 1, y: 0.72)
        let v = DS.row([control, buttonArea], 18)
        v.pad(15, 16)
        rows.append(control)
        buttons.append(refreshButton)
        return v
    }
    private func detail(_ i: Int) {
        let vc = UIViewController()
        vc.title = apps[i].name
        vc.view.backgroundColor = DS.paper
        vc.view.pin(DS.text(apps[i].remaining, 18), inset: 24)
        navigationController?.pushViewController(vc, animated: true)
    }
}

extension Library: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let i = interaction.view?.tag, apps.indices.contains(i) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let details = UIAction(title: "Details", image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.detail(i) }
            let renew = UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise"),
                                 attributes: self?.refresh == nil ? .disabled : []) { [weak self] _ in self?.refresh?(i) }
            return UIMenu(children: [details, renew])
        }
    }
}
