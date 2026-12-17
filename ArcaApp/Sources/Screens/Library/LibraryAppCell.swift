import UIKit

/// Refined installed-app card row (Stage 1 visual overhaul):
/// - Left: Original app icon (46×46 continuous rounded corners, aspect-preserved)
/// - Middle: App name (high priority) + subtle developer signing / account subtitle
/// - Right: Interactive Validity Pill ("6 DAYS" / "1 DAY" / "EXPIRED" / "UNKNOWN" / spinner / "DONE") + subtle disclosure chevron
/// - Zero horizontal progress bar; pill tap strictly triggers single-app renewal without opening app detail.
@MainActor
final class LibraryAppCell: UICollectionViewCell {

    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let nameLabel = ArcaTheme.label(style: .body, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let subtitleLabel = ArcaTheme.label(style: .footnote, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)

    private let validityPillButton = ValidityPillButton(type: .system)
    private let pillSpinner = UIActivityIndicatorView(style: .medium)
    private let chevronView = UIImageView()
    private let separatorView = UIView()

    private var onRenewTap: (() -> Void)?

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
        pillSpinner.stopAnimating()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var bg = UIBackgroundConfiguration.clear()
        if state.isHighlighted || state.isSelected {
            bg.backgroundColor = UIColor.systemFill
        } else {
            bg.backgroundColor = ArcaTheme.surfaceBackground
        }
        backgroundConfiguration = bg
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateHairlineBorder()
    }

    private func updateHairlineBorder() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconContainer.layer.borderWidth = 1.0 / scale
        iconContainer.layer.borderColor = ArcaTheme.separator.withAlphaComponent(0.35).resolvedColor(with: traitCollection).cgColor
    }

    private func setupViews() {
        contentView.isOpaque = false

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.layer.cornerCurve = .continuous
        iconContainer.layer.cornerRadius = ArcaTheme.Radius.icon
        iconContainer.clipsToBounds = true
        updateHairlineBorder()

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        // Single UIAction attached once on init (never duplicated on reuse/configure)
        validityPillButton.translatesAutoresizingMaskIntoConstraints = false
        validityPillButton.setContentHuggingPriority(.required, for: .horizontal)
        validityPillButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        validityPillButton.addAction(UIAction { [weak self] _ in
            ArcaTheme.lightImpactHaptic()
            self?.onRenewTap?()
        }, for: .touchUpInside)

        pillSpinner.hidesWhenStopped = true
        pillSpinner.color = ArcaTheme.accent
        pillSpinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        pillSpinner.isUserInteractionEnabled = false
        pillSpinner.translatesAutoresizingMaskIntoConstraints = false
        validityPillButton.addSubview(pillSpinner)

        let chevronConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        chevronView.image = UIImage(systemName: "chevron.right", withConfiguration: chevronConfig)
        chevronView.tintColor = ArcaTheme.tertiaryText
        chevronView.contentMode = .scaleAspectFit
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        separatorView.backgroundColor = ArcaTheme.separator
        separatorView.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconContainer)
        contentView.addSubview(textStack)
        contentView.addSubview(validityPillButton)
        contentView.addSubview(chevronView)
        contentView.addSubview(separatorView)

        NSLayoutConstraint.activate([
            iconContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 46),
            iconContainer.heightAnchor.constraint(equalToConstant: 46),

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 13),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: validityPillButton.leadingAnchor, constant: -10),

            validityPillButton.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -8),
            validityPillButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            validityPillButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 66),

            pillSpinner.centerXAnchor.constraint(equalTo: validityPillButton.centerXAnchor),
            pillSpinner.centerYAnchor.constraint(equalTo: validityPillButton.centerYAnchor),

            chevronView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            chevronView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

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
        subtitleLabel.text = item.subtitleText
        separatorView.isHidden = isLast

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

        iconView.image = ArcaTheme.resolveAppIcon(item.icon, size: 46)

        configureValidityPill(for: item, canRenew: canRenew)

        accessibilityIdentifier = "arca.library.app.\(item.id)"
        validityPillButton.accessibilityIdentifier = "arca.library.pill.\(item.id)"
    }

    private func configureValidityPill(for item: InstalledAppItem, canRenew: Bool) {
        switch item.renewalState {
        case .renewing:
            applyPillStyle(
                title: " ",
                foreground: ArcaTheme.accent,
                background: ArcaTheme.accentTintFill,
                enabled: false
            )
            pillSpinner.startAnimating()
            validityPillButton.accessibilityLabel = "正在续签 \(item.name)"

        case .succeeded:
            pillSpinner.stopAnimating()
            applyPillStyle(
                title: "DONE",
                foreground: ArcaTheme.successStatus,
                background: ArcaTheme.successStatus.withAlphaComponent(0.14),
                enabled: false
            )
            validityPillButton.accessibilityLabel = "\(item.name) 续签完成"

        case .failed:
            pillSpinner.stopAnimating()
            applyPillStyle(
                title: "FAILED",
                foreground: ArcaTheme.errorStatus,
                background: ArcaTheme.errorTintFill,
                enabled: canRenew
            )
            validityPillButton.accessibilityLabel = "\(item.name) 续签失败，点击重试"

        case .idle, .unavailable:
            pillSpinner.stopAnimating()
            let status = item.validityStatus()
            let fg: UIColor
            let bg: UIColor
            switch status {
            case .valid:
                fg = ArcaTheme.accent
                bg = ArcaTheme.accentTintFill
            case .expiringSoon:
                fg = ArcaTheme.warningStatus
                bg = ArcaTheme.warningTintFill
            case .expired:
                fg = ArcaTheme.errorStatus
                bg = ArcaTheme.errorTintFill
            case .unknown:
                fg = ArcaTheme.secondaryText
                bg = ArcaTheme.subtleFill
            }
            applyPillStyle(
                title: status.pillText,
                foreground: fg,
                background: bg,
                enabled: canRenew
            )
            validityPillButton.accessibilityLabel = "续签 \(item.name)，当前有效期 \(status.pillText)"
        }
    }

    private func applyPillStyle(title: String, foreground: UIColor, background: UIColor, enabled: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        cfg.baseBackgroundColor = background
        cfg.baseForegroundColor = foreground
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.monospacedDigitFont(for: .caption1, weight: .semibold)
            return out
        }
        validityPillButton.configuration = cfg
        validityPillButton.isEnabled = enabled
    }
}

/// Interactive validity capsule button with a guaranteed >= 44pt accessible hit area
/// strictly isolated from cell row selection so pill taps never accidentally open App Detail.
@MainActor
private final class ValidityPillButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}
