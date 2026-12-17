import UIKit

/// Rex-inspired in-app floating task capsule anchored strictly beneath iPhone's native Dynamic Island / top safe area.
/// - Pure UIKit inside the main Arca app (zero ActivityKit, zero Widget Extension, zero extra App ID).
/// - Hidden completely when idle (occupies zero layout space and passes all touches through).
/// - Uses native `UIGlassEffect(.regular)` on iOS 26+, native `UIBlurEffect(.systemChromeMaterial)` on iOS 16–25,
///   and opaque semantic elevation when Reduce Transparency is enabled.
/// - Tap collapsed capsule -> expands downward into a detailed task panel (real progress, live elapsed timer,
///   timestamped execution log, cancel/retry/close actions).
/// - Auto-dismisses after task completion/failure when collapsed (pauses dismissal while user reads expanded logs).
@MainActor
final class ArcaTaskCapsuleOverlay: UIView {

    var onCancelTask: (() -> Void)?
    var onRetryTask: (() -> Void)?
    var onDismissTask: (() -> Void)?

    private let shadowContainer = UIView()
    private let surfaceEffectView = UIVisualEffectView(effect: nil)
    private let rootStack = UIStackView()

    // Collapsed header row (always visible inside capsule)
    private let headerTapButton = UIButton(type: .custom)
    private let headerRow = UIStackView()
    private let statusIndicatorWell = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIconView = UIImageView()
    private let titleLabel = ArcaTheme.label(style: .footnote, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let compactStatusLabel = ArcaTheme.label(style: .caption1, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let elapsedLabel = ArcaTheme.label(style: .caption1, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let chevronIconView = UIImageView()

    // Expanded detail container (hidden when collapsed)
    private let detailStack = UIStackView()
    private let detailSeparator = UIView()
    private let progressRow = UIStackView()
    private let progressStageLabel = ArcaTheme.label(style: .footnote, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let progressPercentLabel = ArcaTheme.label(style: .footnote, weight: .semibold, color: ArcaTheme.accent, lines: 1)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let logWell = UIView()
    private let logTextView = UITextView()
    private let actionRow = UIStackView()
    private let primaryActionButton = UIButton(type: .system)
    private let secondaryActionButton = UIButton(type: .system)

    private var expandedWidthConstraint: NSLayoutConstraint!
    private var collapsedMaxWidthConstraint: NSLayoutConstraint!

    private var snapshot: ArcaTaskSnapshot?
    private var isExpanded = false
    private var isVisible = false

    private var elapsedTimer: Timer?
    private var autoDismissWorkItem: DispatchWorkItem?

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        applySurfaceAppearance()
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
        elapsedTimer?.invalidate()
        autoDismissWorkItem?.cancel()
    }

    // MARK: - Public Update Entry Point

    func render(snapshot newSnapshot: ArcaTaskSnapshot?) {
        let previous = self.snapshot
        self.snapshot = newSnapshot

        guard let snap = newSnapshot else {
            stopTimers()
            hideOverlay(animated: true)
            return
        }

        applySnapshotContent(snap)

        if !isVisible {
            showOverlay(animated: true)
        }

        if snap.phase == .running {
            autoDismissWorkItem?.cancel()
            startElapsedTimer()
        } else {
            elapsedTimer?.invalidate()
            elapsedTimer = nil
            updateElapsedLabel(for: snap)

            if previous?.phase == .running || previous?.id != snap.id {
                scheduleAutoDismissIfCollapsed(for: snap)
            }
        }
    }

    // MARK: - Pass-Through Hit Testing

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let cardPoint = convert(point, to: shadowContainer)
        let expandedHitBounds = isExpanded
            ? shadowContainer.bounds
            : shadowContainer.bounds.insetBy(dx: -6, dy: -6)

        if expandedHitBounds.contains(cardPoint) {
            return super.hitTest(point, with: event) ?? shadowContainer
        }

        // When expanded, tapping outside collapses the detail panel smoothly
        if isExpanded {
            return self
        }
        return nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if isExpanded {
            setExpanded(false, animated: true)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cornerRadius: CGFloat = isExpanded ? 24 : min(shadowContainer.bounds.height / 2, 22)
        shadowContainer.layer.shadowPath = UIBezierPath(
            roundedRect: shadowContainer.bounds,
            cornerRadius: cornerRadius
        ).cgPath

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            // Native UICornerConfiguration owns corners on iOS 26+
        } else {
            surfaceEffectView.layer.cornerRadius = cornerRadius
        }
        #else
        surfaceEffectView.layer.cornerRadius = cornerRadius
        #endif
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applySurfaceAppearance()
    }

    @objc private func handleReduceTransparencyChanged() {
        applySurfaceAppearance()
    }

    // MARK: - Hierarchy Setup

    private func setupHierarchy() {
        backgroundColor = .clear

        shadowContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowContainer.backgroundColor = .clear
        shadowContainer.layer.shadowColor = UIColor.black.cgColor
        shadowContainer.layer.shadowOffset = CGSize(width: 0, height: 6)
        shadowContainer.layer.shadowRadius = 16
        addSubview(shadowContainer)

        surfaceEffectView.translatesAutoresizingMaskIntoConstraints = false
        surfaceEffectView.clipsToBounds = true
        surfaceEffectView.layer.cornerCurve = .continuous
        shadowContainer.addSubview(surfaceEffectView)

        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        surfaceEffectView.contentView.addSubview(rootStack)

        // Header interactive tap layer
        headerTapButton.translatesAutoresizingMaskIntoConstraints = false
        headerTapButton.accessibilityLabel = "展开或收起任务详情"
        headerTapButton.accessibilityIdentifier = "arca.taskCapsule.toggle"
        headerTapButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            ArcaTheme.selectionHaptic()
            self.setExpanded(!self.isExpanded, animated: true)
        }, for: .touchUpInside)

        statusIndicatorWell.translatesAutoresizingMaskIntoConstraints = false
        statusIndicatorWell.isUserInteractionEnabled = false

        spinner.hidesWhenStopped = true
        spinner.color = ArcaTheme.accent
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusIconView.contentMode = .scaleAspectFit
        statusIconView.translatesAutoresizingMaskIntoConstraints = false

        statusIndicatorWell.addSubview(spinner)
        statusIndicatorWell.addSubview(statusIconView)

        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        compactStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        elapsedLabel.font = ArcaTheme.monospacedDigitFont(for: .caption1, weight: .medium)
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        elapsedLabel.isHidden = true

        chevronIconView.contentMode = .scaleAspectFit
        chevronIconView.tintColor = ArcaTheme.tertiaryText
        chevronIconView.setContentHuggingPriority(.required, for: .horizontal)
        chevronIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        chevronIconView.translatesAutoresizingMaskIntoConstraints = false
        updateChevronIcon()

        let headerContainer = UIView()
        headerContainer.translatesAutoresizingMaskIntoConstraints = false

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        headerRow.isUserInteractionEnabled = false
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addArrangedSubview(statusIndicatorWell)
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(compactStatusLabel)
        headerRow.addArrangedSubview(UIView())
        headerRow.addArrangedSubview(elapsedLabel)
        headerRow.addArrangedSubview(chevronIconView)

        headerContainer.addSubview(headerRow)
        headerContainer.addSubview(headerTapButton)
        rootStack.addArrangedSubview(headerContainer)

        // Expanded detail area
        detailStack.axis = .vertical
        detailStack.spacing = 10
        detailStack.isLayoutMarginsRelativeArrangement = true
        detailStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 14, trailing: 14)
        detailStack.isHidden = true

