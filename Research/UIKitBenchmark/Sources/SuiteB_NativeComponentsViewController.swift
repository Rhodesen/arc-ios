import UIKit

/// Suite B: Native UIKit Components Benchmark
/// Demonstrates:
/// - UINavigationController + UINavigationBar (large title, UIMenu bar button, iOS 26 hidesSharedBackground)
/// - UISearchController attached via navigationItem.searchController
/// - UICollectionView (Compositional Layout list + UICollectionViewDiffableDataSource + UIListContentConfiguration + UIBackgroundConfiguration + reconfigureItems)
/// - UITableView (UITableViewDiffableDataSource + UIListContentConfiguration + trailing swipe actions)
final class SuiteBNativeComponentsViewController: UIViewController {

    private enum Section: Int, Hashable {
        case primary
    }

    private struct ComponentItem: Sendable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        var pinned: Bool
    }

    private let modeControl = UISegmentedControl(items: ["CollectionView", "TableView"])
    private let searchController = UISearchController(searchResultsController: nil)

    private lazy var collectionView = makeCollectionView()
    private lazy var tableView = makeTableView()

    private var collectionDataSource: UICollectionViewDiffableDataSource<Section, String>!
    private var tableDataSource: UITableViewDiffableDataSource<Section, String>!

    private var allItems: [ComponentItem] = [
        ComponentItem(id: "nav", title: "UINavigationController", subtitle: "Large title + UINavigationBarAppearance default background", symbol: "menubar.rectangle", pinned: true),
        ComponentItem(id: "tab", title: "UITabBarController", subtitle: "Top-level navigation + iOS 26 minimize behavior", symbol: "dock.rectangle", pinned: false),
        ComponentItem(id: "cv", title: "UICollectionView Compositional List", subtitle: "Diffable Data Source + CellRegistration + reconfigureItems", symbol: "square.grid.2x2", pinned: true),
        ComponentItem(id: "tv", title: "UITableView Inset Grouped", subtitle: "UITableViewDiffableDataSource + UIListContentConfiguration", symbol: "list.bullet", pinned: false),
        ComponentItem(id: "btn", title: "UIButton.Configuration", subtitle: "Native state updates + >= 44 pt hit targets", symbol: "capsule.fill", pinned: false),
        ComponentItem(id: "menu", title: "UIMenu & Context Menu", subtitle: "Long-press row actions without three-dot clutter", symbol: "ellipsis.circle", pinned: false),
    ]
    private var itemsByID: [String: ComponentItem] = [:]
    private var filterText = ""
    private var showPinnedOnly = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Components"
        view.backgroundColor = .systemGroupedBackground

        rebuildIndex()
        configureNavigation()
        configureLayout()
        configureCollectionDataSource()
        configureTableDataSource()
        applySnapshots(animatingDifferences: false)
    }

    private func rebuildIndex() {
        itemsByID = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
    }

    private func configureNavigation() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Filter UIKit components"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        let filterMenu = UIMenu(title: "Filter", children: [
            UIAction(title: "All Components", image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in
                self?.showPinnedOnly = false
                self?.applySnapshots(animatingDifferences: true)
            },
            UIAction(title: "Pinned Only", image: UIImage(systemName: "pin")) { [weak self] _ in
                self?.showPinnedOnly = true
                self?.applySnapshots(animatingDifferences: true)
            },
        ])
        let menuItem = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal.decrease.circle"), menu: filterMenu)
        menuItem.accessibilityLabel = "Filter components"
        menuItem.accessibilityIdentifier = "suiteB.filterMenu"

        let badgeButton = UIBarButtonItem(
            primaryAction: UIAction(
                title: "",
                image: UIImage(systemName: "person.crop.circle")
            ) { [weak self] _ in
                self?.presentDetail(title: "Bar Button Item", subtitle: "Independent bar button item with hidesSharedBackground = true on iOS 26+.")
            }
        )
        badgeButton.accessibilityLabel = "Profile test button"
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            badgeButton.hidesSharedBackground = true
        }
        #endif

        navigationItem.rightBarButtonItems = [badgeButton, menuItem]
    }

    private func configureLayout() {
        modeControl.selectedSegmentIndex = 0
        modeControl.accessibilityIdentifier = "suiteB.modeControl"
        modeControl.addAction(UIAction { [weak self] _ in
            self?.updateVisibleList()
        }, for: .valueChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(modeControl)
        view.addSubview(collectionView)
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            modeControl.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),

            collectionView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            tableView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        updateVisibleList()
    }

    private func updateVisibleList() {
        let showCollection = (modeControl.selectedSegmentIndex == 0)
        collectionView.isHidden = !showCollection
        tableView.isHidden = showCollection
    }

    private func makeCollectionView() -> UICollectionView {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.backgroundColor = .systemGroupedBackground
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let id = self.collectionDataSource.itemIdentifier(for: indexPath) else { return nil }
            let pin = UIContextualAction(style: .normal, title: "Pin") { _, _, done in
                self.togglePin(for: id)
                done(true)
            }
            pin.backgroundColor = BenchmarkStyle.accentTint
            return UISwipeActionsConfiguration(actions: [pin])
        }
        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.accessibilityIdentifier = "suiteB.collectionView"
        cv.delegate = self
        return cv
    }

    private func makeTableView() -> UITableView {
        let tv = UITableView(frame: .zero, style: .insetGrouped)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.accessibilityIdentifier = "suiteB.tableView"
        tv.register(UITableViewCell.self, forCellReuseIdentifier: "BenchmarkTableCell")
        tv.delegate = self
        return tv
    }

    private func configureCollectionDataSource() {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, itemID in
            guard let item = self?.itemsByID[itemID] else { return }
            var content = cell.defaultContentConfiguration()
            content.text = item.pinned ? "\(item.title) • Pinned" : item.title
            content.secondaryText = item.subtitle
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: item.symbol)
            content.imageProperties.tintColor = BenchmarkStyle.accentTint
            content.textProperties.adjustsFontForContentSizeCategory = true
            content.secondaryTextProperties.adjustsFontForContentSizeCategory = true
            cell.contentConfiguration = content

            cell.backgroundConfiguration = UIBackgroundConfiguration.listGroupedCell()
            cell.accessories = [.disclosureIndicator()]
            cell.accessibilityIdentifier = "suiteB.cv.cell.\(item.id)"
        }

        collectionDataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) {
            collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: itemID)
        }
    }

    private func configureTableDataSource() {
        tableDataSource = UITableViewDiffableDataSource<Section, String>(tableView: tableView) { [weak self] tableView, indexPath, itemID in
            let cell = tableView.dequeueReusableCell(withIdentifier: "BenchmarkTableCell", for: indexPath)
            guard let item = self?.itemsByID[itemID] else { return cell }
            var content = cell.defaultContentConfiguration()
            content.text = item.pinned ? "\(item.title) • Pinned" : item.title
            content.secondaryText = item.subtitle
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: item.symbol)
            content.imageProperties.tintColor = BenchmarkStyle.accentTint
            content.textProperties.adjustsFontForContentSizeCategory = true
            content.secondaryTextProperties.adjustsFontForContentSizeCategory = true
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "suiteB.tv.cell.\(item.id)"
            return cell
        }
        tableDataSource.defaultRowAnimation = .fade
    }

    private func filteredIDs() -> [String] {
        allItems.filter { item in
            if showPinnedOnly && !item.pinned { return false }
            if filterText.isEmpty { return true }
            return item.title.localizedCaseInsensitiveContains(filterText)
                || item.subtitle.localizedCaseInsensitiveContains(filterText)
        }.map(\.id)
    }

    private func applySnapshots(animatingDifferences: Bool, reconfigureIDs: [String] = []) {
        let ids = filteredIDs()
        let animate = animatingDifferences && !UIAccessibility.isReduceMotionEnabled

        var cvSnap = NSDiffableDataSourceSnapshot<Section, String>()
        cvSnap.appendSections([.primary])
        cvSnap.appendItems(ids, toSection: .primary)
        let validReconfig = reconfigureIDs.filter { ids.contains($0) }
        if !validReconfig.isEmpty {
            cvSnap.reconfigureItems(validReconfig)
        }
        collectionDataSource.apply(cvSnap, animatingDifferences: animate)

        var tvSnap = NSDiffableDataSourceSnapshot<Section, String>()
        tvSnap.appendSections([.primary])
        tvSnap.appendItems(ids, toSection: .primary)
        if !validReconfig.isEmpty {
            tvSnap.reconfigureItems(validReconfig)
        }
        tableDataSource.apply(tvSnap, animatingDifferences: animate)
    }

    private func togglePin(for id: String) {
        guard let index = allItems.firstIndex(where: { $0.id == id }) else { return }
        allItems[index].pinned.toggle()
        rebuildIndex()
        applySnapshots(animatingDifferences: true, reconfigureIDs: [id])
    }

    private func presentDetail(title: String, subtitle: String) {
        let vc = ComponentDetailViewController(itemTitle: title, itemSubtitle: subtitle)
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

extension SuiteBNativeComponentsViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        filterText = searchController.searchBar.text ?? ""
        applySnapshots(animatingDifferences: true)
    }
}

