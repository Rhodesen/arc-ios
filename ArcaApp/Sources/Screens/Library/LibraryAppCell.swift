import UIKit

/// Independent Dark Liquid Glass application card for the Arca Resource Library (`资源库`).
/// - Standalone floating glass surface (22pt continuous radius) with optical top-lit specular rim.
/// - Left: Original aspect-preserved app icon (50×50, 12pt continuous radius).
/// - Middle: App name + clear expiry status (subtle lavender / orange expiring / red expired / unknown).
/// - Right: Refined Purple (or warm amber/red when urgent) Liquid Glass "续签" button — zero chevron arrow.
/// - Card tap is strictly inert; long-press opens native context menu via `LibraryViewController`.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    var cardPreviewView: UIView { glassEffectView }

    private let shadowContainer = UIView()
    private let glassEffectView = UIVisualEffectView(effect: nil)
    private let tintVeilView = UIView()
    private let specularRimView = GlassSpecularRimView(cornerRadius: ArcaTheme.Radius.card)

    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let nameLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let expiryLabel = ArcaTheme.label(style: .subheadline, weight: .medium, color: ArcaTheme.expiryNormalText, lines: 1)

    private let renewButton = LiquidGlassRenewButton()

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

    override func layoutSubviews() {
        super.layoutSubviews()
        shadowContainer.layer.shadowPath = UIBezierPath(
            roundedRect: shadowContainer.bounds,
            cornerRadius: ArcaTheme.Radius.card
        ).cgPath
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

        shadowContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowContainer.backgroundColor = .clear
        shadowContainer.layer.shadowColor = UIColor.black.cgColor
        shadowContainer.layer.shadowOffset = CGSize(width: 0, height: 8)
        shadowContainer.layer.shadowRadius = 18
        contentView.addSubview(shadowContainer)

        glassEffectView.translatesAutoresizingMaskIntoConstraints = false
        glassEffectView.clipsToBounds = true
        glassEffectView.layer.cornerCurve = .continuous
        shadowContainer.addSubview(glassEffectView)

        tintVeilView.translatesAutoresizingMaskIntoConstraints = false
        tintVeilView.isUserInteractionEnabled = false
        glassEffectView.contentView.addSubview(tintVeilView)

        specularRimView.translatesAutoresizingMaskIntoConstraints = false
        specularRimView.isUserInteractionEnabled = false
        glassEffectView.contentView.addSubview(specularRimView)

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
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false

        // Single UIAction attached once at setup (zero duplicate actions on reuse)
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
            shadowContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            shadowContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            shadowContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            shadowContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            glassEffectView.topAnchor.constraint(equalTo: shadowContainer.topAnchor),
            glassEffectView.leadingAnchor.constraint(equalTo: shadowContainer.leadingAnchor),
            glassEffectView.trailingAnchor.constraint(equalTo: shadowContainer.trailingAnchor),
            glassEffectView.bottomAnchor.constraint(equalTo: shadowContainer.bottomAnchor),

            tintVeilView.topAnchor.constraint(equalTo: glassEffectView.contentView.topAnchor),
            tintVeilView.leadingAnchor.constraint(equalTo: glassEffectView.contentView.leadingAnchor),
            tintVeilView.trailingAnchor.constraint(equalTo: glassEffectView.contentView.trailingAnchor),
            tintVeilView.bottomAnchor.constraint(equalTo: glassEffectView.contentView.bottomAnchor),

            specularRimView.topAnchor.constraint(equalTo: glassEffectView.contentView.topAnchor),
            specularRimView.leadingAnchor.constraint(equalTo: glassEffectView.contentView.leadingAnchor),
            specularRimView.trailingAnchor.constraint(equalTo: glassEffectView.contentView.trailingAnchor),
            specularRimView.bottomAnchor.constraint(equalTo: glassEffectView.contentView.bottomAnchor),

            iconContainer.leadingAnchor.constraint(equalTo: glassEffectView.contentView.leadingAnchor, constant: 15),
            iconContainer.centerYAnchor.constraint(equalTo: glassEffectView.contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 50),
            iconContainer.heightAnchor.constraint(equalToConstant: 50),

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 14),
            textStack.topAnchor.constraint(equalTo: glassEffectView.contentView.topAnchor, constant: 17),
            textStack.bottomAnchor.constraint(equalTo: glassEffectView.contentView.bottomAnchor, constant: -17),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: renewButton.leadingAnchor, constant: -12),

            renewButton.trailingAnchor.constraint(equalTo: glassEffectView.contentView.trailingAnchor, constant: -15),
            renewButton.centerYAnchor.constraint(equalTo: glassEffectView.contentView.centerYAnchor),
        ])
    }

    private func updateIconHairline() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconContainer.layer.borderWidth = 1.0 / scale
        iconContainer.layer.borderColor = UIColor.white.withAlphaComponent(
            traitCollection.userInterfaceStyle == .dark ? 0.12 : 0.25
        ).cgColor
    }

    private func applyGlassSurface() {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        shadowContainer.layer.shadowOpacity = isDark ? 0.42 : 0.08

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = ArcaTheme.nativeGlassCardTint
            glassEffectView.effect = glass
            glassEffectView.backgroundColor = nil
            glassEffectView.cornerConfiguration = .uniformCorners(radius: .fixed(Double(ArcaTheme.Radius.card)))
            tintVeilView.backgroundColor = .clear
            specularRimView.isHidden = false
            return
        }
        #endif

        glassEffectView.layer.cornerRadius = ArcaTheme.Radius.card
        if !reduceTransparency {
            glassEffectView.effect = UIBlurEffect(style: isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
            glassEffectView.backgroundColor = nil
            tintVeilView.backgroundColor = ArcaTheme.glassCardTint
            specularRimView.isHidden = false
        } else {
            glassEffectView.effect = nil
            glassEffectView.backgroundColor = ArcaTheme.surfaceBackground
            tintVeilView.backgroundColor = .clear
            specularRimView.isHidden = false
        }
    }

    // MARK: - Configure

    func configure(with item: InstalledAppItem, canRenew: Bool, onRenew: @escaping () -> Void) {
        self.onRenewTap = onRenew
        nameLabel.text = item.name
        iconView.image = ArcaTheme.resolveAppIcon(item.icon, size: 50)

        let status = item.validityStatus()

        switch item.renewalState {
        case .renewing(_, let stage):
            expiryLabel.text = stage.isEmpty ? "正在续签..." : stage
            expiryLabel.textColor = ArcaTheme.accentHighlight
            renewButton.configure(title: "续签", tone: .purple, enabled: false, loading: true)

        case .succeeded(let note):
            expiryLabel.text = note
            expiryLabel.textColor = ArcaTheme.successStatus
            renewButton.configure(title: "续签", tone: .purple, enabled: canRenew, loading: false)

        case .failed(let reason):
            expiryLabel.text = reason
            expiryLabel.textColor = ArcaTheme.errorStatus
            renewButton.configure(title: "重试", tone: .red, enabled: canRenew, loading: false)

        case .idle, .unavailable:
            switch status {
            case .valid(let days):
                expiryLabel.text = "\(days) 天后到期"
                expiryLabel.textColor = ArcaTheme.expiryNormalText
                renewButton.configure(title: "续签", tone: .purple, enabled: canRenew, loading: false)

            case .expiringSoon(let days):
                expiryLabel.text = "\(days) 天后到期"
                expiryLabel.textColor = ArcaTheme.warningStatus
                renewButton.configure(title: "续签", tone: .orange, enabled: canRenew, loading: false)

            case .expired:
                expiryLabel.text = "已过期"
                expiryLabel.textColor = ArcaTheme.errorStatus
                renewButton.configure(title: "续签", tone: .red, enabled: canRenew, loading: false)

            case .unknown:
                expiryLabel.text = "到期时间未知"
                expiryLabel.textColor = ArcaTheme.secondaryText
                renewButton.configure(title: "续签", tone: .purple, enabled: canRenew, loading: false)
            }
        }

        accessibilityIdentifier = "arca.library.card.\(item.id)"
        renewButton.accessibilityLabel = "续签 \(item.name)"
        renewButton.accessibilityIdentifier = "arca.library.renew.\(item.id)"
    }
}

