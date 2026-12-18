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
        renewButton.addTarget(self, action: #selector(renewButtonTapped), for: .touchUpInside)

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
            renewButton.setState(.idle(title: L("Retry"), enabled: canRenew), animated: true)

        case .idle, .unavailable:
            isCurrentlyRenewing = false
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
            renewButton.setState(.idle(title: L("Refresh"), enabled: canRenew), animated: false)
        }

        accessibilityIdentifier = "arca.library.card.\(item.id)"
        renewButton.accessibilityLabel = isCurrentlyRenewing ? L("Cancel %@", item.name) : L("Refresh %@", item.name)
        renewButton.accessibilityIdentifier = "arca.library.renew.\(item.id)"
    }
}

// MARK: - SideStore-Enhanced Horizontal Liquid Fill Progress Pill (Tactile & 120Hz)

@MainActor
private final class GraphiteProgressRenewButton: UIControl {

    enum DisplayState: Equatable {
        case idle(title: String, enabled: Bool)
        case renewing(progress: Double?)
        case succeeded
    }

    private let capsuleView = UIView()
    private let progressFillView = UIView()
    private let titleLabel = UILabel()
    private let checkmarkView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var currentState: DisplayState = .idle(title: L("Refresh"), enabled: false)
    private var currentProgress: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        isAccessibilityElement = true
        accessibilityTraits = .button

        capsuleView.isUserInteractionEnabled = false
        capsuleView.clipsToBounds = true
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsuleView)

        progressFillView.isUserInteractionEnabled = false
        progressFillView.alpha = 0
        capsuleView.addSubview(progressFillView)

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
        capsuleView.layer.cornerRadius = bounds.height / 2
        updateProgressFillFrame(animated: false)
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
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyColors()
    }

    func prepareForReuse() {
        currentProgress = 0
        capsuleView.transform = .identity
        spinner.stopAnimating()
        progressFillView.alpha = 0
        checkmarkView.alpha = 0
    }

    func setState(_ state: DisplayState, animated: Bool) {
        let previous = currentState
        currentState = state
        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled

        switch state {
        case .idle(let title, let enabled):
            isEnabled = enabled
            currentProgress = 0
            spinner.stopAnimating()
            titleLabel.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            titleLabel.text = title
            let apply = {
                self.titleLabel.alpha = 1
                self.checkmarkView.alpha = 0
                self.progressFillView.alpha = 0
                self.capsuleView.alpha = enabled ? 1.0 : 0.48
                self.applyColors()
            }
            if shouldAnimate && previous != state {
                UIView.animate(withDuration: 0.22, animations: apply)
            } else {
                apply()
            }

        case .renewing(let progress):
            isEnabled = true
            let clamped = CGFloat(min(max(progress ?? 0, 0), 1))
            currentProgress = clamped
            let showPercent = (progress != nil && clamped >= 0.02)

            if showPercent {
                spinner.stopAnimating()
                let pct = Int((clamped * 100).rounded())
                titleLabel.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .bold)
                titleLabel.text = "\(pct)%"
            } else {
                titleLabel.text = " "
                spinner.startAnimating()
            }

            let apply = {
                self.titleLabel.alpha = showPercent ? 1 : 0
                self.checkmarkView.alpha = 0
                self.progressFillView.alpha = showPercent ? 1 : 0
                self.capsuleView.alpha = 1.0
                self.applyColors()
            }
            if shouldAnimate {
                UIView.animate(withDuration: 0.20, animations: apply)
            } else {
                apply()
            }
            updateProgressFillFrame(animated: shouldAnimate)

        case .succeeded:
            isEnabled = false
            currentProgress = 1.0
            spinner.stopAnimating()
            titleLabel.text = " "
            let apply = {
                self.titleLabel.alpha = 0
                self.checkmarkView.alpha = 1
                self.progressFillView.alpha = 1
                self.capsuleView.alpha = 1.0
                self.applyColors()
            }
            if shouldAnimate {
                UIView.animate(withDuration: 0.22, animations: apply)
                updateProgressFillFrame(animated: true)
                checkmarkView.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
                UIView.animate(
                    withDuration: 0.34,
                    delay: 0.04,
                    usingSpringWithDamping: 0.62,
                    initialSpringVelocity: 0.8,
                    options: []
                ) {
                    self.checkmarkView.transform = .identity
                }
            } else {
                apply()
                updateProgressFillFrame(animated: false)
            }
        }
    }

    private func updateProgressFillFrame(animated: Bool) {
        let w = capsuleView.bounds.width
        let h = capsuleView.bounds.height
        guard w > 0, h > 0 else { return }
        let targetWidth = max(0, min(w, w * currentProgress))
        let targetFrame = CGRect(x: 0, y: 0, width: targetWidth, height: h)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.progressFillView.frame = targetFrame
            }
        } else {
            progressFillView.frame = targetFrame
        }
    }

    private func applyColors() {
        let scale = max(traitCollection.displayScale, 2.0)
        capsuleView.layer.borderWidth = 1.0 / scale
        spinner.color = ArcaTheme.accent

        switch currentState {
        case .idle:
            capsuleView.backgroundColor = ArcaTheme.accentTintFill
            capsuleView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            titleLabel.textColor = ArcaTheme.accent
            progressFillView.backgroundColor = ArcaTheme.accent.withAlphaComponent(0.30)

        case .renewing:
            capsuleView.backgroundColor = ArcaTheme.subtleFill
            capsuleView.layer.borderColor = ArcaTheme.accent.withAlphaComponent(0.35).cgColor
            progressFillView.backgroundColor = ArcaTheme.accent.withAlphaComponent(0.32)
            titleLabel.textColor = ArcaTheme.primaryText

        case .succeeded:
            capsuleView.backgroundColor = ArcaTheme.successStatus.withAlphaComponent(0.18)
            capsuleView.layer.borderColor = ArcaTheme.successStatus.withAlphaComponent(0.45).cgColor
            progressFillView.backgroundColor = ArcaTheme.successStatus.withAlphaComponent(0.24)
            checkmarkView.tintColor = ArcaTheme.successStatus
        }
    }
}
