import UIKit

/// Arca expandable Graphite Liquid Glass status capsule anchored directly beneath iPhone's Dynamic Island.
/// - Collapsed: plush 42pt pill strictly tight-fitted to text width (zero wasted blank width).
/// - Gesture arbitration (strict conflict-free):
///   • `tap.require(toFail: pan)` + `pan.cancelsTouchesInView = true` ensures swiping up NEVER accidentally triggers tap-expand!
///   • Swipe up on collapsed pill -> immediately dismisses capsule & restores top Refresh/Add buttons.
///   • Swipe down (or clean tap) on collapsed pill -> smoothly pulls out detailed expanded panel.
///   • Swipe up (or tap outside) on expanded panel -> collapses back to pill.
/// - Expanded detail card: title, live elapsed timer, stage summary badge, Glacier Blue progress bar + %,
///   scrollable timestamped monospace log container, action buttons, and bottom grabber hint.
@MainActor
final class ArcaTaskCapsuleOverlay: UIView, UIGestureRecognizerDelegate {

    var onCancelTask: (() -> Void)?
    var onCancelSubTask: ((String) -> Void)?
    var onRetryTask: (() -> Void)?
    var onAutoDismiss: ((String) -> Void)?
    var onUserDismiss: (() -> Void)?

    private let surfaceEffectView = UIVisualEffectView(effect: nil)
    private let rootStack = UIStackView()

