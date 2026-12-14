import UIKit

final class Device: UIViewController {
    private let result = UILabel()
    private let verify = UIButton(configuration: .filled())
    private var task: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设备预检"
        view.backgroundColor = .paper
        let sheet = UIStackView()
        sheet.axis = .vertical
        sheet.spacing = 20
        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        sheet.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(sheet)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sheet.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 22),
            sheet.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            sheet.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 22),
            sheet.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -22),
            sheet.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -44)
        ])
        sheet.addArrangedSubview(label("iOS " + UIDevice.current.systemVersion + "   ·   " + architecture, .headline))
        sheet.addArrangedSubview(label("仅校验 Apple 官方安装包及两个 arm64 文件。下载约 142 MB，不执行运行库，不收集账户信息。", .body))
        result.numberOfLines = 0
        result.text = "Apple 资源校验 · 未执行"
        sheet.addArrangedSubview(result)
        verify.setTitle("从 Apple 下载并校验", for: .normal)
        verify.addAction(UIAction { [weak self] _ in self?.start() }, for: .touchUpInside)
        sheet.addArrangedSubview(verify)
        sheet.addArrangedSubview(label("认证引擎未接入", .headline))
        for step in Stage.allCases.dropFirst() {
            sheet.addArrangedSubview(label(step.rawValue + " · 未执行", .subheadline, .secondaryLabel))
        }
    }
    private var architecture: String {
        #if targetEnvironment(simulator)
        return "Simulator"
        #elseif arch(arm64)
        return "arm64"
        #else
        return "其他架构"
        #endif
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        task?.cancel()
    }
    private func start() {
        verify.isEnabled = false
        result.text = "正在下载并核对摘要…"
        task = Task { [weak self] in
            let message: String
            do {
                try await Resources.verifyDownload()
                message = "Apple 安装包与两个文件的摘要均匹配。未执行认证。"
            } catch Resources.Failure.package {
                message = "安装包版本、摘要或下载响应不匹配，已停止。"
            } catch Resources.Failure.contents {
                message = "运行库校验失败，已停止。"
            } catch Resources.Failure.unauthorized {
                message = Stage.resource.failure(http: 401, apple: nil)
            } catch {
                message = "下载或解压失败，请检查网络及可用空间。"
            }
            self?.result.text = Task.isCancelled ? "已取消" : message
            self?.verify.isEnabled = true
        }
    }
}
