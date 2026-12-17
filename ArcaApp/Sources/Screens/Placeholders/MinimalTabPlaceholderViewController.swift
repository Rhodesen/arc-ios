import UIKit

/// Minimal honest placeholder for future product areas (`空间` Spaces & `插件` Plugins).
/// Validates navigation architecture, large title, safe area, and bottom dock interaction
/// without fabricating fake containers, instances, or plugins.
@MainActor
final class MinimalTabPlaceholderViewController: UIViewController, ArcaScrollEdgeProviding {

    private let symbolName: String
    private let headingText: String
    private let detailText: String

    private let scrollView = UIScrollView()

    var primaryScrollView: UIScrollView { scrollView }

    init(title: String, symbol: String, heading: String, detail: String) {
        self.symbolName = symbol
        self.headingText = heading
        self.detailText = detail
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .always
        view.backgroundColor = ArcaTheme.canvasBackground

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)

        let iconWell = UIView()
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        iconWell.backgroundColor = ArcaTheme.subtleFill
        iconWell.layer.cornerRadius = 18
        iconWell.layer.cornerCurve = .continuous

        let iconView = UIImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let cfg = UIImage.SymbolConfiguration(pointSize: 26, weight: .medium)
        iconView.image = UIImage(systemName: symbolName, withConfiguration: cfg)
        iconView.tintColor = ArcaTheme.sageInk
        iconView.contentMode = .scaleAspectFit
        iconWell.addSubview(iconView)

        let headingLabel = ArcaTheme.label(headingText, style: .title3, weight: .semibold, color: ArcaTheme.primaryText)
        headingLabel.textAlignment = .center

        let detailLabel = ArcaTheme.label(detailText, style: .subheadline, color: ArcaTheme.secondaryText)
        detailLabel.textAlignment = .center

        let badgeLabel = ArcaTheme.label("后续阶段开放", style: .caption1, weight: .medium, color: ArcaTheme.tertiaryText)
        badgeLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [iconWell, headingLabel, detailLabel, badgeLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.setCustomSpacing(16, after: iconWell)
        stack.setCustomSpacing(14, after: detailLabel)

        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(container)
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            container.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            container.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            container.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.safeAreaLayoutGuide.heightAnchor),

            iconWell.widthAnchor.constraint(equalToConstant: 56),
            iconWell.heightAnchor.constraint(equalToConstant: 56),
            iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 36),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -36),
            stack.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -24),
        ])
    }
}
