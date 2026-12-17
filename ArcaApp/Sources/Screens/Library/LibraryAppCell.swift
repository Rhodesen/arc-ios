import UIKit

/// Unified Graphite & Glacier Blue Liquid Glass application card for `资源库`.
/// - All cards share the exact same restrained Graphite Glass material (#20252B) — never per-card color chaos.
/// - iOS 26+: native `UIGlassEffect(.regular)` + `UICornerConfiguration.uniformCorners(radius: .fixed(20))`.
/// - iOS 16–25 / Reduce Transparency: clean Graphite Gray (#20252B) with fine architectural hairline.
/// - Unified Glacier Blue (#8BBCEB) glass Renew button (zero glow, zero chevron arrow).
/// - Card tap does nothing; long-press opens native context menu.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    var cardPreviewView: UIView { glassEffectView }

    private let glassEffectView = UIVisualEffectView(effect: nil)
    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let nameLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let expiryLabel = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
    private let renewButton = GraphiteGlassRenewButton()

    private var onRenewTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        applyGlassSurface()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceTransparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRenewTap = nil
        renewButton.setLoading(false)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyGlassSurface()
        updateIconHairline()
    }

    @objc private func handleReduceTransparencyChanged() {
        applyGlassSurface()
        renewButton.refreshSurface()
    }

    private func setupViews() {
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .clear

        glassEffectView.translatesAutoresizingMaskIntoConstraints = false
        glassEffectView.clipsToBounds = true
        glassEffectView.layer.cornerCurve = .continuous
        contentView.addSubview(glassEffectView)

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.layer.cornerCurve = .continuous
        iconContainer.layer.cornerRadius = ArcaTheme.Radius.icon
        iconContainer.clipsToBounds = true
        updateIconHairline()

        iconView.contentMode = .scaleAspectFit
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

        glassEffectView.contentView.addSubview(iconContainer)
        glassEffectView.contentView.addSubview(textStack)
        glassEffectView.contentView.addSubview(renewButton)

        NSLayoutConstraint.activate([
            glassEffectView.topAnchor.constraint(equalTo: contentView.topAnchor),
            glassEffectView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            glassEffectView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            glassEffectView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            iconContainer.leadingAnchor.constraint(equalTo: glassEffectView.contentView.leadingAnchor, constant: 15),
            iconContainer.centerYAnchor.constraint(equalTo: glassEffectView.contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 48),
            iconContainer.heightAnchor.constraint(equalToConstant: 48),

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 13),
            textStack.topAnchor.constraint(equalTo: glassEffectView.contentView.topAnchor, constant: 15),
            textStack.bottomAnchor.constraint(equalTo: glassEffectView.contentView.bottomAnchor, constant: -15),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: renewButton.leadingAnchor, constant: -12),

            renewButton.trailingAnchor.constraint(equalTo: glassEffectView.contentView.trailingAnchor, constant: -14),
            renewButton.centerYAnchor.constraint(equalTo: glassEffectView.contentView.centerYAnchor),
        ])
    }

    private func updateIconHairline() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconContainer.layer.borderWidth = 1.0 / scale
        iconContainer.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func applyGlassSurface() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = ArcaTheme.nativeGlassTint
            glassEffectView.effect = glass
            glassEffectView.backgroundColor = nil
            glassEffectView.cornerConfiguration = .uniformCorners(radius: .fixed(Double(ArcaTheme.Radius.card)))
            glassEffectView.layer.borderWidth = 0
            return
        }
        #endif

        // Restrained Graphite Gray surface fallback on iOS 16–25 / Reduce Transparency
        glassEffectView.effect = nil
        glassEffectView.backgroundColor = ArcaTheme.surfaceBackground
        glassEffectView.layer.cornerRadius = ArcaTheme.Radius.card
        glassEffectView.layer.borderWidth = 1.0 / scale
        glassEffectView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    // MARK: - Configure

    func configure(with item: InstalledAppItem, canRenew: Bool, onRenew: @escaping () -> Void) {
        self.onRenewTap = onRenew
        nameLabel.text = item.name
        iconView.image = ArcaTheme.resolveAppIcon(item.icon, size: 48)

        let status = item.validityStatus()

        switch item.renewalState {
        case .renewing(_, let stage):
            expiryLabel.text = stage.isEmpty ? "正在续签..." : stage
            expiryLabel.textColor = ArcaTheme.accent
            renewButton.configure(title: "续签", enabled: false, loading: true)

        case .succeeded(let note):
            expiryLabel.text = note
            expiryLabel.textColor = ArcaTheme.successStatus
            renewButton.configure(title: "续签", enabled: canRenew, loading: false)

        case .failed(let reason):
            expiryLabel.text = reason
            expiryLabel.textColor = ArcaTheme.errorStatus
            renewButton.configure(title: "重试", enabled: canRenew, loading: false)

        case .idle, .unavailable:
            switch status {
            case .valid(let days):
                expiryLabel.text = "\(days) 天后到期"
                expiryLabel.textColor = ArcaTheme.secondaryText
            case .expiringSoon(let days):
                expiryLabel.text = "\(days) 天后到期"
                expiryLabel.textColor = ArcaTheme.warningStatus
            case .expired:
                expiryLabel.text = "已过期"
                expiryLabel.textColor = ArcaTheme.errorStatus
            case .unknown:
                expiryLabel.text = "到期时间未知"
                expiryLabel.textColor = ArcaTheme.secondaryText
            }
            renewButton.configure(title: "续签", enabled: canRenew, loading: false)
        }

        accessibilityIdentifier = "arca.library.card.\(item.id)"
        renewButton.accessibilityLabel = "续签 \(item.name)"
        renewButton.accessibilityIdentifier = "arca.library.renew.\(item.id)"
    }
}

// MARK: - Unified Glass Renew Button (Glacier Blue Accent, Graphite Glass Surface)

@MainActor
private final class GraphiteGlassRenewButton: UIButton {

    private let spinner = UIActivityIndicatorView(style: .medium)
    private var labelTitle: String = "续签"
    private var isLoadingState = false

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
        labelTitle = title
        isEnabled = enabled
        setLoading(loading)
        refreshSurface()
    }

    func refreshSurface() {
        spinner.color = ArcaTheme.accent
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            var cfg = UIButton.Configuration.glass()
            cfg.title = isLoadingState ? " " : labelTitle
            cfg.baseForegroundColor = ArcaTheme.accent
            cfg.baseBackgroundColor = ArcaTheme.accentTintFill
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 15, bottom: 6, trailing: 15)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                return out
            }
            configuration = cfg
            return
        }
        #endif

        // Restrained graphite glass pill fallback on iOS 16–25 / Reduce Transparency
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