// MARK: - Optical Specular Rim Layer

/// Hairline top-lit gradient border giving Dark Liquid Glass cards subtle physical depth.
@MainActor
final class GlassSpecularRimView: UIView {
    private let cornerRadius: CGFloat
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CAShapeLayer()

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        gradientLayer.startPoint = CGPoint(x: 0.15, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.85, y: 1.0)
        maskLayer.fillColor = UIColor.clear.cgColor
        maskLayer.strokeColor = UIColor.white.cgColor
        gradientLayer.mask = maskLayer
        layer.addSublayer(gradientLayer)
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        let lineWidth: CGFloat = 1.0 / max(traitCollection.displayScale, 2.0) * 1.4
        maskLayer.lineWidth = lineWidth
        let inset = lineWidth / 2
        let radius = min(cornerRadius, bounds.height / 2)
        maskLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerRadius: radius
        ).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        if traitCollection.userInterfaceStyle == .dark {
            gradientLayer.colors = [
                UIColor.white.withAlphaComponent(0.20).cgColor,
                ArcaTheme.colorFromHex(0xA78BFA).withAlphaComponent(0.16).cgColor,
                UIColor.white.withAlphaComponent(0.05).cgColor,
            ]
        } else {
            gradientLayer.colors = [
                UIColor.white.withAlphaComponent(0.75).cgColor,
                ArcaTheme.colorFromHex(0x6D4AFF).withAlphaComponent(0.14).cgColor,
                UIColor.black.withAlphaComponent(0.05).cgColor,
            ]
        }
        gradientLayer.locations = [0.0, 0.45, 1.0]
    }
}

