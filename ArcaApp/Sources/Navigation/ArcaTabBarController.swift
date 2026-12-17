import UIKit

@MainActor
struct ArcaTabDestination {
    let id: String
    let title: String
    let symbol: String
    let selectedSymbol: String
    let navigationController: UINavigationController
}

/// Pure native UITabBarController hosting Arca's 3 equal-width tabs (`资料库`, `空间`, `插件`).
/// Delegates all Liquid Glass rendering, selection capsule, layout, contrast, safe areas,
/// and transitions strictly to UIKit's native UITabBar.
@MainActor
final class ArcaTabBarController: UITabBarController {

    private let destinations: [ArcaTabDestination]

    init(destinations: [ArcaTabDestination]) {
        self.destinations = destinations
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground
        tabBar.tintColor = ArcaTheme.accent

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Keep the native Liquid Glass tab bar full-size while scrolling for now.
            tabBarMinimizeBehavior = .never
        }
        #endif

        viewControllers = destinations.enumerated().map { index, dest in
            let item = UITabBarItem(
                title: dest.title,
                image: UIImage(systemName: dest.symbol),
                selectedImage: UIImage(systemName: dest.selectedSymbol)
            )
            item.tag = index
            item.accessibilityIdentifier = "arca.tab.\(dest.id)"
            dest.navigationController.tabBarItem = item
            return dest.navigationController
        }
    }
}