extension SuiteBNativeComponentsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: !UIAccessibility.isReduceMotionEnabled)
        guard let id = collectionDataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else { return }
        presentDetail(title: item.title, subtitle: item.subtitle)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let id = collectionDataSource.itemIdentifier(for: indexPath),
              let item = itemsByID[id] else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            let pin = UIAction(title: item.pinned ? "Unpin" : "Pin", image: UIImage(systemName: "pin")) { _ in
                self?.togglePin(for: id)
            }
            return UIMenu(children: [pin])
        })
    }
}

extension SuiteBNativeComponentsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: !UIAccessibility.isReduceMotionEnabled)
        guard let id = tableDataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else { return }
        presentDetail(title: item.title, subtitle: item.subtitle)
    }
}

private final class ComponentDetailViewController: UIViewController {
    private let itemTitle: String
    private let itemSubtitle: String

    init(itemTitle: String, itemSubtitle: String) {
        self.itemTitle = itemTitle
        self.itemSubtitle = itemSubtitle
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = itemTitle
        view.backgroundColor = .systemGroupedBackground

        let card = BenchmarkStyle.makeContentCard()
        let label = BenchmarkStyle.makeLabel(text: itemSubtitle, style: .body)
        label.accessibilityIdentifier = "suiteB.detailSubtitle"
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),

            label.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
    }
}
