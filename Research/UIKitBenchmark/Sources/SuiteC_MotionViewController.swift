import UIKit

/// Suite C: Native Motion, Transitions, Gestures & Scroll Behavior Benchmark
/// Demonstrates:
/// - Native transitions (iOS 18+ .zoom transition with iOS 16–17 fallback + UISheetPresentationController detents)
/// - Interruptible UIViewPropertyAnimator driven by 1:1 UIPanGestureRecognizer scrubbing & spring continuation
/// - UIScrollView horizontal card carousel with scrollViewWillEndDragging deceleration projection
/// - Dynamic expandable component state with haptics & UIAccessibility.isReduceMotionEnabled fallback
final class SuiteCMotionViewController: UIViewController {

    private let mainScrollView = UIScrollView()
    private let contentStack = UIStackView()

    // Interactive PropertyAnimator card
    private let scrubTrack = UIView()
    private let scrubKnob = UIView()
    private let scrubStatusLabel = BenchmarkStyle.makeLabel(text: "Animator progress: 0%", style: .footnote, color: .secondaryLabel)
    private var scrubAnimator: UIViewPropertyAnimator?
    private var knobLeadingConstraint: NSLayoutConstraint!
    private var animatorTargetEnd = true
    private var progressAtPanStart: CGFloat = 0

    // Zoom / Sheet transition source card
    private let zoomSourceCard = BenchmarkStyle.makeContentCard()

    // Dynamic state expandable card
    private let expandableCard = BenchmarkStyle.makeContentCard()
    private let expandableDetailLabel = BenchmarkStyle.makeLabel(
        text: "Expanded state verifies smooth Auto Layout height transitions, symbol rotation, and Reduce Motion cross-dissolve degradation.",
        style: .subheadline,
        color: .secondaryLabel
    )
    private let chevronView = UIImageView(image: UIImage(systemName: "chevron.down"))
    private var isCardExpanded = false

    // Horizontal paging/deceleration scroll view
    private let carouselScrollView = UIScrollView()
    private let carouselStatusLabel = BenchmarkStyle.makeLabel(text: "Carousel page: 1 / 4", style: .footnote, color: .secondaryLabel)
    private let cardStepWidth: CGFloat = 232 // 220 width + 12 spacing

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Motion"
        view.backgroundColor = .systemGroupedBackground

