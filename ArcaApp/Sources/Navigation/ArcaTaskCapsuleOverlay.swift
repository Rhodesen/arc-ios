import UIKit

/// Arca custom in-app floating status capsule (non-ActivityKit, zero Widget Extension, zero extra App ID).
/// - Anchored centered directly beneath iPhone's native Dynamic Island (`safeAreaLayoutGuide.topAnchor + 4`),
///   inside the top navigation bar band so it never obscures the native large title or shifts list layout.
/// - Deep Graphite Liquid Glass surface (`UIGlassEffect(.regular)` on iOS 26+, restrained Graphite `#20252B` on iOS 16–25).
/// - Glacier Blue (#8BBCEB) for active states, restrained green for success (~1.8s fade-out), system red for persistent faults.
/// - Zero purple glow, zero verbose logs, zero network jargon.
@MainActor
final class ArcaTaskCapsuleOverlay: UIView {

    var onAutoDismiss: ((String) -> Void)?

    private let surfaceEffectView = UIVisualEffectView(effect: nil)
    private let rowStack = UIStackView()
    private let indicatorSlot = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIcon = UIImageView()
    private let messageLabel = ArcaTheme.label(style: .footnote, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)

    private var currentModel: ArcaStatusCapsuleModel?
    private var isVisible = false
    private var autoDismissWorkItem: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        applySurface()
        setInitialHiddenState()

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
        autoDismissWorkItem?.cancel()
    }

    // MARK: - Public Rendering

    func render(model: ArcaStatusCapsuleModel?) {
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil
        currentModel = model

        guard let model else {
            hideCapsule(animated: true)
            return
        }

        applyModel(model)

        if !isVisible {
            showCapsule(animated: true)
        }

        if let delay = model.autoDismissAfter {
            let targetID = model.id
            let work = DispatchWorkItem { [weak self] in
                self?.onAutoDismiss?(targetID)
            }
            autoDismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: - Pass-Through Hit Testing

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Purely passive status capsule: never blocks touches to navigation bar or content below.
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            return
        }
        #endif
        surfaceEffectView.layer.cornerRadius = surfaceEffectView.bounds.height / 2
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applySurface()
    }

    @objc private func handleReduceTransparencyChanged() {
        applySurface()
    }

    // MARK: - Setup

    private func setupHierarchy() {
        backgroundColor = .clear
        isUserInteractionEnabled = false

        surfaceEffectView.translatesAutoresizingMaskIntoConstraints = false
        surfaceEffectView.clipsToBounds = true
        surfaceEffectView.layer.cornerCurve = .continuous
        addSubview(surfaceEffectView)

        indicatorSlot.translatesAutoresizingMaskIntoConstraints = false

        spinner.hidesWhenStopped = true
        spinner.color = ArcaTheme.accent
        spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusIcon.contentMode = .scaleAspectFit
        statusIcon.translatesAutoresizingMaskIntoConstraints = false

        indicatorSlot.addSubview(spinner)
        indicatorSlot.addSubview(statusIcon)

        messageLabel.lineBreakMode = .byTruncatingTail

        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 7
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.addArrangedSubview(indicatorSlot)
        rowStack.addArrangedSubview(messageLabel)
        surfaceEffectView.contentView.addSubview(rowStack)

        NSLayoutConstraint.activate([
            surfaceEffectView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 4),
            surfaceEffectView.centerXAnchor.constraint(equalTo: centerXAnchor),
            surfaceEffectView.heightAnchor.constraint(equalToConstant: 36),
            surfaceEffectView.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
            surfaceEffectView.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),

            indicatorSlot.widthAnchor.constraint(equalToConstant: 16),
            indicatorSlot.heightAnchor.constraint(equalToConstant: 16),
            spinner.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIcon.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            statusIcon.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIcon.widthAnchor.constraint(equalToConstant: 15),
            statusIcon.heightAnchor.constraint(equalToConstant: 15),

            rowStack.leadingAnchor.constraint(equalTo: surfaceEffectView.contentView.leadingAnchor, constant: 14),
            rowStack.trailingAnchor.constraint(equalTo: surfaceEffectView.contentView.trailingAnchor, constant: -15),
            rowStack.centerYAnchor.constraint(equalTo: surfaceEffectView.contentView.centerYAnchor),
        ])
    }

    private func applySurface() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = ArcaTheme.capsuleGlassTint
            surfaceEffectView.effect = glass
            surfaceEffectView.backgroundColor = nil
            surfaceEffectView.cornerConfiguration = .capsule()
            surfaceEffectView.layer.borderWidth = 0
            return
        }
        #endif

        // Restrained Graphite Gray surface fallback on iOS 16–25 / Reduce Transparency
        surfaceEffectView.effect = nil
        surfaceEffectView.backgroundColor = ArcaTheme.surfaceBackground
        surfaceEffectView.layer.borderWidth = 1.0 / scale
        surfaceEffectView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    private func applyModel(_ model: ArcaStatusCapsuleModel) {
        messageLabel.text = model.message
        accessibilityLabel = model.message

        if model.isLoading {
            statusIcon.isHidden = true
            spinner.color = ArcaTheme.accent
            spinner.startAnimating()
            messageLabel.textColor = ArcaTheme.primaryText
        } else {
            spinner.stopAnimating()
            statusIcon.isHidden = false
            let symCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            switch model.tone {
            case .active:
                statusIcon.image = UIImage(systemName: "circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.accent
                messageLabel.textColor = ArcaTheme.primaryText
            case .success:
                statusIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.successStatus
                messageLabel.textColor = ArcaTheme.primaryText
            case .error:
                statusIcon.image = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.errorStatus
                messageLabel.textColor = ArcaTheme.primaryText
            }
        }
    }

    // MARK: - Smooth Show / Hide Transitions

    private func setInitialHiddenState() {
        isHidden = true
        alpha = 0
        isVisible = false
        surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: -8).scaledBy(x: 0.92, y: 0.92)
    }

    private func showCapsule(animated: Bool) {
        isVisible = true
        isHidden = false
        let apply = {
            self.alpha = 1
            self.surfaceEffectView.transform = .identity
        }
        animate(animated: animated, changes: apply)
    }

    private func hideCapsule(animated: Bool) {
        guard isVisible else { return }
        isVisible = false
        let apply = {
            self.alpha = 0
            self.surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: -8).scaledBy(x: 0.92, y: 0.92)
        }
        animate(animated: animated, changes: apply) {
            if !self.isVisible {
                self.isHidden = true
            }
        }
    }

    private func animate(animated: Bool, changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if !animated || UIAccessibility.isReduceMotionEnabled {
            changes()
            completion?()
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.30, bounce: 0.08, animations: changes) { _ in
                completion?()
            }
        } else {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: changes) { _ in
                completion?()
            }
        }
    }
}