    // Header row
    private let headerContainer = UIView()
    private let headerRow = UIStackView()
    private let indicatorSlot = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIcon = UIImageView()
    private let headerTextLabel = ArcaTheme.label(style: .subheadline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let headerSpacer = UIView()
    private let elapsedLabel = ArcaTheme.label(style: .caption1, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let chevronView = UIImageView()

    // Expanded detail area (strictly detached while collapsed!)
    private let detailStack = UIStackView()
    private let separatorLine = UIView()
    private let stageHeaderRow = UIStackView()
    private let stageSummaryLabel = ArcaTheme.label(style: .footnote, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let progressPercentLabel = ArcaTheme.label(style: .footnote, weight: .semibold, color: ArcaTheme.accent, lines: 1)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let subTasksStack = UIStackView()
    private let logWell = UIView()
    private let logTextView = UITextView()
    private let actionRow = UIStackView()
    private let secondaryActionButton = UIButton(type: .system)
    private let primaryActionButton = UIButton(type: .system)
    private let grabberView = UIView()

    private var panGesture: UIPanGestureRecognizer!
    private var tapGesture: UITapGestureRecognizer!

    private var expandedWidthConstraint: NSLayoutConstraint!
    private var collapsedMaxWidthConstraint: NSLayoutConstraint!

    private var currentModel: ArcaStatusCapsuleModel?
    private var selectedLogFilterSource: String?
    private var isVisible = false
    private var isExpanded = false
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
        applySurface()
        setInitialHiddenState()

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applySurface()
            }
        }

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

    // MARK: - Public Rendering

    func render(model: ArcaStatusCapsuleModel?) {
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil
        currentModel = model

        guard let model else {
            stopTimers()
            hideCapsule(animated: true)
            return
        }

        applyModel(model)

        if !isVisible {
            showCapsule(animated: true)
        }

        if model.isLoading {
            startElapsedTimer()
        } else {
            elapsedTimer?.invalidate()
            elapsedTimer = nil
            updateElapsedText(for: model)
            scheduleAutoDismissIfCollapsed(for: model)
        }
    }

    // MARK: - Pass-Through Hit Testing

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let local = convert(point, to: surfaceEffectView)
        let hitBounds = isExpanded
            ? surfaceEffectView.bounds
            : surfaceEffectView.bounds.insetBy(dx: -8, dy: -6)

        if hitBounds.contains(local) {
            return super.hitTest(point, with: event) ?? surfaceEffectView
        }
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
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            return
        }
        #endif
        surfaceEffectView.layer.cornerRadius = isExpanded ? 22 : min(surfaceEffectView.bounds.height / 2, 22)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applySurface()
    }

    @objc private func handleReduceTransparencyChanged() {
        applySurface()
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Never intercept taps on the action buttons, sub-task rows, or scrolling inside the log text view
        if touch.view is UIControl { return false }
        if let v = touch.view, v.isDescendant(of: logWell) { return false }
        if let v = touch.view, v.isDescendant(of: subTasksStack) { return false }
        if gestureRecognizer === tapGesture, let v = touch.view, v.isDescendant(of: detailStack) {
            return false
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            let velocity = panGesture.velocity(in: self)
            return abs(velocity.y) >= abs(velocity.x)
        }
        return true
    }

    // MARK: - Hierarchy Setup

    private func setupHierarchy() {
        backgroundColor = .clear

        surfaceEffectView.translatesAutoresizingMaskIntoConstraints = false
        surfaceEffectView.layer.cornerCurve = .continuous
        addSubview(surfaceEffectView)

        // Strict conflict-free gesture arbitration: pan cancels touches & tap requires pan to fail!
        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePanGesture(_:)))
        panGesture.cancelsTouchesInView = true
        panGesture.delegate = self
        surfaceEffectView.addGestureRecognizer(panGesture)

        tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleHeaderTap))
        tapGesture.require(toFail: panGesture)
        tapGesture.delegate = self
        surfaceEffectView.addGestureRecognizer(tapGesture)

        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        surfaceEffectView.contentView.addSubview(rootStack)

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.accessibilityLabel = L("Expand or collapse status details")
        headerContainer.accessibilityIdentifier = "arca.statusCapsule.toggle"

        indicatorSlot.translatesAutoresizingMaskIntoConstraints = false
        indicatorSlot.isUserInteractionEnabled = false

        spinner.hidesWhenStopped = true
        spinner.color = ArcaTheme.accent
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusIcon.contentMode = .scaleAspectFit
        statusIcon.translatesAutoresizingMaskIntoConstraints = false

        indicatorSlot.addSubview(spinner)
        indicatorSlot.addSubview(statusIcon)

        headerTextLabel.lineBreakMode = .byTruncatingTail
        headerTextLabel.setContentHuggingPriority(.required, for: .horizontal)
        headerTextLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        elapsedLabel.font = ArcaTheme.monospacedDigitFont(for: .caption1, weight: .medium)
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        chevronView.contentMode = .scaleAspectFit
        chevronView.tintColor = ArcaTheme.secondaryText
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        updateChevron()

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 7
        headerRow.isUserInteractionEnabled = false
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addArrangedSubview(indicatorSlot)
        headerRow.addArrangedSubview(headerTextLabel)
        headerRow.addArrangedSubview(chevronView)

        headerContainer.addSubview(headerRow)
        rootStack.addArrangedSubview(headerContainer)

        // Expanded Detail Stack (detached while collapsed!)
        detailStack.axis = .vertical
        detailStack.spacing = 10
        detailStack.isLayoutMarginsRelativeArrangement = true
        detailStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 10, trailing: 14)

        separatorLine.backgroundColor = ArcaTheme.separator
        separatorLine.translatesAutoresizingMaskIntoConstraints = false
        detailStack.addArrangedSubview(separatorLine)

        progressPercentLabel.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .semibold)
        progressPercentLabel.setContentHuggingPriority(.required, for: .horizontal)

        stageHeaderRow.axis = .horizontal
        stageHeaderRow.alignment = .center
        stageHeaderRow.spacing = 8
        stageHeaderRow.addArrangedSubview(stageSummaryLabel)
        stageHeaderRow.addArrangedSubview(UIView())
        stageHeaderRow.addArrangedSubview(progressPercentLabel)
        detailStack.addArrangedSubview(stageHeaderRow)

        progressBar.progressTintColor = ArcaTheme.accent
        progressBar.trackTintColor = ArcaTheme.subtleFill
        progressBar.layer.cornerRadius = 2
        progressBar.clipsToBounds = true
        detailStack.addArrangedSubview(progressBar)

        // Concurrent sub-tasks list (visible only when >= 2 parallel tasks are tracked)
        subTasksStack.axis = .vertical
        subTasksStack.spacing = 6
        subTasksStack.isHidden = true
        detailStack.addArrangedSubview(subTasksStack)

        // Recessed timestamped execution log viewer
        logWell.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? ArcaTheme.colorFromHex(0x0B0E12).withAlphaComponent(0.68)
                : ArcaTheme.subtleFill
        }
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

        secondaryActionButton.addAction(UIAction { [weak self] _ in
            self?.handleSecondaryAction()
        }, for: .touchUpInside)
        primaryActionButton.addAction(UIAction { [weak self] _ in
            self?.handlePrimaryAction()
        }, for: .touchUpInside)

        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = 8
        actionRow.distribution = .fillEqually
        actionRow.addArrangedSubview(secondaryActionButton)
        actionRow.addArrangedSubview(primaryActionButton)
        detailStack.addArrangedSubview(actionRow)

        // Subtle drag handle at bottom of expanded panel
        grabberView.backgroundColor = ArcaTheme.secondaryText.withAlphaComponent(0.35)
        grabberView.layer.cornerRadius = 2
        grabberView.translatesAutoresizingMaskIntoConstraints = false
        let grabberContainer = UIView()
        grabberContainer.translatesAutoresizingMaskIntoConstraints = false
        grabberContainer.addSubview(grabberView)
        detailStack.addArrangedSubview(grabberContainer)
        detailStack.setCustomSpacing(8, after: actionRow)

        expandedWidthConstraint = surfaceEffectView.widthAnchor.constraint(equalTo: safeAreaLayoutGuide.widthAnchor, constant: -32)
        expandedWidthConstraint.priority = .defaultHigh
        expandedWidthConstraint.isActive = false

        collapsedMaxWidthConstraint = surfaceEffectView.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -48)
        collapsedMaxWidthConstraint.isActive = true

        NSLayoutConstraint.activate([
            surfaceEffectView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 4),
            surfaceEffectView.centerXAnchor.constraint(equalTo: centerXAnchor),
            surfaceEffectView.widthAnchor.constraint(lessThanOrEqualToConstant: 384),
            surfaceEffectView.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            surfaceEffectView.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),

            rootStack.topAnchor.constraint(equalTo: surfaceEffectView.contentView.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: surfaceEffectView.contentView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: surfaceEffectView.contentView.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: surfaceEffectView.contentView.bottomAnchor),

            headerContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 42),
            headerRow.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 10),
            headerRow.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -13),
            headerRow.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -10),

            indicatorSlot.widthAnchor.constraint(equalToConstant: 17),
            indicatorSlot.heightAnchor.constraint(equalToConstant: 17),
            spinner.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIcon.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            statusIcon.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIcon.widthAnchor.constraint(equalToConstant: 16),
            statusIcon.heightAnchor.constraint(equalToConstant: 16),

            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            separatorLine.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)),
            progressBar.heightAnchor.constraint(equalToConstant: 3.5),

            logWell.heightAnchor.constraint(equalToConstant: 100),
            logTextView.topAnchor.constraint(equalTo: logWell.topAnchor),
            logTextView.leadingAnchor.constraint(equalTo: logWell.leadingAnchor),
            logTextView.trailingAnchor.constraint(equalTo: logWell.trailingAnchor),
            logTextView.bottomAnchor.constraint(equalTo: logWell.bottomAnchor),

            grabberContainer.heightAnchor.constraint(equalToConstant: 6),
            grabberView.centerXAnchor.constraint(equalTo: grabberContainer.centerXAnchor),
            grabberView.centerYAnchor.constraint(equalTo: grabberContainer.centerYAnchor),
            grabberView.widthAnchor.constraint(equalToConstant: 34),
            grabberView.heightAnchor.constraint(equalToConstant: 4),
        ])
    }

    // MARK: - Gestures (Conflict-Free Tap + Swipe Up/Down)

    @objc private func handleHeaderTap() {
        ArcaTheme.lightImpactHaptic()
        setExpanded(!isExpanded, animated: true)
    }

    @objc private func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        let velocity = gesture.velocity(in: self)

        switch gesture.state {
        case .began:
            autoDismissWorkItem?.cancel()

        case .changed:
            let dy = translation.y
            if !isExpanded {
                if dy < 0 {
                    let clamped = max(dy, -46)
                    surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: clamped * 0.78)
                    alpha = max(0.25, 1.0 + clamped / 54.0)
                } else {
                    let damped = min(dy * 0.38, 22)
                    surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: damped)
                }
            } else {
                if dy < 0 {
                    let damped = max(dy * 0.45, -36)
                    surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: damped)
                } else {
                    let damped = min(dy * 0.16, 12)
                    surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: damped)
                }
            }

        case .ended, .cancelled:
            let dy = translation.y
            let vy = velocity.y

            if !isExpanded {
                // Upward swipe -> dismiss (never expands!)
                if dy < -12 || vy < -180 {
                    ArcaTheme.lightImpactHaptic()
                    onUserDismiss?()
                    return
                }
                // Downward swipe -> pull out detail panel
                if dy > 16 || vy > 200 {
                    ArcaTheme.lightImpactHaptic()
                    animate(animated: true) {
                        self.surfaceEffectView.transform = .identity
                        self.alpha = 1
                    }
                    setExpanded(true, animated: true)
                    return
                }
                // Snap back without toggling expansion
                animate(animated: true) {
                    self.surfaceEffectView.transform = .identity
                    self.alpha = 1
                }
                if let model = currentModel, !model.isLoading {
                    scheduleAutoDismissIfCollapsed(for: model)
                }
            } else {
                // Upward swipe on expanded card -> collapse back to pill
                if dy < -20 || vy < -240 {
                    ArcaTheme.lightImpactHaptic()
                    animate(animated: true) {
                        self.surfaceEffectView.transform = .identity
                    }
                    setExpanded(false, animated: true)
                    return
                }
                animate(animated: true) {
                    self.surfaceEffectView.transform = .identity
                }
            }

        default:
            break
        }
    }

    private func applySurface() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            glass.tintColor = ArcaTheme.capsuleGlassTint
            surfaceEffectView.effect = glass
            surfaceEffectView.backgroundColor = nil
            surfaceEffectView.clipsToBounds = false
            surfaceEffectView.layer.borderWidth = 0
            updateCornerShape()
            return
        }
        #endif

        surfaceEffectView.effect = nil
        surfaceEffectView.clipsToBounds = true
        surfaceEffectView.backgroundColor = ArcaTheme.surfaceBackground
        surfaceEffectView.layer.borderWidth = 1.0 / scale
        surfaceEffectView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    private func updateCornerShape() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            surfaceEffectView.cornerConfiguration = isExpanded
                ? .uniformCorners(radius: .fixed(22))
                : .capsule()
            return
        }
        #endif
        setNeedsLayout()
    }

    // MARK: - Model Binding

    private func applyModel(_ model: ArcaStatusCapsuleModel) {
        headerTextLabel.text = isExpanded ? model.title : model.message
        stageSummaryLabel.text = model.stageSummary
        accessibilityLabel = model.message

        if model.isLoading {
            statusIcon.isHidden = true
            spinner.color = ArcaTheme.accent
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
            statusIcon.isHidden = false
            let symCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            switch model.tone {
            case .active:
                statusIcon.image = UIImage(systemName: "circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.accent
            case .success:
                statusIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.successStatus
            case .error:
                statusIcon.image = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: symCfg)
                statusIcon.tintColor = ArcaTheme.errorStatus
            }
        }

        if let progress = model.progress {
            let clamped = min(max(progress, 0.0), 1.0)
            progressBar.isHidden = false
            progressBar.setProgress(Float(clamped), animated: !UIAccessibility.isReduceMotionEnabled)
            progressPercentLabel.isHidden = false
            progressPercentLabel.text = "\(Int(round(clamped * 100)))%"
        } else {
            progressBar.isHidden = true
            progressPercentLabel.isHidden = true
        }

        if let filter = selectedLogFilterSource,
           !model.subTasks.contains(where: { $0.title == filter }) {
            selectedLogFilterSource = nil
        }
        renderSubTasks(model.subTasks)
        renderLogs(model.logs)

        configureActionButtons(for: model)
        updateElapsedText(for: model)
    }

    private func renderSubTasks(_ subTasks: [ArcaCapsuleTaskItem]) {
        for view in subTasksStack.arrangedSubviews {
            subTasksStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard subTasks.count > 1 else {
            subTasksStack.isHidden = true
            return
        }
        subTasksStack.isHidden = false

        for item in subTasks {
            let isSelected = (selectedLogFilterSource == item.title)
            let row = ArcaCapsuleSubTaskRowView(
                item: item,
                isSelected: isSelected,
                onSelect: { [weak self] in
                    guard let self else { return }
                    ArcaTheme.selectionHaptic()
                    self.selectedLogFilterSource = (self.selectedLogFilterSource == item.title) ? nil : item.title
                    if let m = self.currentModel {
                        self.renderSubTasks(m.subTasks)
                        self.renderLogs(m.logs)
                    }
                },
                onCancel: item.canCancel ? { [weak self] in
                    ArcaTheme.lightImpactHaptic()
                    self?.onCancelSubTask?(item.id)
                } : nil
            )
            subTasksStack.addArrangedSubview(row)
        }
    }

    private func renderLogs(_ logs: [ArcaTaskLogEntry]) {
        let filtered: [ArcaTaskLogEntry]
        if let filter = selectedLogFilterSource {
            filtered = logs.filter { $0.source == filter || $0.source == nil }
        } else {
            filtered = logs
        }

        if filtered.isEmpty {
            logTextView.text = L("No activity logs yet")
        } else {
            let formatted = filtered.map { entry in
                let ts = Self.logTimeFormatter.string(from: entry.timestamp)
                if let src = entry.source, !src.isEmpty {
                    return "[\(ts)] [\(src)] \(entry.message)"
                }
                return "[\(ts)] \(entry.message)"
            }.joined(separator: "\n")
            logTextView.text = formatted
            let endRange = NSRange(location: max(formatted.utf16.count - 1, 0), length: 1)
            logTextView.scrollRangeToVisible(endRange)
        }
    }

    private func configureActionButtons(for model: ArcaStatusCapsuleModel) {
        if model.isLoading {
            secondaryActionButton.isHidden = !model.canCancel
            let cancelLabel = model.subTasks.count > 1 ? L("Cancel All") : L("Cancel")
            applyActionButton(secondaryActionButton, title: cancelLabel, fg: ArcaTheme.errorStatus, bg: ArcaTheme.errorStatus.withAlphaComponent(0.14))
            primaryActionButton.isHidden = false
            applyActionButton(primaryActionButton, title: L("Collapse"), fg: ArcaTheme.accent, bg: ArcaTheme.accentTintFill)
        } else if model.tone == .error {
            secondaryActionButton.isHidden = false
            applyActionButton(secondaryActionButton, title: L("Collapse"), fg: ArcaTheme.secondaryText, bg: ArcaTheme.subtleFill)
            primaryActionButton.isHidden = !model.canRetry
            applyActionButton(primaryActionButton, title: L("Retry"), fg: ArcaTheme.accent, bg: ArcaTheme.accentTintFill)
        } else {
            secondaryActionButton.isHidden = true
            primaryActionButton.isHidden = false
            applyActionButton(primaryActionButton, title: L("Close"), fg: ArcaTheme.accent, bg: ArcaTheme.accentTintFill)
        }
    }

    private func applyActionButton(_ button: UIButton, title: String, fg: UIColor, bg: UIColor) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = fg
        cfg.baseBackgroundColor = bg
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .footnote, weight: .semibold)
            return out
        }
        button.configuration = cfg
    }

    private func handlePrimaryAction() {
        guard let model = currentModel else { return }
        ArcaTheme.lightImpactHaptic()
        if model.isLoading {
            setExpanded(false, animated: true)
        } else if model.tone == .error && model.canRetry {
            onRetryTask?()
        } else {
            onUserDismiss?()
        }
    }

    private func handleSecondaryAction() {
        guard let model = currentModel else { return }
        ArcaTheme.lightImpactHaptic()
        if model.isLoading && model.canCancel {
            onCancelTask?()
        } else {
            setExpanded(false, animated: true)
        }
    }

    // MARK: - Animations & Lifecycle

    private func setInitialHiddenState() {
        isHidden = true
        alpha = 0
        isVisible = false
        surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: -10).scaledBy(x: 0.90, y: 0.90)
    }

    private func showCapsule(animated: Bool) {
        isVisible = true
        isHidden = false
        animate(animated: animated) {
            self.alpha = 1
            self.surfaceEffectView.transform = .identity
        }
    }

    private func hideCapsule(animated: Bool) {
        guard isVisible else { return }
        isVisible = false
        if isExpanded {
            isExpanded = false
            detachExpandedViews()
            expandedWidthConstraint.isActive = false
            collapsedMaxWidthConstraint.isActive = true
            updateChevron()
            applySurface()
        }

        animate(animated: animated, changes: {
            self.alpha = 0
            self.surfaceEffectView.transform = CGAffineTransform(translationX: 0, y: -14).scaledBy(x: 0.90, y: 0.90)
        }) {
            if !self.isVisible {
                self.isHidden = true
                self.surfaceEffectView.transform = .identity
            }
        }
    }

    private func attachExpandedViews() {
        if headerSpacer.superview == nil {
            headerRow.insertArrangedSubview(headerSpacer, at: 2)
        }
        if elapsedLabel.superview == nil {
            headerRow.insertArrangedSubview(elapsedLabel, at: 3)
        }
        if detailStack.superview == nil {
            rootStack.addArrangedSubview(detailStack)
        }
    }

    private func detachExpandedViews() {
        headerRow.removeArrangedSubview(headerSpacer)
        headerSpacer.removeFromSuperview()
        headerRow.removeArrangedSubview(elapsedLabel)
        elapsedLabel.removeFromSuperview()
        rootStack.removeArrangedSubview(detailStack)
        detailStack.removeFromSuperview()
    }

    private func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        updateChevron()

        if expanded {
            autoDismissWorkItem?.cancel()
        } else if let model = currentModel, !model.isLoading {
            scheduleAutoDismissIfCollapsed(for: model)
        }

        animate(animated: animated) {
            if expanded {
                self.attachExpandedViews()
            } else {
                self.detachExpandedViews()
            }
            if let model = self.currentModel {
                self.headerTextLabel.text = expanded ? model.title : model.message
            }
            self.expandedWidthConstraint.isActive = expanded
            self.collapsedMaxWidthConstraint.isActive = !expanded
            self.updateCornerShape()
            self.layoutIfNeeded()
        }
    }

    private func updateChevron() {
        let name = isExpanded ? "chevron.up" : "chevron.down"
        let cfg = UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        chevronView.image = UIImage(systemName: name, withConfiguration: cfg)
    }

    private func animate(animated: Bool, changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if !animated || UIAccessibility.isReduceMotionEnabled {
            changes()
            completion?()
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.34, bounce: 0.14, animations: changes) { _ in
                completion?()
            }
        } else {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, animations: changes) { _ in
                completion?()
            }
        }
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let model = self.currentModel else { return }
                self.updateElapsedText(for: model)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
        if let model = currentModel {
            updateElapsedText(for: model)
        }
    }

    private func updateElapsedText(for model: ArcaStatusCapsuleModel) {
        let end = model.endedAt ?? Date()
        let secs = max(0, Int(end.timeIntervalSince(model.startedAt)))
        elapsedLabel.text = String(format: "%02d:%02d", secs / 60, secs % 60)
    }

    private func scheduleAutoDismissIfCollapsed(for model: ArcaStatusCapsuleModel) {
        autoDismissWorkItem?.cancel()
        guard !isExpanded, let delay = model.autoDismissAfter else { return }
        let targetID = model.id
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isExpanded else { return }
            self.onAutoDismiss?(targetID)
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

// MARK: - Concurrent Sub-Task Row View

@MainActor
private final class ArcaCapsuleSubTaskRowView: UIControl {
    private let onSelectAction: () -> Void
    private let onCancelAction: (() -> Void)?

    init(
        item: ArcaCapsuleTaskItem,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onCancel: (() -> Void)?
    ) {
        self.onSelectAction = onSelect
        self.onCancelAction = onCancel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerCurve = .continuous
        layer.cornerRadius = 10
        backgroundColor = isSelected
            ? ArcaTheme.accent.withAlphaComponent(0.16)
            : ArcaTheme.subtleFill.withAlphaComponent(0.65)
        layer.borderWidth = isSelected ? 1.0 : 0
        layer.borderColor = isSelected ? ArcaTheme.accent.withAlphaComponent(0.45).cgColor : nil

        addTarget(self, action: #selector(handleRowTap), for: .touchUpInside)

        let iconContainer = UIView()
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.isUserInteractionEnabled = false

        if item.isLoading {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = ArcaTheme.accent
            spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            ])
        } else {
            let icon = UIImageView()
            let symCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            switch item.tone {
            case .success:
                icon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symCfg)
                icon.tintColor = ArcaTheme.successStatus
            case .error:
                icon.image = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: symCfg)
                icon.tintColor = ArcaTheme.errorStatus
            case .active:
                icon.image = UIImage(systemName: "circle.fill", withConfiguration: symCfg)
                icon.tintColor = ArcaTheme.accent
            }
            icon.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            ])
        }

        let nameLabel = ArcaTheme.label(item.title, style: .footnote, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
        nameLabel.isUserInteractionEnabled = false
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)

        let statusLabel = ArcaTheme.label(item.statusText, style: .caption1, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
        statusLabel.isUserInteractionEnabled = false
        statusLabel.lineBreakMode = .byTruncatingTail

        let topRow = UIStackView(arrangedSubviews: [iconContainer, nameLabel, statusLabel, UIView()])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 6
        topRow.isUserInteractionEnabled = false

        if let onCancel {
            let cancelBtn = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
            cfg.baseForegroundColor = ArcaTheme.secondaryText
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 2)
            cancelBtn.configuration = cfg
            cancelBtn.addAction(UIAction { _ in onCancel() }, for: .touchUpInside)
            cancelBtn.accessibilityLabel = L("Cancel %@", item.title)
            topRow.addArrangedSubview(cancelBtn)
            topRow.isUserInteractionEnabled = true
        }

        let vStack = UIStackView(arrangedSubviews: [topRow])
        vStack.axis = .vertical
        vStack.spacing = 5
        vStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(vStack)

        if let p = item.progress, item.isLoading {
            let bar = UIProgressView(progressViewStyle: .default)
            bar.progress = Float(min(max(p, 0), 1))
            bar.progressTintColor = ArcaTheme.accent
            bar.trackTintColor = ArcaTheme.subtleFill
            bar.layer.cornerRadius = 1.25
            bar.clipsToBounds = true
            bar.isUserInteractionEnabled = false
            bar.heightAnchor.constraint(equalToConstant: 2.5).isActive = true
            vStack.addArrangedSubview(bar)
        }

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 15),
            iconContainer.heightAnchor.constraint(equalToConstant: 15),
            vStack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            vStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            vStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            vStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    @objc private func handleRowTap() {
        onSelectAction()
    }
}
