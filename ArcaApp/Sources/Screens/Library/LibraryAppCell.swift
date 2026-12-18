import UIKit

/// Unified Graphite & Glacier Blue application card for `资源库` (120Hz ProMotion optimized).
/// - Per Apple HIG Liquid Glass rules: Liquid Glass lives on floating navigation/control layers
///   (tab bar, nav bar, status capsule), while scrolling content cards use a crisp opaque Graphite
///   surface (#20252B) with fine architectural hairline to eliminate per-frame refraction jank.
/// - Unified Glacier Blue (#8BBCEB) pill Renew button (memoized config, zero nested glass overhead).
/// - Card tap does nothing; long-press opens native context menu.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    var cardPreviewView: UIView { cardSurfaceView }

    private let cardSurfaceView = UIView()
    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let nameLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let expiryLabel = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
    private let renewButton = GraphiteGlassRenewButton()

    private var onRenewTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        applyCardSurface()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRenewTap = nil
        renewButton.setLoading(false)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyCardSurface()
        updateIconHairline()
    }

    private func setupViews() {
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .clear

        cardSurfaceView.translatesAutoresizingMaskIntoConstraints = false
        cardSurfaceView.clipsToBounds = true
        cardSurfaceView.layer.cornerCurve = .continuous
        cardSurfaceView.layer.cornerRadius = ArcaTheme.Radius.card
        contentView.addSubview(cardSurfaceView)

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.layer.cornerCurve = .continuous
        iconContainer.layer.cornerRadius = ArcaTheme.Radius.icon
        iconContainer.clipsToBounds = true
        updateIconHairline()

        iconView.contentMode = .scaleAspectFill
        iconView.layer.minificationFilter = .trilinear
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, expiryLabel])
        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        renewButton.translatesAutoresizingMaskIntoConstraints = false
        renewButton.setContentHuggingPriority(.required, for: .horizontal)
        renewButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        renewButton.addAction(UIAction { [weak self] _ in
            ArcaTheme.mediumImpactHaptic()
            self?.onRenewTap?()
        }, for: .touchUpInside)

        cardSurfaceView.addSubview(iconContainer)
        cardSurfaceView.addSubview(textStack)
        cardSurfaceView.addSubview(renewButton)

        NSLayoutConstraint.activate([
            cardSurfaceView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardSurfaceView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardSurfaceView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardSurfaceView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            iconContainer.leadingAnchor.constraint(equalTo: cardSurfaceView.leadingAnchor, constant: 15),
            iconContainer.centerYAnchor.constraint(equalTo: cardSurfaceView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 48),
            iconContainer.heightAnchor.constraint(equalToConstant: 48),

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 13),
            textStack.topAnchor.constraint(equalTo: cardSurfaceView.topAnchor, constant: 15),
            textStack.bottomAnchor.constraint(equalTo: cardSurfaceView.bottomAnchor, constant: -15),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: renewButton.leadingAnchor, constant: -12),

            renewButton.trailingAnchor.constraint(equalTo: cardSurfaceView.trailingAnchor, constant: -14),
            renewButton.centerYAnchor.constraint(equalTo: cardSurfaceView.centerYAnchor),
        ])
    }

    private func updateIconHairline() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconContainer.layer.borderWidth = 1.0 / scale
        iconContainer.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func applyCardSurface() {
        let scale = max(traitCollection.displayScale, 2.0)
        cardSurfaceView.backgroundColor = ArcaTheme.surfaceBackground
        cardSurfaceView.layer.borderWidth = 1.0 / scale
        cardSurfaceView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    // MARK: - Configure

    func configure(with item: InstalledAppItem, canRenew: Bool, onRenew: @escaping () -> Void) {
        self.onRenewTap = onRenew
        nameLabel.text = item.name
        iconView.image = ArcaTheme.resolveAppIcon(item.icon, size: 48)

        let status = item.validityStatus()

        switch item.renewalState {
        case .renewing(_, let stage):
            expiryLabel.text = stage.isEmpty ? L("Refreshing…") : stage
            expiryLabel.textColor = ArcaTheme.accent
            renewButton.configure(title: L("Refresh"), enabled: false, loading: true)

        case .succeeded(let note):
            expiryLabel.text = note
            expiryLabel.textColor = ArcaTheme.successStatus
            renewButton.configure(title: L("Refresh"), enabled: canRenew, loading: false)

        case .failed(let reason):
            expiryLabel.text = reason
            expiryLabel.textColor = ArcaTheme.errorStatus
            renewButton.configure(title: L("Retry"), enabled: canRenew, loading: false)

        case .idle, .unavailable:
            switch status {
            case .valid(let days):
                expiryLabel.text = L("Expires in %lld days", days)
                expiryLabel.textColor = ArcaTheme.secondaryText
            case .expiringSoon(let days):
                expiryLabel.text = L("Expires in %lld days", days)
                expiryLabel.textColor = ArcaTheme.warningStatus
            case .expired:
                expiryLabel.text = L("Expired")
                expiryLabel.textColor = ArcaTheme.errorStatus
            case .unknown:
                expiryLabel.text = L("Expiry unknown")
                expiryLabel.textColor = ArcaTheme.secondaryText
            }
            renewButton.configure(title: L("Refresh"), enabled: canRenew, loading: false)
        }

        accessibilityIdentifier = "arca.library.card.\(item.id)"
        renewButton.accessibilityLabel = L("Refresh %@", item.name)
        renewButton.accessibilityIdentifier = "arca.library.renew.\(item.id)"
    }
}

// MARK: - Unified Glass Renew Button (Glacier Blue Accent, Graphite Glass Surface)

@MainActor
private final class GraphiteGlassRenewButton: UIButton {

    private let spinner = UIActivityIndicatorView(style: .medium)
    private var labelTitle: String = L("Refresh")
    private var isLoadingState = false
    private var lastAppliedKey: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        spinner.hidesWhenStopped = true
        spinner.color = ArcaTheme.accent
        spinner.isUserInteractionEnabled = false
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 68),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        lastAppliedKey = ""
        refreshSurface()
    }

    func setLoading(_ loading: Bool) {
        isLoadingState = loading
        if loading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    func configure(title: String, enabled: Bool, loading: Bool) {
        let key = "\(title)|\(enabled)|\(loading)"
        guard key != lastAppliedKey else { return }
        lastAppliedKey = key
        labelTitle = title
        isEnabled = enabled
        setLoading(loading)
        refreshSurface()
    }

    func refreshSurface() {
        spinner.color = ArcaTheme.accent
        let scale = max(traitCollection.displayScale, 2.0)

        var cfg = UIButton.Configuration.filled()
        cfg.title = isLoadingState ? " " : labelTitle
        cfg.baseForegroundColor = ArcaTheme.accent
        cfg.baseBackgroundColor = ArcaTheme.accentTintFill
        cfg.cornerStyle = .capsule
        cfg.background.strokeColor = ArcaTheme.hairlineBorder
        cfg.background.strokeWidth = 1.0 / scale
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 15, bottom: 6, trailing: 15)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            return out
        }
        configuration = cfg
    }
}