// MARK: - Refined Liquid Glass Renew Button

/// Compact Liquid Glass capsule renew button (Purple / Amber / Red) with >= 44pt accessible hit target.
@MainActor
private final class LiquidGlassRenewButton: UIButton {

    enum Tone {
        case purple
        case orange
        case red
    }

    private let blurBackdrop = UIVisualEffectView(effect: nil)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var currentTitle: String = "续签"
    private var currentTone: Tone = .purple
    private var isLoadingState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        blurBackdrop.isUserInteractionEnabled = false
        blurBackdrop.clipsToBounds = true
        blurBackdrop.layer.cornerCurve = .continuous
        blurBackdrop.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(blurBackdrop, at: 0)

        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        NSLayoutConstraint.activate([
            blurBackdrop.topAnchor.constraint(equalTo: topAnchor),
            blurBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            widthAnchor.constraint(greaterThanOrEqualToConstant: 70),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 34),

            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurBackdrop.layer.cornerRadius = bounds.height / 2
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

    func configure(title: String, tone: Tone, enabled: Bool, loading: Bool) {
        currentTitle = title
        currentTone = tone
        isEnabled = enabled
        setLoading(loading)
        refreshSurface()
    }

    func refreshSurface() {
        let fg: UIColor
        let tintFill: UIColor
        let border: UIColor
        switch currentTone {
        case .purple:
            fg = ArcaTheme.accentHighlight
            tintFill = ArcaTheme.accentTintFill
            border = ArcaTheme.accentGlassBorder
        case .orange:
            fg = ArcaTheme.warningStatus
            tintFill = ArcaTheme.warningTintFill
            border = ArcaTheme.warningGlassBorder
        case .red:
            fg = ArcaTheme.errorStatus
            tintFill = ArcaTheme.errorTintFill
            border = ArcaTheme.errorStatus.withAlphaComponent(0.32)
        }

        spinner.color = fg
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            blurBackdrop.isHidden = true
            blurBackdrop.effect = nil

            var cfg = UIButton.Configuration.glass()
            cfg.title = isLoadingState ? " " : currentTitle
            cfg.baseForegroundColor = fg
            cfg.baseBackgroundColor = tintFill
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                return out
            }
            configuration = cfg
            layer.borderWidth = 0
            return
        }
        #endif

        blurBackdrop.isHidden = reduceTransparency
        blurBackdrop.effect = reduceTransparency
            ? nil
            : UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemThinMaterialLight)
        blurBackdrop.contentView.backgroundColor = tintFill
        blurBackdrop.layer.borderWidth = 1.0 / scale
        blurBackdrop.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor

        var cfg = UIButton.Configuration.plain()
        cfg.title = isLoadingState ? " " : currentTitle
        cfg.baseForegroundColor = fg
        cfg.cornerStyle = .capsule
        if reduceTransparency {
            cfg.background.backgroundColor = tintFill
            cfg.background.strokeColor = border
            cfg.background.strokeWidth = 1.0 / scale
        } else {
            cfg.background.backgroundColor = .clear
        }
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            return out
        }
        configuration = cfg
    }
}