        configureMainLayout()
        configureTransitionSection()
        configurePropertyAnimatorSection()
        configureCarouselSection()
        configureExpandableStateSection()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        scrubAnimator?.stopAnimation(true)
        scrubAnimator = nil
    }

    private func configureMainLayout() {
        mainScrollView.translatesAutoresizingMaskIntoConstraints = false
        mainScrollView.alwaysBounceVertical = true
        view.addSubview(mainScrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 28, trailing: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        mainScrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            mainScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            mainScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mainScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mainScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: mainScrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: mainScrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: mainScrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: mainScrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: mainScrollView.frameLayoutGuide.widthAnchor),
        ])
    }

    // MARK: 1. Native Transitions (Zoom + Sheet Detents)

    private func configureTransitionSection() {
        let title = BenchmarkStyle.makeLabel(text: "Native Transitions (Zoom & Sheet Detents)", style: .headline)
        let desc = BenchmarkStyle.makeLabel(
            text: "Uses UIViewController.Transition.zoom on iOS 18+ (standard modal/push fallback on iOS 16–17) plus native UISheetPresentationController detents.",
            style: .footnote,
            color: .secondaryLabel
        )

        var zoomConfig = UIButton.Configuration.filled()
        zoomConfig.baseBackgroundColor = BenchmarkStyle.accentTint
        zoomConfig.title = "Present Detail (Zoom / Native)"
        zoomConfig.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right")
        zoomConfig.imagePadding = 6
        zoomConfig.cornerStyle = .capsule
        let zoomBtn = UIButton(configuration: zoomConfig, primaryAction: UIAction { [weak self] _ in
            self?.presentZoomDetail()
        })
        zoomBtn.accessibilityIdentifier = "suiteC.zoomButton"
        BenchmarkStyle.applyStandardButtonMinimumTarget(zoomBtn)

        var sheetConfig = UIButton.Configuration.tinted()
        sheetConfig.title = "Present Detent Sheet"
        sheetConfig.image = UIImage(systemName: "rectangle.bottomhalf.inset.filled")
        sheetConfig.imagePadding = 6
        sheetConfig.cornerStyle = .capsule
        let sheetBtn = UIButton(configuration: sheetConfig, primaryAction: UIAction { [weak self] _ in
            self?.presentDetentSheet()
        })
        sheetBtn.accessibilityIdentifier = "suiteC.sheetButton"
        BenchmarkStyle.applyStandardButtonMinimumTarget(sheetBtn)

        let stack = UIStackView(arrangedSubviews: [title, desc, zoomBtn, sheetBtn])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        zoomSourceCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: zoomSourceCard.topAnchor),
            stack.leadingAnchor.constraint(equalTo: zoomSourceCard.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: zoomSourceCard.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: zoomSourceCard.bottomAnchor),
        ])
        contentStack.addArrangedSubview(zoomSourceCard)
    }

    private func presentZoomDetail() {
        let detail = MotionDetailViewController(
            heading: "Native Transition Detail",
            body: "Presented via UIViewController.Transition.zoom on iOS 18+ with automatic swipe-to-dismiss and Reduce Motion support."
        )
        if #available(iOS 18.0, *), !UIAccessibility.isReduceMotionEnabled {
            detail.preferredTransition = .zoom { [weak self] _ in
                self?.zoomSourceCard
            }
        }
        present(detail, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentDetentSheet() {
        let sheetVC = MotionDetailViewController(
            heading: "Native UISheetPresentationController",
            body: "Configured with .medium() and .large() detents and prefersGrabberVisible = true."
        )
        if let sheet = sheetVC.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        present(sheetVC, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: 2. Interruptible UIViewPropertyAnimator + Pan Gesture Scrubbing

    private func configurePropertyAnimatorSection() {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "UIViewPropertyAnimator & Gesture Scrubbing", style: .headline)
        scrubStatusLabel.accessibilityIdentifier = "suiteC.scrubStatus"

        scrubTrack.backgroundColor = .tertiarySystemFill
        scrubTrack.layer.cornerCurve = .continuous
        scrubTrack.layer.cornerRadius = 26
        scrubTrack.translatesAutoresizingMaskIntoConstraints = false

        scrubKnob.backgroundColor = BenchmarkStyle.accentTint
        scrubKnob.layer.cornerCurve = .continuous
        scrubKnob.layer.cornerRadius = 22
        scrubKnob.translatesAutoresizingMaskIntoConstraints = false
        scrubKnob.isAccessibilityElement = true
        scrubKnob.accessibilityLabel = "Interactive animation slider handle"
        scrubKnob.accessibilityIdentifier = "suiteC.scrubKnob"
        scrubTrack.addSubview(scrubKnob)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrubPan(_:)))
        scrubTrack.addGestureRecognizer(pan)

        var toggleConfig = UIButton.Configuration.tinted()
        toggleConfig.title = "Animate / Interrupt"
        toggleConfig.cornerStyle = .capsule
        let toggleBtn = UIButton(configuration: toggleConfig, primaryAction: UIAction { [weak self] _ in
            self?.triggerInterruptibleToggle()
        })
        toggleBtn.accessibilityIdentifier = "suiteC.animateToggle"
        BenchmarkStyle.applyStandardButtonMinimumTarget(toggleBtn)

        knobLeadingConstraint = scrubKnob.leadingAnchor.constraint(equalTo: scrubTrack.leadingAnchor, constant: 4)
        NSLayoutConstraint.activate([
            scrubTrack.heightAnchor.constraint(equalToConstant: 52),
            knobLeadingConstraint,
            scrubKnob.centerYAnchor.constraint(equalTo: scrubTrack.centerYAnchor),
            scrubKnob.widthAnchor.constraint(equalToConstant: 44),
            scrubKnob.heightAnchor.constraint(equalToConstant: 44),
        ])

        let stack = UIStackView(arrangedSubviews: [title, scrubStatusLabel, scrubTrack, toggleBtn])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    private var maxKnobTravel: CGFloat {
        max(scrubTrack.bounds.width - 52, 1)
    }

    private func startOrRetargetAnimator(toEnd: Bool) {
        if UIAccessibility.isReduceMotionEnabled {
            knobLeadingConstraint.constant = toEnd ? (4 + maxKnobTravel) : 4
            scrubTrack.layoutIfNeeded()
            animatorTargetEnd = !toEnd
            scrubStatusLabel.text = toEnd ? "Animator progress: 100% (Reduce Motion)" : "Animator progress: 0% (Reduce Motion)"
            return
        }

        if let existing = scrubAnimator, existing.state == .active {
            existing.isReversed.toggle()
            animatorTargetEnd.toggle()
            scrubStatusLabel.text = "Interrupted & reversed mid-flight"
            return
        }

        let targetOffset: CGFloat = toEnd ? (4 + maxKnobTravel) : 4
        let animator = UIViewPropertyAnimator(
            duration: 0.55,
            timingParameters: UISpringTimingParameters(dampingRatio: 0.82)
        )
        animator.isInterruptible = true
        animator.isUserInteractionEnabled = true
        animator.addAnimations { [weak self] in
            guard let self else { return }
            self.knobLeadingConstraint.constant = targetOffset
            self.scrubTrack.layoutIfNeeded()
        }
        animator.addCompletion { [weak self] position in
            guard let self else { return }
            self.scrubAnimator = nil
            let atEnd = (position == .end) ? toEnd : !toEnd
            self.animatorTargetEnd = !atEnd
            self.scrubStatusLabel.text = atEnd ? "Animator progress: 100%" : "Animator progress: 0%"
        }
        scrubAnimator = animator
        animator.startAnimation()
    }

    private func triggerInterruptibleToggle() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        startOrRetargetAnimator(toEnd: animatorTargetEnd)
    }

    @objc private func handleScrubPan(_ gesture: UIPanGestureRecognizer) {
        let travel = maxKnobTravel
        switch gesture.state {
        case .began:
            if scrubAnimator == nil {
                let targetEnd = animatorTargetEnd
                let targetOffset: CGFloat = targetEnd ? (4 + travel) : 4
                let animator = UIViewPropertyAnimator(duration: 0.5, curve: .easeInOut) { [weak self] in
                    guard let self else { return }
                    self.knobLeadingConstraint.constant = targetOffset
                    self.scrubTrack.layoutIfNeeded()
                }
                animator.isInterruptible = true
                animator.addCompletion { [weak self] position in
                    guard let self else { return }
                    self.scrubAnimator = nil
                    let finishedAtEnd = (position == .end) ? targetEnd : !targetEnd
                    self.animatorTargetEnd = !finishedAtEnd
                    self.scrubStatusLabel.text = finishedAtEnd ? "Animator progress: 100%" : "Animator progress: 0%"
                }
                scrubAnimator = animator
            }
            scrubAnimator?.pauseAnimation()
            progressAtPanStart = scrubAnimator?.fractionComplete ?? 0

        case .changed:
            let translationX = gesture.translation(in: scrubTrack).x
            let direction: CGFloat = animatorTargetEnd ? 1 : -1
            let delta = (translationX / travel) * direction
            let clamped = min(max(progressAtPanStart + delta, 0), 1)
            scrubAnimator?.fractionComplete = clamped
            let pct = Int(round((animatorTargetEnd ? clamped : (1 - clamped)) * 100))
            scrubStatusLabel.text = "Scrubbing progress: \(pct)%"

        case .ended, .cancelled:
            guard let animator = scrubAnimator else { return }
            let shouldReverse = animator.fractionComplete < 0.5
            animator.isReversed = shouldReverse
            animator.continueAnimation(
                withTimingParameters: UISpringTimingParameters(dampingRatio: 0.85),
                durationFactor: 0.45
            )
        default:
            break
        }
    }

    // MARK: 3. Horizontal ScrollView Deceleration Projection

    private func configureCarouselSection() {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "UIScrollView Deceleration Projection", style: .headline)
        carouselStatusLabel.accessibilityIdentifier = "suiteC.carouselStatus"

        carouselScrollView.showsHorizontalScrollIndicator = false
        carouselScrollView.decelerationRate = .fast
        carouselScrollView.delegate = self
        carouselScrollView.translatesAutoresizingMaskIntoConstraints = false
        carouselScrollView.accessibilityIdentifier = "suiteC.carouselScrollView"

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        carouselScrollView.addSubview(row)

        for index in 1...4 {
            let tile = UIView()
            tile.backgroundColor = .tertiarySystemBackground
            tile.layer.cornerCurve = .continuous
            tile.layer.cornerRadius = 14
            tile.translatesAutoresizingMaskIntoConstraints = false
            BenchmarkStyle.applyHairlineBorder(to: tile, traitCollection: traitCollection)

            let label = BenchmarkStyle.makeLabel(text: "Card \(index)\nSwipe with momentum", style: .subheadline, weight: .semibold)
            label.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(label)
            NSLayoutConstraint.activate([
                tile.widthAnchor.constraint(equalToConstant: 220),
                tile.heightAnchor.constraint(equalToConstant: 88),
                label.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
                label.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -14),
            ])
            row.addArrangedSubview(tile)
        }

        NSLayoutConstraint.activate([
            carouselScrollView.heightAnchor.constraint(equalToConstant: 96),
            row.topAnchor.constraint(equalTo: carouselScrollView.contentLayoutGuide.topAnchor, constant: 4),
            row.leadingAnchor.constraint(equalTo: carouselScrollView.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: carouselScrollView.contentLayoutGuide.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: carouselScrollView.contentLayoutGuide.bottomAnchor, constant: -4),
            row.heightAnchor.constraint(equalToConstant: 88),
        ])

        let stack = UIStackView(arrangedSubviews: [title, carouselStatusLabel, carouselScrollView])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    // MARK: 4. Dynamic Component State Change

    private func configureExpandableStateSection() {
        var headerConfig = UIButton.Configuration.plain()
        headerConfig.title = "Dynamic Expandable Component State"
        headerConfig.baseForegroundColor = .label
        headerConfig.contentInsets = .zero
        let toggleButton = UIButton(configuration: headerConfig, primaryAction: UIAction { [weak self] _ in
            self?.toggleExpandableCard()
        })
        toggleButton.contentHorizontalAlignment = .leading
        toggleButton.accessibilityIdentifier = "suiteC.expandToggle"
        BenchmarkStyle.applyStandardButtonMinimumTarget(toggleButton)

        chevronView.tintColor = .secondaryLabel
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [toggleButton, chevronView])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8

        expandableDetailLabel.isHidden = true
        expandableDetailLabel.accessibilityIdentifier = "suiteC.expandDetail"

        let stack = UIStackView(arrangedSubviews: [headerRow, expandableDetailLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        expandableCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: expandableCard.topAnchor),
            stack.leadingAnchor.constraint(equalTo: expandableCard.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: expandableCard.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: expandableCard.bottomAnchor),
        ])
        contentStack.addArrangedSubview(expandableCard)
    }

    private func toggleExpandableCard() {
        isCardExpanded.toggle()
        UISelectionFeedbackGenerator().selectionChanged()

        let changes = {
            self.expandableDetailLabel.isHidden = !self.isCardExpanded
            self.chevronView.transform = self.isCardExpanded ? CGAffineTransform(rotationAngle: .pi) : .identity
            self.view.layoutIfNeeded()
        }

        if UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: expandableCard, duration: 0.16, options: .transitionCrossDissolve, animations: changes)
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.34, bounce: 0.14, animations: changes)
        } else {
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, animations: changes)
        }
    }
}

