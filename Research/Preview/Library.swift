import UIKit

extension UIColor {
    static let paper = UIColor { $0.userInterfaceStyle == .dark ?
        UIColor(white: 0.09, alpha: 1) : UIColor(red: 0.982, green: 0.978, blue: 0.956, alpha: 1) }
    static let leaf = UIColor { $0.userInterfaceStyle == .dark ?
        UIColor(red: 0.52, green: 0.82, blue: 0.66, alpha: 1) :
        UIColor(red: 0.15, green: 0.40, blue: 0.30, alpha: 1) }
}

func label(_ text: String, _ style: UIFont.TextStyle, _ color: UIColor = .label) -> UILabel {
    let l = UILabel()
    l.text = text
    l.textColor = color
    l.numberOfLines = 0
    l.font = .preferredFont(forTextStyle: style)
    l.adjustsFontForContentSizeCategory = true
    return l
}

private func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .horizontal, gap: CGFloat = 10) -> UIStackView {
    let s = UIStackView(arrangedSubviews: views)
    s.axis = axis
    s.spacing = gap
    if axis == .horizontal { s.alignment = .center }
    return s
}

private func button(_ title: String, _ icon: String? = nil, pill: Bool = false,
                    action: @escaping () -> Void) -> UIButton {
    var c = pill ? UIButton.Configuration.tinted() : .plain()
    c.cornerStyle = .capsule
    c.title = title
    c.image = icon.flatMap { UIImage(systemName: $0) }
    c.imagePadding = 5
    c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
        var output = input
        output.font = .preferredFont(forTextStyle: .subheadline)
        return output
    }
    let b = UIButton(configuration: c)
    b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    b.setContentCompressionResistancePriority(.required, for: .horizontal)
    return b
}

private func mount(_ child: UIView, in parent: UIView, x: CGFloat = 0, y: CGFloat = 0) {
    parent.addSubview(child)
    child.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: x),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -x),
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: y),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -y)
    ])
}

