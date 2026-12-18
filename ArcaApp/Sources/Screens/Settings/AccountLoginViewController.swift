import UIKit

/// Apple Account Sign-In Sheet & Signed-In Account Detail (Zeus-simple ergonomics in Graphite & Glacier Blue).
/// - Signed-out modal Sheet:
///   • Native top-left "取消" button, centered Glacier Blue Apple badge, bold title, concise 2-line subtitle.
///   • Only 2 inputs: Apple 账户 + 密码, calm 3-line privacy notice, full-width Glacier Blue "登录" button.
///   • Seamlessly switches in-place to a clean 6-digit 2FA view (default Trusted Device + 1-tap SMS fallback).
/// - Signed-in detail page:
///   • Minimal avatar + team + tier + Anisette server row + red "退出登录" button (zero login form / debug clutter).
///   • Technical 4-axis diagnostics live strictly in Settings → 诊断与日志.
@MainActor
final class AccountLoginViewController: UIViewController {

    private let environment: ArcaEnvironment
    private let onSignInCompleted: (() -> Void)?
    private var observerID: UUID?
    private var wasSignedInOnLoad: Bool

    // Signed-out Sheet UI
    private let scrollView = UIScrollView()
    private let formStack = UIStackView()
    private let badgeContainer = UIView()
    private let badgeIcon = UIImageView()
    private let headingLabel = ArcaTheme.label(style: .title1, weight: .bold, color: ArcaTheme.primaryText, lines: 1)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText, lines: 0)

    private let credentialsCard = UIView()
    private let emailField = UITextField()
    private let cardDivider = UIView()
    private let passwordField = UITextField()

    private let twoFactorCodeView = ArcaSixDigitCodeView()
    private let smsSwitchButton = UIButton(type: .system)
    private let resendCodeButton = UIButton(type: .system)

    private let disclosureLabel = ArcaTheme.label(style: .caption1, color: ArcaTheme.tertiaryText, lines: 0)
    private let errorBannerLabel = ArcaTheme.label(style: .footnote, weight: .medium, color: ArcaTheme.errorStatus, lines: 0)
    private let bottomActionStack = UIStackView()
    private let secondaryCancelButton = UIButton(type: .system)
    private let primaryButton = UIButton(type: .system)
    private let primarySpinner = UIActivityIndicatorView(style: .medium)

    // Signed-in Native Apple Account Detail Table & Header
    private var signedInTableView: UITableView?
    private let profileAvatarView = UIView()
    private let profileAvatarLabel = UILabel()
    private let profileNameLabel = ArcaTheme.label(style: .title2, weight: .bold, color: ArcaTheme.primaryText, lines: 1)
    private let profileEmailLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText, lines: 1)
    private var copiedTeamIDFeedback = false

    init(environment: ArcaEnvironment, onSignInCompleted: (() -> Void)? = nil) {
        self.environment = environment
        self.onSignInCompleted = onSignInCompleted
        self.wasSignedInOnLoad = environment.store.account.isSignedIn
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let observerID {
            let env = environment
            Task { @MainActor in
                env.removeObserver(observerID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground
        navigationItem.largeTitleDisplayMode = .never

        if wasSignedInOnLoad {
            setupSignedInView()
        } else {
            setupSignInSheetView()
        }

        observerID = environment.addObserver { [weak self] in
            self?.handleStoreUpdate()
        }
        handleStoreUpdate()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let engine = environment.realEngine else { return }
        if wasSignedInOnLoad {
            let acc = environment.store.account
            if acc.teamID == nil || acc.tier == .unknown {
                engine.syncAccountProfileSilently()
            }
        } else if !engine.authDetail.hasSavedSession {
            // Silent, zero-tap smart server check when unauthenticated (read-only /v3/client_info, zero credentials)
            engine.probeAnisetteDirectory(includeOthers: false, force: false)
        }
    }

    // MARK: - Zeus-Simple Sign-In Sheet Setup

    private func setupSignInSheetView() {
        title = nil
        let cancelItem = UIBarButtonItem(title: L("Cancel"), style: .plain, target: self, action: #selector(cancelTapped))
        cancelItem.tintColor = ArcaTheme.accent
        navigationItem.leftBarButtonItem = cancelItem

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        formStack.axis = .vertical
        formStack.alignment = .fill
        formStack.spacing = 16
        formStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(formStack)

        // Centered Apple brand emblem (Arca Graphite & Glacier Blue)
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.backgroundColor = ArcaTheme.accent.withAlphaComponent(0.18)
        badgeContainer.layer.cornerRadius = 32
        badgeContainer.layer.borderWidth = 1
        badgeContainer.layer.borderColor = ArcaTheme.accent.withAlphaComponent(0.35).cgColor

        let appleCfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)
        badgeIcon.image = UIImage(systemName: "apple.logo", withConfiguration: appleCfg)
        badgeIcon.tintColor = ArcaTheme.accent
        badgeIcon.contentMode = .scaleAspectFit
        badgeIcon.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeIcon)

        let badgeWrapper = UIView()
        badgeWrapper.translatesAutoresizingMaskIntoConstraints = false
        badgeWrapper.addSubview(badgeContainer)

        headingLabel.text = L("Apple Account")
        headingLabel.textAlignment = .center

        subtitleLabel.text = L("Sign in so Arca can fetch your signing certificate\nand sign apps for this iPhone.")
        subtitleLabel.textAlignment = .center

        // Clean 2-row grouped input card (Apple ID + Password only)
        credentialsCard.backgroundColor = ArcaTheme.groupedSurfaceBackground
        credentialsCard.layer.cornerRadius = 16
        credentialsCard.layer.cornerCurve = .continuous
        credentialsCard.clipsToBounds = true
        credentialsCard.translatesAutoresizingMaskIntoConstraints = false

        configureTextField(emailField, placeholder: L("Apple Account"), keyboard: .emailAddress, contentType: .username, secure: false)
        configureTextField(passwordField, placeholder: L("Password"), keyboard: .default, contentType: .password, secure: true)
        emailField.returnKeyType = .next
        passwordField.returnKeyType = .done
        emailField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)
        passwordField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)
        emailField.addTarget(self, action: #selector(emailReturnTapped), for: .editingDidEndOnExit)
        passwordField.addTarget(self, action: #selector(primaryButtonTapped), for: .editingDidEndOnExit)

        cardDivider.backgroundColor = ArcaTheme.separator
        cardDivider.translatesAutoresizingMaskIntoConstraints = false

        credentialsCard.addSubview(emailField)
        credentialsCard.addSubview(cardDivider)
        credentialsCard.addSubview(passwordField)

        // Crisp 6-box 2FA code input ([ ] [ ] [ ] - [ ] [ ] [ ]) with SMS AutoFill
        twoFactorCodeView.translatesAutoresizingMaskIntoConstraints = false
        twoFactorCodeView.isHidden = true
        twoFactorCodeView.onCodeChanged = { [weak self] digits in
            self?.handleTwoFactorDigitsChanged(digits)
        }

        var resendCfg = UIButton.Configuration.plain()
        resendCfg.title = L("Send a New Code")
        resendCfg.baseForegroundColor = ArcaTheme.accent
        resendCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .subheadline, weight: .medium)
            return out
        }
        resendCodeButton.configuration = resendCfg
        resendCodeButton.isHidden = true
        resendCodeButton.addTarget(self, action: #selector(resendCodeTapped), for: .touchUpInside)

        var smsCfg = UIButton.Configuration.plain()
        smsCfg.title = L("Use SMS Verification Instead")
        smsCfg.baseForegroundColor = ArcaTheme.secondaryText
        smsCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .footnote, weight: .regular)
            return out
        }
        smsSwitchButton.configuration = smsCfg
        smsSwitchButton.isHidden = true
        smsSwitchButton.addTarget(self, action: #selector(smsSwitchTapped), for: .touchUpInside)

        disclosureLabel.text = L("Your Apple Account and password are sent directly to Apple. Anisette only vouches for this device and never sees your credentials or 2FA codes.")
        disclosureLabel.textAlignment = .center

        errorBannerLabel.textAlignment = .center
        errorBannerLabel.isHidden = true

        // Bottom pill action bar pinned above keyboard (single "登录" pill normally; dual "取消" + "验证" pills during 2FA)
        bottomActionStack.axis = .horizontal
        bottomActionStack.distribution = .fillEqually
        bottomActionStack.spacing = 12
        bottomActionStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomActionStack)

        var cancelPill = UIButton.Configuration.filled()
        cancelPill.title = L("Cancel")
        cancelPill.cornerStyle = .capsule
        cancelPill.baseBackgroundColor = ArcaTheme.groupedSurfaceBackground
        cancelPill.baseForegroundColor = ArcaTheme.primaryText
        cancelPill.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .body, weight: .semibold)
            return out
        }
        secondaryCancelButton.configuration = cancelPill
        secondaryCancelButton.isHidden = true
        secondaryCancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.addTarget(self, action: #selector(primaryButtonTapped), for: .touchUpInside)

        bottomActionStack.addArrangedSubview(secondaryCancelButton)
        bottomActionStack.addArrangedSubview(primaryButton)

        primarySpinner.hidesWhenStopped = true
        primarySpinner.color = .black
        primarySpinner.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.addSubview(primarySpinner)

        formStack.addArrangedSubview(badgeWrapper)
        formStack.addArrangedSubview(headingLabel)
        formStack.addArrangedSubview(subtitleLabel)
        formStack.addArrangedSubview(credentialsCard)
        formStack.addArrangedSubview(twoFactorCodeView)
        formStack.addArrangedSubview(resendCodeButton)
        formStack.addArrangedSubview(smsSwitchButton)
        formStack.addArrangedSubview(disclosureLabel)
        formStack.addArrangedSubview(errorBannerLabel)

        formStack.setCustomSpacing(14, after: badgeWrapper)
        formStack.setCustomSpacing(8, after: headingLabel)
        formStack.setCustomSpacing(24, after: subtitleLabel)
        formStack.setCustomSpacing(12, after: credentialsCard)
        formStack.setCustomSpacing(16, after: twoFactorCodeView)
        formStack.setCustomSpacing(2, after: resendCodeButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomActionStack.topAnchor, constant: -12),

            formStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            formStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 24),
            formStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -24),
            formStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
            formStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -48),

            badgeWrapper.heightAnchor.constraint(equalToConstant: 64),
            badgeContainer.centerXAnchor.constraint(equalTo: badgeWrapper.centerXAnchor),
            badgeContainer.centerYAnchor.constraint(equalTo: badgeWrapper.centerYAnchor),
            badgeContainer.widthAnchor.constraint(equalToConstant: 64),
            badgeContainer.heightAnchor.constraint(equalToConstant: 64),
            badgeIcon.centerXAnchor.constraint(equalTo: badgeContainer.centerXAnchor),
            badgeIcon.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),

            emailField.topAnchor.constraint(equalTo: credentialsCard.topAnchor, constant: 15),
            emailField.leadingAnchor.constraint(equalTo: credentialsCard.leadingAnchor, constant: 16),
            emailField.trailingAnchor.constraint(equalTo: credentialsCard.trailingAnchor, constant: -16),

            cardDivider.topAnchor.constraint(equalTo: emailField.bottomAnchor, constant: 15),
            cardDivider.leadingAnchor.constraint(equalTo: credentialsCard.leadingAnchor, constant: 16),
            cardDivider.trailingAnchor.constraint(equalTo: credentialsCard.trailingAnchor),
            cardDivider.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)),

            passwordField.topAnchor.constraint(equalTo: cardDivider.bottomAnchor, constant: 15),
            passwordField.leadingAnchor.constraint(equalTo: credentialsCard.leadingAnchor, constant: 16),
            passwordField.trailingAnchor.constraint(equalTo: credentialsCard.trailingAnchor, constant: -16),
            passwordField.bottomAnchor.constraint(equalTo: credentialsCard.bottomAnchor, constant: -15),

            twoFactorCodeView.heightAnchor.constraint(equalToConstant: 56),

            bottomActionStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            bottomActionStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            bottomActionStack.heightAnchor.constraint(equalToConstant: 52),
            bottomActionStack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14),

            primarySpinner.centerXAnchor.constraint(equalTo: primaryButton.centerXAnchor),
            primarySpinner.centerYAnchor.constraint(equalTo: primaryButton.centerYAnchor),
        ])

        updatePrimaryButtonStyle()
    }

    private func configureTextField(
        _ tf: UITextField,
        placeholder: String,
        keyboard: UIKeyboardType,
        contentType: UITextContentType,
        secure: Bool
    ) {
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: ArcaTheme.tertiaryText]
        )
        tf.keyboardType = keyboard
        tf.textContentType = contentType
        tf.isSecureTextEntry = secure
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.spellCheckingType = .no
        tf.font = ArcaTheme.font(for: .body)
        tf.textColor = ArcaTheme.primaryText
        tf.tintColor = ArcaTheme.accent
        tf.adjustsFontForContentSizeCategory = true
        tf.clearButtonMode = .whileEditing
    }

    // MARK: - Minimal Signed-In Account Detail View

    private func setupSignedInView() {
        title = L("Apple Account")
        let tv = UITableView(frame: .zero, style: .insetGrouped)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = ArcaTheme.canvasBackground
        tv.separatorColor = ArcaTheme.separator
        tv.dataSource = self
        tv.delegate = self
        tv.register(UITableViewCell.self, forCellReuseIdentifier: "SignedInRow")
        view.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.topAnchor.constraint(equalTo: view.topAnchor),
            tv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.signedInTableView = tv
        tv.tableHeaderView = makeSignedInHeaderView(width: max(view.bounds.width, 320))
        refreshSignedInHeader()
    }

    private func makeSignedInHeaderView(width: CGFloat) -> UIView {
        let header = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 176))
        header.autoresizingMask = [.flexibleWidth]
        header.backgroundColor = .clear

        profileAvatarView.translatesAutoresizingMaskIntoConstraints = false
        profileAvatarView.backgroundColor = ArcaTheme.accent.withAlphaComponent(0.24)
        profileAvatarView.layer.cornerRadius = 40
        profileAvatarView.layer.borderWidth = 1
        profileAvatarView.layer.borderColor = ArcaTheme.accent.withAlphaComponent(0.45).cgColor

        profileAvatarLabel.translatesAutoresizingMaskIntoConstraints = false
        profileAvatarLabel.font = .systemFont(ofSize: 32, weight: .bold)
        profileAvatarLabel.textColor = ArcaTheme.primaryText
        profileAvatarLabel.textAlignment = .center
        profileAvatarView.addSubview(profileAvatarLabel)

        profileNameLabel.textAlignment = .center
        profileEmailLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [profileAvatarView, profileNameLabel, profileEmailLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(14, after: profileAvatarView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(stack)

        NSLayoutConstraint.activate([
            profileAvatarView.widthAnchor.constraint(equalToConstant: 80),
            profileAvatarView.heightAnchor.constraint(equalToConstant: 80),
            profileAvatarLabel.centerXAnchor.constraint(equalTo: profileAvatarView.centerXAnchor),
            profileAvatarLabel.centerYAnchor.constraint(equalTo: profileAvatarView.centerYAnchor),

            stack.topAnchor.constraint(equalTo: header.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24),
        ])
        return header
    }

    private func refreshSignedInHeader() {
        let acc = environment.store.account
        profileAvatarLabel.text = acc.avatarMonogram ?? "A"
        profileNameLabel.text = acc.teamName ?? acc.displayName ?? L("Apple Account")
        let sub = acc.email ?? acc.maskedIdentifier ?? ""
        profileEmailLabel.text = sub
        profileEmailLabel.isHidden = sub.isEmpty
    }

    // MARK: - Reactive Updates

    private func handleStoreUpdate() {
        if wasSignedInOnLoad {
            refreshSignedInHeader()
            signedInTableView?.reloadData()
            return
        }

        // If login just succeeded inside the modal sheet, celebrate and dismiss smoothly!
        if environment.store.account.isSignedIn,
           environment.realEngine?.authDetail.isBusy == false {
            ArcaTheme.successNotificationHaptic()
            let done = onSignInCompleted
            dismiss(animated: !UIAccessibility.isReduceMotionEnabled) {
                done?()
            }
            return
        }

        guard let engine = environment.realEngine else {
            updatePrimaryButtonStyle()
            return
        }

        let detail = engine.authDetail
        let is2FA = detail.awaitingTwoFactor

        credentialsCard.isHidden = is2FA
        disclosureLabel.isHidden = is2FA
        twoFactorCodeView.isHidden = !is2FA
        resendCodeButton.isHidden = !is2FA
        secondaryCancelButton.isHidden = !is2FA
        navigationItem.leftBarButtonItem?.isHidden = is2FA

        let badgeCfg = UIImage.SymbolConfiguration(pointSize: is2FA ? 26 : 30, weight: .semibold)
        if is2FA {
            let info = engine.twoFactorInfo
            let isSMS = (info?.isSMS == true)
            badgeIcon.image = UIImage(systemName: isSMS ? "iphone" : "iphone", withConfiguration: badgeCfg)
            headingLabel.text = isSMS ? L("Check Your Messages") : L("Check Your Trusted Device")
            if isSMS {
                let selectedPhone = info?.numbers.first(where: { $0.id == info?.selectedNumberID })?.masked
                    ?? info?.numbers.first?.masked
                if let phone = selectedPhone, !phone.isEmpty {
                    subtitleLabel.text = L("Apple sent a verification code via SMS to %@.\nEnter the code below to continue.", phone)
                } else {
                    subtitleLabel.text = L("Apple sent a verification code via SMS.\nEnter the code below to continue.")
                }
            } else {
                subtitleLabel.text = L("Apple sent a verification code to your trusted device.\nEnter the code below to continue.")
            }
            let hasPhones = !(info?.numbers.isEmpty ?? true)
            smsSwitchButton.isHidden = !hasPhones
            if !twoFactorCodeView.isEditing {
                twoFactorCodeView.focus()
            }
        } else {
            badgeIcon.image = UIImage(systemName: "apple.logo", withConfiguration: badgeCfg)
            headingLabel.text = L("Apple Account")
            subtitleLabel.text = L("Sign in so Arca can fetch your signing certificate\nand sign apps for this iPhone.")
            smsSwitchButton.isHidden = true
        }

        if let note = detail.lastNote,
           !detail.isBusy,
           (note.contains("失败") || note.contains("未通过") || note.contains("拒绝") || note.contains("超时") || note.contains("错误") || note.contains("不可用")) {
            errorBannerLabel.text = note
            errorBannerLabel.isHidden = false
        } else {
            errorBannerLabel.isHidden = true
        }

        emailField.isEnabled = !detail.isBusy
        passwordField.isEnabled = !detail.isBusy
        updatePrimaryButtonStyle()
    }

    private func updatePrimaryButtonStyle() {
        let engine = environment.realEngine
        let busy = engine?.authDetail.isBusy ?? false
        let is2FA = engine?.authDetail.awaitingTwoFactor ?? false

        let canTap: Bool
        let titleText: String
        if is2FA {
            canTap = twoFactorCodeView.code.count == 6
            titleText = L("Verify")
        } else if busy {
            canTap = false
            titleText = ""
        } else {
            let hasEmail = !(emailField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasPwd = !(passwordField.text ?? "").isEmpty
            canTap = hasEmail && hasPwd
            titleText = L("Sign In")
        }

        if busy && !is2FA, let stage = engine?.authDetail.currentStageText, !stage.isEmpty {
            subtitleLabel.text = stage
        } else if !is2FA {
            subtitleLabel.text = L("Sign in so Arca can fetch your signing certificate\nand sign apps for this iPhone.")
        }

        var cfg = UIButton.Configuration.filled()
        cfg.title = titleText
        cfg.cornerStyle = .capsule
        let activeForeground = UIColor { traits in
            traits.userInterfaceStyle == .dark ? .black : .white
        }
        cfg.baseBackgroundColor = canTap ? ArcaTheme.accent : ArcaTheme.groupedSurfaceBackground
        cfg.baseForegroundColor = canTap ? activeForeground : ArcaTheme.tertiaryText
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .body, weight: .semibold)
            return out
        }
        primaryButton.configuration = cfg
        primaryButton.isEnabled = canTap

        if busy && !is2FA {
            primarySpinner.color = ArcaTheme.accent
            primarySpinner.startAnimating()
        } else {
            primarySpinner.stopAnimating()
        }
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        if environment.realEngine?.authDetail.isBusy == true {
            environment.realEngine?.cancelAuth()
        }
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func fieldsChanged() {
        errorBannerLabel.isHidden = true
        updatePrimaryButtonStyle()
    }

    @objc private func emailReturnTapped() {
        passwordField.becomeFirstResponder()
    }

    private func handleTwoFactorDigitsChanged(_ digits: String) {
        updatePrimaryButtonStyle()
        if digits.count == 6, let engine = environment.realEngine {
            view.endEditing(true)
            if engine.submitTwoFactorCode(digits) {
                twoFactorCodeView.clear()
            }
        }
    }

    @objc private func primaryButtonTapped() {
        guard let engine = environment.realEngine else {
            let alert = UIAlertController(title: L("Auth Engine Unavailable"), message: L("This is a standalone UI build."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("OK"), style: .default))
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }

        if engine.authDetail.awaitingTwoFactor {
            let code = twoFactorCodeView.code
            guard code.count == 6 else { return }
            view.endEditing(true)
            if engine.submitTwoFactorCode(code) {
                twoFactorCodeView.clear()
            }
            return
        }

        let email = (emailField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordField.text ?? ""
        guard !email.isEmpty, !password.isEmpty else { return }
        view.endEditing(true)

        let dir = engine.anisetteDirectory
        let origin = dir.activeOrigin
        ArcaTheme.mediumImpactHaptic()
        passwordField.text = nil
        // Immediate 1-click sign-in with automatic vetted-node failover (zero confirmation popup)
        engine.signIn(origin: origin, email: email, password: password)
    }

    @objc private func smsSwitchTapped() {
        guard let engine = environment.realEngine,
              let numbers = engine.twoFactorInfo?.numbers,
              !numbers.isEmpty else { return }
        let sheet = UIAlertController(
            title: L("Choose Phone Number for SMS"),
            message: L("Apple will send a 6-digit verification code to the selected trusted number."),
            preferredStyle: .actionSheet
        )
        for num in numbers {
            sheet.addAction(UIAlertAction(title: num.masked, style: .default) { _ in
                _ = engine.sendTwoFactorSMS(numberID: num.id)
            })
        }
        sheet.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = smsSwitchButton
            pop.sourceRect = smsSwitchButton.bounds
        }
        present(sheet, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func resendCodeTapped() {
        ArcaTheme.lightImpactHaptic()
        _ = environment.realEngine?.resendTwoFactorCode()
    }
}

// MARK: - Minimal Signed-In Table Delegate / DataSource

extension AccountLoginViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 4 : 1
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? L("Developer Team") : nil
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            switch environment.store.account.tier {
            case .freePersonal:
                return L("Apps signed with a free Apple Account expire after 7 days and are limited to 3 active apps.")
            case .paidDeveloper:
                return L("Apple Developer Program signatures last up to 1 year with no 3-app active limit.")
            case .unknown:
                return nil
            }
        }
        return nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SignedInRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        let account = environment.store.account

        if indexPath.section == 0 {
            var cfg = UIListContentConfiguration.valueCell()
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            switch indexPath.row {
            case 0:
                cfg.text = L("Team")
                cfg.secondaryText = account.teamName ?? account.displayName ?? L("Loading…")
                cell.selectionStyle = .none
                cell.accessoryType = .none
            case 1:
                cfg.text = L("Team ID")
                cfg.secondaryText = copiedTeamIDFeedback ? L("Copied") : (account.teamID ?? L("Loading…"))
                cfg.secondaryTextProperties.font = ArcaTheme.monospacedDigitFont(for: .body)
                cfg.secondaryTextProperties.color = copiedTeamIDFeedback ? ArcaTheme.accent : ArcaTheme.secondaryText
                cell.selectionStyle = (account.teamID != nil) ? .default : .none
                cell.accessoryType = .none
            case 2:
                cfg.text = L("Membership")
                cfg.secondaryText = account.tier.shortLabel
                cell.selectionStyle = .none
                cell.accessoryType = .none
            default:
                cfg.text = L("Anisette Server")
                if let dir = environment.realEngine?.anisetteDirectory {
                    cfg.secondaryText = (dir.selectionMode == .auto) ? L("Auto") : dir.activeDisplayName
                } else {
                    cfg.secondaryText = "—"
                }
                cell.selectionStyle = .default
                cell.accessoryType = .disclosureIndicator
            }
            cell.contentConfiguration = cfg
            return cell
        }

        cell.selectionStyle = .default
        cell.accessoryType = .none
        var cfg = UIListContentConfiguration.cell()
        cfg.text = L("Sign Out")
        cfg.textProperties.alignment = .center
        cfg.textProperties.color = ArcaTheme.errorStatus
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
        cell.contentConfiguration = cfg
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if indexPath.row == 1, let tid = environment.store.account.teamID, !tid.isEmpty {
                UIPasteboard.general.string = tid
                ArcaTheme.lightImpactHaptic()
                copiedTeamIDFeedback = true
                tableView.reloadRows(at: [indexPath], with: .none)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                    self?.copiedTeamIDFeedback = false
                    self?.signedInTableView?.reloadData()
                }
                return
            }
            if indexPath.row == 3 {
                let vc = AnisetteSettingsViewController(environment: environment)
                vc.hidesBottomBarWhenPushed = true
                navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
            }
            return
        }
        guard indexPath.section == 1, let engine = environment.realEngine else { return }
        let alert = UIAlertController(
            title: L("Sign Out of Apple Account?"),
            message: L("Removes your saved session from Keychain without revoking any Apple development certificates."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Sign Out"), style: .destructive) { [weak self] _ in
            _ = engine.signOut()
            self?.navigationController?.popViewController(animated: !UIAccessibility.isReduceMotionEnabled)
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

// MARK: - 6-Box Apple 2FA Code Input View ([ ] [ ] [ ] - [ ] [ ] [ ])

@MainActor
private final class ArcaSixDigitCodeView: UIControl {

    var onCodeChanged: ((String) -> Void)?
    private(set) var code: String = ""
    var isEditing: Bool { hiddenField.isFirstResponder }

    private let hiddenField = UITextField()
    private var boxes: [UIView] = []
    private var digitLabels: [UILabel] = []
    private var caretViews: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        hiddenField.keyboardType = .numberPad
        hiddenField.textContentType = .oneTimeCode
        hiddenField.autocorrectionType = .no
        hiddenField.alpha = 0.01
        hiddenField.tintColor = .clear
        hiddenField.textColor = .clear
        hiddenField.translatesAutoresizingMaskIntoConstraints = false
        hiddenField.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
        hiddenField.addTarget(self, action: #selector(focusChanged), for: .editingDidBegin)
        hiddenField.addTarget(self, action: #selector(focusChanged), for: .editingDidEnd)
        addSubview(hiddenField)

        let leftGroup = makeBoxGroup(count: 3)
        let dash = ArcaTheme.label("-", style: .title3, weight: .medium, color: ArcaTheme.tertiaryText, lines: 1)
        dash.textAlignment = .center
        dash.setContentHuggingPriority(.required, for: .horizontal)
        let rightGroup = makeBoxGroup(count: 3)

        let row = UIStackView(arrangedSubviews: [leftGroup, dash, rightGroup])
        row.axis = .horizontal
        row.alignment = .fill
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        row.isUserInteractionEnabled = false
        addSubview(row)

        NSLayoutConstraint.activate([
            hiddenField.topAnchor.constraint(equalTo: topAnchor),
            hiddenField.leadingAnchor.constraint(equalTo: leadingAnchor),
            hiddenField.widthAnchor.constraint(equalToConstant: 1),
            hiddenField.heightAnchor.constraint(equalToConstant: 1),

            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            leftGroup.widthAnchor.constraint(equalTo: rightGroup.widthAnchor),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(focus))
        addGestureRecognizer(tap)
        refreshBoxes()
    }

    private func makeBoxGroup(count: Int) -> UIStackView {
        let group = UIStackView()
        group.axis = .horizontal
        group.distribution = .fillEqually
        group.spacing = 8
        for _ in 0..<count {
            let box = UIView()
            box.backgroundColor = ArcaTheme.groupedSurfaceBackground
            box.layer.cornerRadius = 12
            box.layer.cornerCurve = .continuous
            box.layer.borderWidth = 1

            let label = UILabel()
            label.font = ArcaTheme.monospacedDigitFont(for: .title2, weight: .semibold)
            label.textColor = ArcaTheme.primaryText
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)

            let caret = UIView()
            caret.backgroundColor = ArcaTheme.accent
            caret.layer.cornerRadius = 1
            caret.translatesAutoresizingMaskIntoConstraints = false
            caret.isHidden = true
            box.addSubview(caret)

            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                caret.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                caret.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                caret.widthAnchor.constraint(equalToConstant: 2),
                caret.heightAnchor.constraint(equalToConstant: 24),
            ])

            boxes.append(box)
            digitLabels.append(label)
            caretViews.append(caret)
            group.addArrangedSubview(box)
        }
        return group
    }

    @objc func focus() {
        hiddenField.becomeFirstResponder()
        refreshBoxes()
    }

    func clear() {
        code = ""
        hiddenField.text = ""
        refreshBoxes()
    }

    @objc private func focusChanged() {
        refreshBoxes()
    }

    @objc private func editingChanged() {
        let filtered = String((hiddenField.text ?? "").filter(\.isNumber).prefix(6))
        if hiddenField.text != filtered {
            hiddenField.text = filtered
        }
        code = filtered
        refreshBoxes()
        onCodeChanged?(filtered)
    }

    private func refreshBoxes() {
        let chars = Array(code)
        let activeIdx = hiddenField.isFirstResponder ? min(chars.count, 5) : -1
        let focused = hiddenField.isFirstResponder

        for i in 0..<6 {
            let hasChar = i < chars.count
            digitLabels[i].text = hasChar ? String(chars[i]) : nil
            let isActive = focused && (i == activeIdx) && !hasChar

            boxes[i].layer.borderWidth = isActive ? 1.5 : 1.0
            boxes[i].layer.borderColor = (isActive ? ArcaTheme.accent : ArcaTheme.hairlineBorder)
                .resolvedColor(with: traitCollection).cgColor

            let caret = caretViews[i]
            if isActive {
                caret.isHidden = false
                if caret.layer.animation(forKey: "blink") == nil && !UIAccessibility.isReduceMotionEnabled {
                    let anim = CABasicAnimation(keyPath: "opacity")
                    anim.fromValue = 1.0
                    anim.toValue = 0.0
                    anim.duration = 0.55
                    anim.autoreverses = true
                    anim.repeatCount = .infinity
                    caret.layer.add(anim, forKey: "blink")
                }
            } else {
                caret.layer.removeAnimation(forKey: "blink")
                caret.isHidden = true
            }
        }
    }
}