        detailSeparator.backgroundColor = ArcaTheme.separator.withAlphaComponent(0.45)
        detailSeparator.translatesAutoresizingMaskIntoConstraints = false
        detailStack.addArrangedSubview(detailSeparator)

        progressPercentLabel.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .semibold)
        progressPercentLabel.setContentHuggingPriority(.required, for: .horizontal)

        progressRow.axis = .horizontal
        progressRow.alignment = .center
        progressRow.spacing = 8
        progressRow.addArrangedSubview(progressStageLabel)
        progressRow.addArrangedSubview(UIView())
        progressRow.addArrangedSubview(progressPercentLabel)
        detailStack.addArrangedSubview(progressRow)

        progressBar.progressTintColor = ArcaTheme.accent
        progressBar.trackTintColor = ArcaTheme.subtleFill
        progressBar.layer.cornerRadius = 2
        progressBar.clipsToBounds = true
        detailStack.addArrangedSubview(progressBar)

        logWell.backgroundColor = ArcaTheme.subtleFill.withAlphaComponent(0.55)
        logWell.layer.cornerCurve = .continuous
        logWell.layer.cornerRadius = 12
        logWell.clipsToBounds = true
        logWell.translatesAutoresizingMaskIntoConstraints = false

        logTextView.backgroundColor = .clear
        logTextView.isEditable = false
        logTextView.isSelectable = false
        logTextView.showsVerticalScrollIndicator = true
        logTextView.font = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        logTextView.textColor = ArcaTheme.secondaryText
        logTextView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        logTextView.textContainer.lineFragmentPadding = 0
        logTextView.translatesAutoresizingMaskIntoConstraints = false
        logWell.addSubview(logTextView)
        detailStack.addArrangedSubview(logWell)

        primaryActionButton.addAction(UIAction { [weak self] _ in
            self?.handlePrimaryAction()
        }, for: .touchUpInside)
        secondaryActionButton.addAction(UIAction { [weak self] _ in
            self?.handleSecondaryAction()
        }, for: .touchUpInside)

        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = 8
        actionRow.distribution = .fillEqually
        actionRow.addArrangedSubview(secondaryActionButton)
        actionRow.addArrangedSubview(primaryActionButton)
        detailStack.addArrangedSubview(actionRow)

        rootStack.addArrangedSubview(detailStack)

        // Anchored strictly below native Dynamic Island / top safe area
        expandedWidthConstraint = shadowContainer.widthAnchor.constraint(equalTo: safeAreaLayoutGuide.widthAnchor, constant: -32)
        expandedWidthConstraint.priority = .defaultHigh
        expandedWidthConstraint.isActive = false

        collapsedMaxWidthConstraint = shadowContainer.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -40)
        collapsedMaxWidthConstraint.isActive = true

        NSLayoutConstraint.activate([
            shadowContainer.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 4),
            shadowContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            shadowContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 184),
            shadowContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 392),
            shadowContainer.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            shadowContainer.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),

            surfaceEffectView.topAnchor.constraint(equalTo: shadowContainer.topAnchor),
            surfaceEffectView.leadingAnchor.constraint(equalTo: shadowContainer.leadingAnchor),
            surfaceEffectView.trailingAnchor.constraint(equalTo: shadowContainer.trailingAnchor),
            surfaceEffectView.bottomAnchor.constraint(equalTo: shadowContainer.bottomAnchor),

            rootStack.topAnchor.constraint(equalTo: surfaceEffectView.contentView.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: surfaceEffectView.contentView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: surfaceEffectView.contentView.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: surfaceEffectView.contentView.bottomAnchor),

            headerContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            headerRow.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 9),
            headerRow.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -14),
            headerRow.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -9),

            headerTapButton.topAnchor.constraint(equalTo: headerContainer.topAnchor),
            headerTapButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            headerTapButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
            headerTapButton.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),

            statusIndicatorWell.widthAnchor.constraint(equalToConstant: 18),
            statusIndicatorWell.heightAnchor.constraint(equalToConstant: 18),
            spinner.centerXAnchor.constraint(equalTo: statusIndicatorWell.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: statusIndicatorWell.centerYAnchor),
            statusIconView.centerXAnchor.constraint(equalTo: statusIndicatorWell.centerXAnchor),
            statusIconView.centerYAnchor.constraint(equalTo: statusIndicatorWell.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 17),
            statusIconView.heightAnchor.constraint(equalToConstant: 17),

            chevronIconView.widthAnchor.constraint(equalToConstant: 12),
            chevronIconView.heightAnchor.constraint(equalToConstant: 12),

            detailSeparator.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)),
            progressBar.heightAnchor.constraint(equalToConstant: 4),

            logWell.heightAnchor.constraint(equalToConstant: 96),
            logTextView.topAnchor.constraint(equalTo: logWell.topAnchor),
            logTextView.leadingAnchor.constraint(equalTo: logWell.leadingAnchor),
            logTextView.trailingAnchor.constraint(equalTo: logWell.trailingAnchor),
            logTextView.bottomAnchor.constraint(equalTo: logWell.bottomAnchor),
        ])
    }

    // MARK: - Native Glass / Material Surface

    private func applySurfaceAppearance() {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        shadowContainer.layer.shadowOpacity = isDark ? 0.34 : 0.12

        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            surfaceEffectView.effect = glass
            surfaceEffectView.backgroundColor = nil
            surfaceEffectView.layer.borderWidth = 0
            surfaceEffectView.cornerConfiguration = isExpanded
                ? .uniformCorners(radius: .fixed(24))
                : .capsule()
            return
        }
        #endif

        if !reduceTransparency {
            surfaceEffectView.effect = UIBlurEffect(style: .systemChromeMaterial)
            surfaceEffectView.backgroundColor = nil
        } else {
            surfaceEffectView.effect = nil
            surfaceEffectView.backgroundColor = UIColor.secondarySystemBackground
        }
        surfaceEffectView.layer.borderWidth = 1.0 / scale
        surfaceEffectView.layer.borderColor = ArcaTheme.separator.withAlphaComponent(0.38).resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    // MARK: - Content Binding

    private func applySnapshotContent(_ snap: ArcaTaskSnapshot) {
        titleLabel.text = snap.title
        compactStatusLabel.text = snap.statusText
        compactStatusLabel.isHidden = isExpanded

        switch snap.phase {
        case .running:
            statusIconView.isHidden = true
            spinner.startAnimating()
        case .succeeded:
            spinner.stopAnimating()
            statusIconView.isHidden = false
            statusIconView.image = UIImage(systemName: "checkmark.circle.fill")
            statusIconView.tintColor = ArcaTheme.successStatus
        case .failed:
            spinner.stopAnimating()
            statusIconView.isHidden = false
            statusIconView.image = UIImage(systemName: "exclamationmark.circle.fill")
            statusIconView.tintColor = ArcaTheme.errorStatus
        case .cancelled:
            spinner.stopAnimating()
            statusIconView.isHidden = false
            statusIconView.image = UIImage(systemName: "minus.circle.fill")
            statusIconView.tintColor = ArcaTheme.secondaryText
        }

        progressStageLabel.text = snap.statusText
        if let progress = snap.progress {
            let clamped = min(max(progress, 0.0), 1.0)
            progressBar.isHidden = false
            progressBar.setProgress(Float(clamped), animated: !UIAccessibility.isReduceMotionEnabled)
            progressPercentLabel.isHidden = false
            progressPercentLabel.text = "\(Int(round(clamped * 100)))%"
        } else {
            progressBar.isHidden = true
            progressPercentLabel.isHidden = true
        }

        if snap.logs.isEmpty {
            logTextView.text = "暂无执行日志"
        } else {
            let formatted = snap.logs.map { entry in
                "[\(Self.logTimeFormatter.string(from: entry.timestamp))] \(entry.message)"
            }.joined(separator: "\n")
            logTextView.text = formatted
            let endRange = NSRange(location: max(formatted.utf16.count - 1, 0), length: 1)
            logTextView.scrollRangeToVisible(endRange)
        }

        updateElapsedLabel(for: snap)
        configureActionButtons(for: snap)
    }

    private func configureActionButtons(for snap: ArcaTaskSnapshot) {
        switch snap.phase {
        case .running:
            secondaryActionButton.isHidden = !snap.canCancel
            applyButton(secondaryActionButton, title: "取消任务", fg: ArcaTheme.errorStatus, bg: ArcaTheme.errorTintFill)
            primaryActionButton.isHidden = false
            applyButton(primaryActionButton, title: "收起", fg: ArcaTheme.accent, bg: ArcaTheme.accentTintFill)

        case .failed, .cancelled:
            secondaryActionButton.isHidden = false
            applyButton(secondaryActionButton, title: "关闭", fg: ArcaTheme.secondaryText, bg: ArcaTheme.subtleFill)
            primaryActionButton.isHidden = !snap.canRetry
            applyButton(primaryActionButton, title: "重试", fg: .white, bg: ArcaTheme.accent)

        case .succeeded:
            secondaryActionButton.isHidden = true
            primaryActionButton.isHidden = false
            applyButton(primaryActionButton, title: "关闭", fg: ArcaTheme.accent, bg: ArcaTheme.accentTintFill)
        }
    }

    private func applyButton(_ button: UIButton, title: String, fg: UIColor, bg: UIColor) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = fg
        cfg.baseBackgroundColor = bg
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .footnote, weight: .semibold)
            return out
        }
        button.configuration = cfg
    }

    private func handlePrimaryAction() {
        guard let snap = snapshot else { return }
        ArcaTheme.selectionHaptic()
        switch snap.phase {
        case .running:
            setExpanded(false, animated: true)
        case .failed, .cancelled:
            if snap.canRetry {
                onRetryTask?()
            } else {
                onDismissTask?()
            }
        case .succeeded:
            onDismissTask?()
        }
    }

    private func handleSecondaryAction() {
        guard let snap = snapshot else { return }
        ArcaTheme.lightImpactHaptic()
        switch snap.phase {
        case .running:
            if snap.canCancel {
                onCancelTask?()
            }
        case .failed, .cancelled, .succeeded:
            onDismissTask?()
        }
    }

    // MARK: - Animations & Lifecycle

    private func setInitialHiddenState() {
        isHidden = true
        alpha = 0
        isVisible = false
        shadowContainer.transform = CGAffineTransform(translationX: 0, y: -12).scaledBy(x: 0.88, y: 0.88)
    }

    private func showOverlay(animated: Bool) {
        isVisible = true
        isHidden = false
        let apply = {
            self.alpha = 1
            self.shadowContainer.transform = .identity
        }
        performMotion(animated: animated, changes: apply)
    }

    private func hideOverlay(animated: Bool) {
        guard isVisible else { return }
        isVisible = false
        isExpanded = false
        detailStack.isHidden = true
        elapsedLabel.isHidden = true
        expandedWidthConstraint.isActive = false
        collapsedMaxWidthConstraint.isActive = true
        updateChevronIcon()
        applySurfaceAppearance()

        let apply = {
            self.alpha = 0
            self.shadowContainer.transform = CGAffineTransform(translationX: 0, y: -12).scaledBy(x: 0.88, y: 0.88)
        }
        performMotion(animated: animated, changes: apply) {
            if !self.isVisible {
                self.isHidden = true
            }
        }
    }

    private func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        updateChevronIcon()

        if expanded {
            autoDismissWorkItem?.cancel()
        } else if let snap = snapshot, snap.phase != .running {
            scheduleAutoDismissIfCollapsed(for: snap)
        }

        let apply = {
            self.compactStatusLabel.isHidden = expanded
            self.elapsedLabel.isHidden = !expanded
            self.detailStack.isHidden = !expanded
            self.expandedWidthConstraint.isActive = expanded
            self.collapsedMaxWidthConstraint.isActive = !expanded
            self.applySurfaceAppearance()
            self.layoutIfNeeded()
        }
        performMotion(animated: animated, changes: apply)
    }

    private func updateChevronIcon() {
        let name = isExpanded ? "chevron.up" : "chevron.down"
        let cfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        chevronIconView.image = UIImage(systemName: name, withConfiguration: cfg)
    }

    private func performMotion(animated: Bool, changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if !animated || UIAccessibility.isReduceMotionEnabled {
            changes()
            completion?()
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.36, bounce: 0.16, animations: changes) { _ in
                completion?()
            }
        } else {
            UIView.animate(
                withDuration: 0.32,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0,
                animations: changes
            ) { _ in
                completion?()
            }
        }
    }

    // MARK: - Elapsed Time & Auto-Dismiss

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let snap = self.snapshot else { return }
                self.updateElapsedLabel(for: snap)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
        if let snap = snapshot {
            updateElapsedLabel(for: snap)
        }
    }

    private func updateElapsedLabel(for snap: ArcaTaskSnapshot) {
        let end = snap.endedAt ?? Date()
        let secs = max(0, Int(end.timeIntervalSince(snap.startedAt)))
        elapsedLabel.text = String(format: "%02d:%02d", secs / 60, secs % 60)
    }

    private func scheduleAutoDismissIfCollapsed(for snap: ArcaTaskSnapshot) {
        autoDismissWorkItem?.cancel()
        guard !isExpanded else { return }
        let delay: TimeInterval = (snap.phase == .failed) ? 3.2 : 2.0
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isExpanded, self.snapshot?.id == snap.id else { return }
            self.onDismissTask?()
        }
        autoDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func stopTimers() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil
    }
}
