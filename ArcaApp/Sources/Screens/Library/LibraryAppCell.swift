import UIKit

/// Compact installed-app list row:
/// - Left: real/rendered app icon (46×46 continuous corners)
/// - Middle: app name, expiry countdown / inline renewal status, slim 3 pt progress bar
/// - Right: independent, compact "续签" capsule button (never half-row width, non-conflicting tap region)
/// Strictly no three-dot menu and no full-card brand color fill.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    private let iconView = UIImageView()
    private let nameLabel = ArcaTheme.label(style: .body, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let expiryLabel = ArcaTheme.label(style: .footnote, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressFillWidthConstraint: NSLayoutConstraint!

    private let renewButton = CompactTouchButton(type: .system)
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let separatorView = UIView()

    private var onRenewTap: (() -> Void)?
    private var currentFraction: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRenewTap = nil
        activityIndicator.stopAnimating()
        renewButton.isHidden = false
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var bg = UIBackgroundConfiguration.clear()
        if state.isHighlighted || state.isSelected {
            bg.backgroundColor = ArcaTheme.subtleFill.withAlphaComponent(0.65)
        } else {
            bg.backgroundColor = ArcaTheme.surfaceBackground
        }
        backgroundConfiguration = bg
    }

    private func setupViews() {
        contentView.isOpaque = false

        iconView.contentMode = .scaleAspectFill
        iconView.layer.cornerCurve = .continuous
        iconView.layer.cornerRadius = ArcaTheme.Radius.icon
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        progressTrack.backgroundColor = ArcaTheme.subtleFill
        progressTrack.layer.cornerCurve = .continuous
        progressTrack.layer.cornerRadius = 1.5
        progressTrack.clipsToBounds = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false

        progressFill.layer.cornerCurve = .continuous
        progressFill.layer.cornerRadius = 1.5
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, expiryLabel, progressTrack])
        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.setCustomSpacing(6, after: expiryLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        renewButton.translatesAutoresizingMaskIntoConstraints = false
        renewButton.setContentHuggingPriority(.required, for: .horizontal)
        renewButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        renewButton.addAction(UIAction { [weak self] _ in
            ArcaTheme.lightImpactHaptic()
            self?.onRenewTap?()
        }, for: .touchUpInside)

        activityIndicator.hidesWhenStopped = true
        activityIndicator.color = ArcaTheme.sageInk
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        separatorView.backgroundColor = ArcaTheme.separator
        separatorView.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconView)
        contentView.addSubview(textStack)
        contentView.addSubview(renewButton)
        contentView.addSubview(activityIndicator)
        contentView.addSubview(separatorView)

        progressFillWidthConstraint = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: 0.5)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 46),
            iconView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 13),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            textStack.trailingAnchor.constraint(equalTo: renewButton.leadingAnchor, constant: -14),

            progressTrack.heightAnchor.constraint(equalToConstant: 3),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            progressFillWidthConstraint,

            renewButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            renewButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            activityIndicator.centerXAnchor.constraint(equalTo: renewButton.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: renewButton.centerYAnchor),

            separatorView.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            separatorView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separatorView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            separatorView.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)),
        ])
    }

    func configure(
        with item: InstalledAppItem,
        canRenew: Bool,
        isFirst: Bool,
        isLast: Bool,
        onRenew: @escaping () -> Void
    ) {
        self.onRenewTap = onRenew
        nameLabel.text = item.name
        separatorView.isHidden = isLast

        // Rounded outer corners on first & last rows for crisp native inset-grouped container feel
        layer.cornerCurve = .continuous
        if isFirst && isLast {
            layer.cornerRadius = ArcaTheme.Radius.card
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            clipsToBounds = true
        } else if isFirst {
            layer.cornerRadius = ArcaTheme.Radius.card
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            clipsToBounds = true
        } else if isLast {
            layer.cornerRadius = ArcaTheme.Radius.card
            layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            clipsToBounds = true
        } else {
            layer.cornerRadius = 0
            clipsToBounds = false
        }

        // Render crisp icon
        switch item.icon {
        case .previewSymbol(let name, let tintHex, let backdropHex):
            let tint = ArcaTheme.dynamic(light: tintHex, dark: tintHex)
            let bg = ArcaTheme.dynamic(light: backdropHex, dark: backdropHex)
            iconView.image = ArcaTheme.renderPreviewAppIcon(symbol: name, tint: tint, backdrop: bg)
        case .systemFallback(let name):
            iconView.image = ArcaTheme.renderPreviewAppIcon(symbol: name, tint: ArcaTheme.sageInk, backdrop: ArcaTheme.sageWash)
        }

        // Configure expiry & inline renewal progress state
        let targetFraction: CGFloat
        let barColor: UIColor

        switch item.renewalState {
        case .idle:
            expiryLabel.text = item.expirySummaryText
            expiryLabel.textColor = item.isExpiringSoon ? ArcaTheme.expiryWarning : ArcaTheme.secondaryText
            targetFraction = CGFloat(item.validityFraction)
            barColor = item.isExpiringSoon ? ArcaTheme.expiryWarning : ArcaTheme.sageAccent
            activityIndicator.stopAnimating()
            renewButton.isHidden = false
            applyRenewButtonStyle(title: "续签", enabled: canRenew, emphasized: item.isExpiringSoon)

        case .renewing(let progress, let stage):
            expiryLabel.text = stage
            expiryLabel.textColor = ArcaTheme.sageInk
            targetFraction = CGFloat(min(max(progress, 0.08), 1.0))
            barColor = ArcaTheme.sageAccent
            renewButton.isHidden = true
            activityIndicator.startAnimating()

        case .completed(let note):
            expiryLabel.text = note
            expiryLabel.textColor = ArcaTheme.sageInk
            targetFraction = CGFloat(item.validityFraction)
            barColor = ArcaTheme.sageAccent
            activityIndicator.stopAnimating()
            renewButton.isHidden = false
            applyRenewButtonStyle(title: "续签", enabled: canRenew, emphasized: false)

        case .unavailable(let reason):
            expiryLabel.text = reason
            expiryLabel.textColor = ArcaTheme.secondaryText
            targetFraction = CGFloat(item.validityFraction)
            barColor = ArcaTheme.subtleFill
            activityIndicator.stopAnimating()
            renewButton.isHidden = false
            applyRenewButtonStyle(title: "续签", enabled: false, emphasized: false)
        }

        progressFill.backgroundColor = barColor
        updateProgressMultiplier(targetFraction)

        accessibilityIdentifier = "arca.library.app.\(item.id)"
        renewButton.accessibilityLabel = "续签 \(item.name)"
    }

    private func applyRenewButtonStyle(title: String, enabled: Bool, emphasized: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 13, bottom: 6, trailing: 13)
        cfg.baseBackgroundColor = emphasized ? ArcaTheme.expiryWarning.withAlphaComponent(0.16) : ArcaTheme.sageWash
        cfg.baseForegroundColor = emphasized ? ArcaTheme.expiryWarning : ArcaTheme.sageInk
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            return out
        }
        renewButton.configuration = cfg
        renewButton.isEnabled = enabled
    }

    private func updateProgressMultiplier(_ multiplier: CGFloat) {
        let clamped = min(max(multiplier, 0.04), 1.0)
        guard abs(clamped - currentFraction) > 0.001 else { return }
        currentFraction = clamped
        progressFillWidthConstraint.isActive = false
        progressFillWidthConstraint = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: clamped)
        progressFillWidthConstraint.isActive = true
    }
}

/// Visually compact capsule button that maintains an accessible 44×44pt minimum hit target.
@MainActor
private final class CompactTouchButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}