final class Library: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let items = [("Tide", "water.waves", UIColor.systemBlue),
                         ("Papertrail", "paperplane.fill", UIColor.systemOrange),
                         ("Grove", "leaf.fill", UIColor.leaf),
                         ("Orbit", "circle.hexagongrid.fill", UIColor.systemIndigo)]
    private let table = UITableView(frame: .zero, style: .plain)
    private let nav = ["Library", "Spaces", "Plugins"]
    private var page = 0
    private var tabs = [UIButton]()
    private var days = [2, 4, 6]
    private lazy var all = button("Refresh all", "arrow.clockwise") { [weak self] in self?.refresh(nil) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .paper
        let account = button("", "person.crop.circle.fill") { [weak self] in
            self?.navigationController?.pushViewController(Device(), animated: true)
        }
        account.setPreferredSymbolConfiguration(.init(pointSize: 30), forImageIn: .normal)
        account.accessibilityLabel = "设备预检"
        let top = stack([label("Arca", .largeTitle), UIView(), label("模拟数据", .caption1, .secondaryLabel), account])
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.showsVerticalScrollIndicator = false
        let icons = ["square.stack.fill", "square.grid.2x2", "puzzlepiece.extension"]
        tabs = nav.indices.map { i in
            let b = button(nav[i], icons[i]) { [weak self] in self?.select(i) }
            b.configuration?.imagePlacement = .top
            b.configuration?.contentInsets = .zero
            return b
        }
        let plus = button("", "plus") { [weak self] in self?.show("导入与创建", "本原型使用模拟数据，不读取私人文件。") }
        plus.accessibilityLabel = "导入与创建"
        plus.configuration = .filled()
        plus.configuration?.image = UIImage(systemName: "plus")
        plus.configuration?.cornerStyle = .capsule
        plus.widthAnchor.constraint(equalToConstant: 50).isActive = true
        plus.heightAnchor.constraint(equalToConstant: 50).isActive = true
        let bar = stack(tabs, gap: 0)
        bar.distribution = .fillEqually
        let body = stack([top, table, stack([bar, plus], gap: 12)], axis: .vertical, gap: 12)
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 18),
            container.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -18),
            container.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            container.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8)
        ])
        mount(body, in: container)
        select(0)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }
    private func select(_ index: Int) {
        page = index
        for (i, tab) in tabs.enumerated() {
            tab.tintColor = i == index ? .leaf : .secondaryLabel
            tab.accessibilityTraits = i == index ? [.selected, .button] : .button
        }
        table.reloadData()
    }

    private func refresh(_ index: Int?) {
        if let index { days[index] = 7 } else { days = days.map { _ in 7 } }
        table.reloadData()
        UISelectionFeedbackGenerator().selectionChanged()
        UIAccessibility.post(notification: .announcement, argument: "模拟续签完成")
    }

    private func show(_ title: String, _ message: String) {
        let detail = UIViewController()
        detail.title = title
        detail.view.backgroundColor = .paper
        mount(label(message, .title3), in: detail.view, x: 26)
        navigationController?.pushViewController(detail, animated: true)
    }

    private var indices: [Int] { page == 0 ? [0,1,2,3] : (page == 1 ? [3] : []) }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { indices.count + 1 }
    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        if path.row == 0 {
            let header = stack([label(nav[page], .title1)], axis: .vertical, gap: 16)
            if page == 0 {
                let stats = stack(["Installed   3 / 3", "App IDs   6 / 10"].map { label($0, .headline, .leaf) })
                stats.distribution = .fillEqually
                stats.backgroundColor = UIColor.leaf.withAlphaComponent(0.085)
                stats.layer.cornerRadius = 18
                stats.isLayoutMarginsRelativeArrangement = true
                stats.directionalLayoutMargins = .init(top: 20, leading: 14, bottom: 20, trailing: 10)
                header.addArrangedSubview(stats)
                header.addArrangedSubview(stack([label("Native apps", .headline), UIView(), all], gap: 0))
            } else if page == 2 {
                header.addArrangedSubview(label("No plugins", .body, .secondaryLabel))
            }
            mount(header, in: cell.contentView, y: 6)
            return cell
        }
        let i = indices[path.row - 1]
        let item = items[i]
        let image = UIImageView(image: UIImage(systemName: item.1))
        image.contentMode = .center
        image.tintColor = .white
        image.layer.cornerRadius = 13
        image.backgroundColor = item.2
        image.widthAnchor.constraint(equalToConstant: 48).isActive = true
        image.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let native = i < days.count
        let status = native ? (days[i] == 7 ? "Refreshed · 7 days" : "\(days[i]) days left") : "Container app"
        let content = stack([label(item.0, .headline), label(status, .subheadline, .secondaryLabel)], axis: .vertical, gap: 4)
        let row = stack([image, content], gap: 12)
        if native {
            let refresh = button("Refresh", pill: true) { [weak self] in self?.refresh(i) }
            refresh.accessibilityIdentifier = "refresh-\(i)"
            row.addArrangedSubview(refresh)
        } else { cell.accessoryType = .disclosureIndicator }
        if !native && page == 0 {
            mount(stack([label("Spaces", .headline), row], axis: .vertical, gap: 18), in: cell.contentView, y: 18)
        } else { mount(row, in: cell.contentView, y: 12) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        guard path.row > 0 else { return }
        let i = indices[path.row - 1]
        show(items[i].0, i < days.count ? "模拟签名剩余 \(days[i]) 天" : "模拟容器应用")
    }
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard path.row > 0 else { return nil }
        let i = indices[path.row - 1]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions = [UIAction(title: "Details") { [weak self] _ in
                self?.show(self?.items[i].0 ?? "", "模拟应用详情")
            }]
            if i < 3 {
                actions.append(UIAction(title: "Refresh") { [weak self] _ in self?.refresh(i) })
            }
            return UIMenu(children: actions)
        }
    }
    #if targetEnvironment(simulator)
    func smoke() -> Bool {
        let path = IndexPath(row: 1, section: 0)
        let cell = tableView(table, cellForRowAt: path)
        func find(_ v: UIView) -> UIButton? {
            if v.accessibilityIdentifier == "refresh-0" { return v as? UIButton }
            for child in v.subviews { if let found = find(child) { return found } }
            return nil
        }
        find(cell)?.sendActions(for: .touchUpInside)
        guard days == [7,4,6], tableView(table, contextMenuConfigurationForRowAt: path, point: .zero) != nil else { return false }
        all.sendActions(for: .touchUpInside)
        guard days == [7,7,7] else { return false }
        tableView(table, didSelectRowAt: path)
        return navigationController?.topViewController?.title == "Tide"
    }
    #endif
}