extension SuiteCMotionViewController: UIScrollViewDelegate {
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard scrollView === carouselScrollView else { return }
        let rawPage = targetContentOffset.pointee.x / cardStepWidth
        let clampedPage = min(max(round(rawPage), 0), 3)
        targetContentOffset.pointee.x = clampedPage * cardStepWidth
        carouselStatusLabel.text = "Carousel page: \(Int(clampedPage) + 1) / 4"
    }
}

private final class MotionDetailViewController: UIViewController {
    private let heading: String
    private let body: String

    init(heading: String, body: String) {
        self.heading = heading
        self.body = body
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let titleLabel = BenchmarkStyle.makeLabel(text: heading, style: .title2, weight: .bold)
        titleLabel.accessibilityIdentifier = "suiteC.modalTitle"
        let bodyLabel = BenchmarkStyle.makeLabel(text: body, style: .body, color: .secondaryLabel)

        var closeConfig = UIButton.Configuration.filled()
        closeConfig.baseBackgroundColor = BenchmarkStyle.accentTint
        closeConfig.title = "Dismiss"
        closeConfig.cornerStyle = .capsule
        let closeBtn = UIButton(configuration: closeConfig, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
        })
        closeBtn.accessibilityIdentifier = "suiteC.modalDismiss"
        BenchmarkStyle.applyStandardButtonMinimumTarget(closeBtn)

        let stack = UIStackView(arrangedSubviews: [titleLabel, bodyLabel, closeBtn])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])
    }
}
