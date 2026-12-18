import UIKit

/// Unified Graphite & Glacier Blue application card for `资源库` (120Hz ProMotion optimized).
/// - Per Apple HIG Liquid Glass rules: Liquid Glass lives on floating navigation/control layers
///   (tab bar, nav bar, status capsule), while scrolling content cards use a crisp opaque Graphite
///   surface (#20252B) with fine architectural hairline to eliminate per-frame refraction jank.
/// - SideStore-inspired enhanced Renew button (Option 2): tactile press feedback, smooth horizontal
///   Glacier Blue liquid fill progress bar + monospaced `%`, tap-to-cancel while renewing, and brief
///   restrained green checkmark on completion — all within a stable capsule footprint.
/// - Card tap does nothing; long-press opens native context menu.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    static let reuseID = "ArcaLibraryAppCell"

    var cardPreviewView: UIView { cardSurfaceView }

    private let cardSurfaceView = UIView()
    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private var iconTask: Task<Void, Never>?
    private var iconOwner: String?
    private let nameLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let expiryLabel = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
    private let renewButton = GraphiteProgressRenewButton()

    private var onRenewTap: (() -> Void)?
    private var onCancelRenewTap: (() -> Void)?
    private var isCurrentlyRenewing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        applyCardSurface()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyCardSurface()
                self.updateIconHairline()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        iconTask?.cancel()
        iconTask = nil
        iconOwner = nil
        iconView.image = nil
        onRenewTap = nil
        onCancelRenewTap = nil
        isCurrentlyRenewing = false
        renewButton.prepareForReuse()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyCardSurface()
        updateIconHairline()
    }

    private func setupViews() {
        backgroundColor = .clear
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
        renewButton.addTarget(self, action: #selector(renewButtonTapped), for: .touchUpInside)

        cardSurfaceView.addSubview(iconContainer)
        cardSurfaceView.addSubview(textStack)
        cardSurfaceView.addSubview(renewButton)

        NSLayoutConstraint.activate([
            cardSurfaceView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardSurfaceView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardSurfaceView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            cardSurfaceView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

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

    @objc private func renewButtonTapped() {
        if isCurrentlyRenewing {
            ArcaTheme.lightImpactHaptic()
            onCancelRenewTap?()
        } else {
            ArcaTheme.mediumImpactHaptic()
            onRenewTap?()
        }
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

    private func displayIcon(for item: InstalledAppItem) {
        iconTask?.cancel()
        iconTask = nil
        let sameApp = iconOwner == item.id
        iconOwner = item.id
        if !sameApp { iconView.image = nil }
        if sameApp, iconView.image != nil, case .previewGlyph = item.icon { return }
        if let image = ArcaTheme.cachedLibraryIcon(item.icon) {
            iconView.image = image
        } else if let load = ArcaTheme.prewarmLibraryIcon(item.icon) {
            iconTask = Task { [weak self] in
                let image = await load.value
                guard !Task.isCancelled, let self else { return }
                if let image {
                    self.iconView.image = image
                } else if self.iconView.image == nil {
                    self.iconView.image = ArcaTheme.cachedLibraryIcon(.unavailable)
                }
            }
        }
    }

    // MARK: - Configure

    func configure(
        with item: InstalledAppItem,
        canRenew: Bool,
        isPaidAccount: Bool = false,
        onRenew: @escaping () -> Void,
        onCancelRenew: @escaping () -> Void
    ) {
        self.onRenewTap = onRenew
        self.onCancelRenewTap = onCancelRenew
        nameLabel.text = item.name
        displayIcon(for: item)

        let status = item.validityStatus()

        switch item.renewalState {
        case .renewing(let progress, let stage):
            isCurrentlyRenewing = true
            expiryLabel.text = stage.isEmpty ? L("Refreshing…") : stage
            expiryLabel.textColor = ArcaTheme.accent
            renewButton.setState(.renewing(progress: progress), animated: true)

        case .succeeded(let note):
            isCurrentlyRenewing = false
            expiryLabel.text = note
            expiryLabel.textColor = ArcaTheme.successStatus
            renewButton.setState(.succeeded, animated: true)

        case .failed(let reason):
            isCurrentlyRenewing = false
            expiryLabel.text = reason
            expiryLabel.textColor = ArcaTheme.errorStatus
            renewButton.setState(.idle(title: L("Retry"), tone: .critical, enabled: canRenew), animated: true)

        case .idle, .unavailable:
            isCurrentlyRenewing = false
            let buttonTone: GraphiteProgressRenewButton.IdleTone
            switch status {
            case .valid(let days):
                expiryLabel.text = L("Expires in %lld days", days)
                expiryLabel.textColor = ArcaTheme.secondaryText
                let healthyThreshold = isPaidAccount ? 30 : 5
                buttonTone = days >= healthyThreshold ? .healthy : .normal
            case .expiringSoon(let days):
                expiryLabel.text = days <= 0 ? L("Expires today") : L("Expires in %lld days", days)
                expiryLabel.textColor = ArcaTheme.warningStatus
                buttonTone = .expiringSoon
            case .expired:
                expiryLabel.text = L("Expired")
                expiryLabel.textColor = ArcaTheme.errorStatus
                buttonTone = .critical
            case .unknown:
                expiryLabel.text = L("Expiry unknown")
                expiryLabel.textColor = ArcaTheme.secondaryText
                buttonTone = .muted
            }
            renewButton.setState(.idle(title: L("Refresh"), tone: canRenew ? buttonTone : .muted, enabled: canRenew), animated: true)
        }

        accessibilityIdentifier = "arca.library.card.\(item.id)"
        renewButton.accessibilityLabel = isCurrentlyRenewing ? L("Cancel %@", item.name) : L("Refresh %@", item.name)
        renewButton.accessibilityIdentifier = "arca.library.renew.\(item.id)"
    }
}

// MARK: - Weak CADisplayLink Proxy (Prevents Retain Cycles)

@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var target: GraphiteProgressRenewButton?
    init(target: GraphiteProgressRenewButton) {
        self.target = target
    }
    @objc func tick(_ link: CADisplayLink) {
        target?.handleDisplayLinkTick(link)
    }
}

// MARK: - 120Hz ProMotion GPU Fluid Fill Progress Pill + 2A Semantic Status Colors

@MainActor
private final class GraphiteProgressRenewButton: UIControl {

    enum IdleTone: Equatable {
        case healthy      // 5–7d (free) / >30d (paid): crisp Apple systemGreen
        case normal       // 2–4d (free) / 8–30d (paid): crisp Apple systemBlue
        case expiringSoon // <=1d: Apple systemOrange
        case critical     // expired or failed: Apple systemRed
        case muted        // unknown / unavailable: subtle secondary neutral
    }

    enum DisplayState: Equatable {
        case idle(title: String, tone: IdleTone, enabled: Bool)
        case renewing(progress: Double?)
        case succeeded
    }

    private let capsuleView = UIView()
    private let progressLayer = CALayer()
    private let shimmerLayer = CAGradientLayer()
    private let titleLabel = UILabel()
    private let checkmarkView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var currentState: DisplayState = .idle(title: L("Refresh"), tone: .muted, enabled: false)
    private var targetProgress: CGFloat = 0
    private var displayedProgress: CGFloat = 0
    private var lastDisplayedPercent: Int = -1
    private var lastTickTimestamp: CFTimeInterval = 0
    private var shimmerPhase: CGFloat = 0
    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        displayLink?.invalidate()
    }

    private func setup() {
        isAccessibilityElement = true
        accessibilityTraits = .button
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyColors()
            }
        }

        capsuleView.isUserInteractionEnabled = false
        capsuleView.clipsToBounds = true
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsuleView)

        progressLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        progressLayer.opacity = 0
        capsuleView.layer.addSublayer(progressLayer)

        shimmerLayer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmerLayer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmerLayer.colors = [
            UIColor.white.withAlphaComponent(0.0).cgColor,
            UIColor.white.withAlphaComponent(0.16).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
        ]
        shimmerLayer.locations = [0.0, 0.5, 1.0]
        shimmerLayer.opacity = 0
        progressLayer.addSublayer(shimmerLayer)

        titleLabel.isUserInteractionEnabled = false
        titleLabel.textAlignment = .center
        titleLabel.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        capsuleView.addSubview(titleLabel)

        let checkCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        checkmarkView.image = UIImage(systemName: "checkmark", withConfiguration: checkCfg)
        checkmarkView.contentMode = .scaleAspectFit
        checkmarkView.isUserInteractionEnabled = false
        checkmarkView.alpha = 0
        checkmarkView.translatesAutoresizingMaskIntoConstraints = false
        capsuleView.addSubview(checkmarkView)

        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        capsuleView.addSubview(spinner)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            heightAnchor.constraint(equalToConstant: 32),

            capsuleView.topAnchor.constraint(equalTo: topAnchor),
            capsuleView.leadingAnchor.constraint(equalTo: leadingAnchor),
            capsuleView.trailingAnchor.constraint(equalTo: trailingAnchor),
            capsuleView.bottomAnchor.constraint(equalTo: bottomAnchor),

            titleLabel.centerYAnchor.constraint(equalTo: capsuleView.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: capsuleView.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: capsuleView.trailingAnchor, constant: -14),

            checkmarkView.centerXAnchor.constraint(equalTo: capsuleView.centerXAnchor),
            checkmarkView.centerYAnchor.constraint(equalTo: capsuleView.centerYAnchor),

            spinner.centerXAnchor.constraint(equalTo: capsuleView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: capsuleView.centerYAnchor),
        ])

        applyColors()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = capsuleView.bounds.width
        let h = capsuleView.bounds.height
        capsuleView.layer.cornerRadius = h / 2
        guard w > 0, h > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        progressLayer.position = CGPoint(x: 0, y: h / 2)
        shimmerLayer.frame = CGRect(x: -w * 0.45, y: 0, width: w * 0.45, height: h)
        applyProgressLayerTransform()
        CATransaction.commit()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let scale: CGFloat = isHighlighted ? 0.93 : 1.0
            let targetAlpha: CGFloat = isHighlighted ? 0.84 : (isEnabled ? 1.0 : 0.48)
            if UIAccessibility.isReduceMotionEnabled {
                capsuleView.alpha = targetAlpha
            } else {
                UIView.animate(
                    withDuration: isHighlighted ? 0.12 : 0.24,
                    delay: 0,
                    usingSpringWithDamping: 0.72,
                    initialSpringVelocity: 0.4,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.capsuleView.transform = CGAffineTransform(scaleX: scale, y: scale)
                    self.capsuleView.alpha = targetAlpha
                }
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyColors()
    }

    func prepareForReuse() {
        stopDisplayLink()
        targetProgress = 0
        displayedProgress = 0
        lastDisplayedPercent = -1
        capsuleView.transform = .identity
        spinner.stopAnimating()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayer.opacity = 0
        shimmerLayer.opacity = 0
        applyProgressLayerTransform()
        CATransaction.commit()
        checkmarkView.alpha = 0
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        lastTickTimestamp = 0
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastTickTimestamp = 0
    }

    /// Strict milestone ceiling: lets fluid damping glide gently while waiting on network/RSD
    /// without ever fabricating completion or crossing the next real backend milestone.
    private func milestoneCeiling(for target: CGFloat) -> CGFloat {
        if target >= 0.96 { return 1.0 }
        if target >= 0.82 { return 0.94 }
        if target >= 0.40 { return 0.78 }
        if target >= 0.28 { return 0.39 }
        if target >= 0.06 { return 0.26 }
        return target
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard case .renewing = currentState else {
            stopDisplayLink()
            return
        }
        let dt: CGFloat
        if lastTickTimestamp == 0 {
            dt = 1.0 / 120.0
        } else {
            dt = CGFloat(min(max(link.timestamp - lastTickTimestamp, 0.001), 0.05))
        }
        lastTickTimestamp = link.timestamp

        let ceiling = milestoneCeiling(for: targetProgress)
        if displayedProgress < targetProgress {
            // Crisp 120Hz exponential catch-up toward real milestone
            let factor = 1.0 - exp(-11.5 * dt)
            displayedProgress += (targetProgress - displayedProgress) * factor
            if targetProgress - displayedProgress < 0.002 {
                displayedProgress = targetProgress
            }
        } else if displayedProgress < ceiling {
            // Subtle, alive drift toward the current stage ceiling while network/RSD responds
            let driftFactor = 1.0 - exp(-0.42 * dt)
            displayedProgress += (ceiling - displayedProgress) * driftFactor
        }

        shimmerPhase += dt * 0.95
        if shimmerPhase > 1.6 { shimmerPhase = -0.5 }

        let w = capsuleView.bounds.width
        let h = capsuleView.bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyProgressLayerTransform()
        if w > 0, h > 0 {
            let shimmerW = w * 0.45
            shimmerLayer.frame = CGRect(x: shimmerPhase * (w + shimmerW) - shimmerW, y: 0, width: shimmerW, height: h)
        }
        CATransaction.commit()

        let pct = Int((displayedProgress * 100).rounded())
        if pct != lastDisplayedPercent && displayedProgress >= 0.02 {
            lastDisplayedPercent = pct
            titleLabel.text = "\(pct)%"
        }
    }

    private func applyProgressLayerTransform() {
        let clamped = max(0.001, min(1.0, displayedProgress))
        progressLayer.transform = CATransform3DMakeScale(clamped, 1.0, 1.0)
    }

    func setState(_ state: DisplayState, animated: Bool) {
        let previous = currentState
        currentState = state
        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled

        switch state {
        case .idle(let title, _, let enabled):
            stopDisplayLink()
            isEnabled = enabled
            targetProgress = 0
            displayedProgress = 0
            lastDisplayedPercent = -1
            spinner.stopAnimating()
            titleLabel.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            titleLabel.text = title
            let apply = {
                self.titleLabel.alpha = 1
                self.checkmarkView.alpha = 0
                self.capsuleView.alpha = enabled ? 1.0 : 0.55
                self.applyColors()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(!shouldAnimate)
            progressLayer.opacity = 0
            shimmerLayer.opacity = 0
            applyProgressLayerTransform()
            CATransaction.commit()
            if shouldAnimate && previous != state {
                UIView.animate(withDuration: 0.22, animations: apply)
            } else {
                apply()
            }

        case .renewing(let progress):
            isEnabled = true
            let clamped = CGFloat(min(max(progress ?? 0, 0), 1))
            let wasRenewing: Bool
            if case .renewing = previous { wasRenewing = true } else { wasRenewing = false }

            // Never regress displayed progress backwards on a continuous renewal run
            targetProgress = wasRenewing ? max(targetProgress, clamped) : clamped
            if !wasRenewing {
                displayedProgress = min(clamped, 0.04)
                lastDisplayedPercent = -1
            }
            let showPercent = (progress != nil && max(targetProgress, displayedProgress) >= 0.02)

            if showPercent {
                spinner.stopAnimating()
                titleLabel.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .bold)
                if UIAccessibility.isReduceMotionEnabled {
                    displayedProgress = targetProgress
                    let pct = Int((displayedProgress * 100).rounded())
                    lastDisplayedPercent = pct
                    titleLabel.text = "\(pct)%"
                } else {
                    let pct = Int((max(displayedProgress, 0.02) * 100).rounded())
                    if lastDisplayedPercent < 0 {
                        lastDisplayedPercent = pct
                        titleLabel.text = "\(pct)%"
                    }
                    startDisplayLinkIfNeeded()
                }
            } else {
                stopDisplayLink()
                titleLabel.text = " "
                spinner.startAnimating()
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progressLayer.opacity = showPercent ? 1 : 0
            shimmerLayer.opacity = (showPercent && !UIAccessibility.isReduceMotionEnabled) ? 1 : 0
            if UIAccessibility.isReduceMotionEnabled {
                applyProgressLayerTransform()
            }
            CATransaction.commit()

            let apply = {
                self.titleLabel.alpha = showPercent ? 1 : 0
                self.checkmarkView.alpha = 0
                self.capsuleView.alpha = 1.0
                self.applyColors()
            }
            if shouldAnimate && !wasRenewing {
                UIView.animate(withDuration: 0.20, animations: apply)
            } else {
                apply()
            }

        case .succeeded:
            stopDisplayLink()
            isEnabled = false
            targetProgress = 1.0
            displayedProgress = 1.0
            lastDisplayedPercent = 100
            spinner.stopAnimating()
            titleLabel.text = " "

            CATransaction.begin()
            CATransaction.setAnimationDuration(shouldAnimate ? 0.18 : 0)
            progressLayer.opacity = 1
            shimmerLayer.opacity = 0
            applyProgressLayerTransform()
            CATransaction.commit()

            let apply = {
                self.titleLabel.alpha = 0
                self.checkmarkView.alpha = 1
                self.capsuleView.alpha = 1.0
                self.applyColors()
            }
            if shouldAnimate {
                UIView.animate(withDuration: 0.22, animations: apply)
                checkmarkView.transform = CGAffineTransform(scaleX: 0.55, y: 0.55)
                UIView.animate(
                    withDuration: 0.36,
                    delay: 0.04,
                    usingSpringWithDamping: 0.62,
                    initialSpringVelocity: 0.85,
                    options: []
                ) {
                    self.checkmarkView.transform = .identity
                }
            } else {
                apply()
            }
        }
    }

    private func tintColor(for tone: IdleTone) -> UIColor {
        switch tone {
        case .healthy: return ArcaTheme.successStatus
        case .normal: return ArcaTheme.accent
        case .expiringSoon: return ArcaTheme.warningStatus
        case .critical: return ArcaTheme.errorStatus
        case .muted: return ArcaTheme.secondaryText
        }
    }

    private func applyColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let scale = max(traitCollection.displayScale, 2.0)
        capsuleView.layer.borderWidth = 1.0 / scale
        spinner.color = ArcaTheme.accent

        switch currentState {
        case .idle(_, let tone, _):
            let base = tintColor(for: tone).resolvedColor(with: traitCollection)
            if tone == .muted {
                capsuleView.backgroundColor = ArcaTheme.subtleFill
                capsuleView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
                titleLabel.textColor = ArcaTheme.secondaryText
            } else {
                capsuleView.backgroundColor = base.withAlphaComponent(isDark ? 0.17 : 0.12)
                capsuleView.layer.borderColor = base.withAlphaComponent(isDark ? 0.34 : 0.24).cgColor
                titleLabel.textColor = base
            }
            progressLayer.backgroundColor = base.withAlphaComponent(0.30).cgColor

        case .renewing:
            let blue = ArcaTheme.accent.resolvedColor(with: traitCollection)
            capsuleView.backgroundColor = blue.withAlphaComponent(isDark ? 0.14 : 0.10)
            capsuleView.layer.borderColor = blue.withAlphaComponent(isDark ? 0.42 : 0.32).cgColor
            progressLayer.backgroundColor = blue.withAlphaComponent(isDark ? 0.42 : 0.28).cgColor
            titleLabel.textColor = isDark ? .white : blue

        case .succeeded:
            let green = ArcaTheme.successStatus.resolvedColor(with: traitCollection)
            capsuleView.backgroundColor = green.withAlphaComponent(isDark ? 0.20 : 0.14)
            capsuleView.layer.borderColor = green.withAlphaComponent(isDark ? 0.46 : 0.34).cgColor
            progressLayer.backgroundColor = green.withAlphaComponent(isDark ? 0.26 : 0.18).cgColor
            checkmarkView.tintColor = green
        }
    }
}
