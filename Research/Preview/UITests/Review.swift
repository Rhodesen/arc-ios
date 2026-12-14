#if REVIEW_FIXTURES && targetEnvironment(simulator)
import UIKit

@MainActor
enum Review {
    static let fixture = CommandLine.arguments.contains("fixture")
    static func prepare(_ controller: Library) {
        guard fixture else { return }
        func icon(_ name: String, _ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 46, height: 46)).image { _ in
                color.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 46, height: 46), cornerRadius: 12).fill()
                let symbol = DS.symbol(name, 21, tint: .white)
                symbol.frame = CGRect(x: 0, y: 0, width: 46, height: 46)
                symbol.layer.render(in: UIGraphicsGetCurrentContext()!)
            }
        }
        let pen = icon("pencil.tip", DS.color(0x7B8D73, 0x5C7458))
        let book = icon("book.closed", DS.color(0x9B7962, 0x806253))
        controller.apps = [
            AppItem(name: "Notes Demo", icon: pen, remaining: "剩余 5 天", fraction: 5.0/7),
            AppItem(name: "Reader Demo", icon: book, remaining: "剩余 2 天", fraction: 2.0/7)
        ]
        controller.containers = [
            ContainerItem(name: "Notes Demo", icon: pen, instances: 2),
            ContainerItem(name: "Reader Demo", icon: book, instances: 1)
        ]
    }
    static func verify(_ library: Library) {
        DispatchQueue.main.asyncAfter(deadline: .now()+1) {
            library.view.layoutIfNeeded()
            func tree(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap { tree($0) } }
            let views = tree(library.view)
            let labels = views.compactMap { ($0 as? UILabel)?.text }
            guard views.first(where: { $0.accessibilityIdentifier == "all" }) as? UIButton != nil,
                  !views.compactMap({ $0 as? UIButton }).contains(where: { $0.accessibilityIdentifier == "all" && $0.isEnabled }),
                  !library.link.verified, labels.contains("额度未知"), library.refresh == nil else { return }
            let tabs = views.compactMap { $0 as? UIButton }.filter { ["Library", "Spaces", "Plugins"].contains($0.configuration?.title ?? "") }
            guard tabs.count == 3, tabs.allSatisfy({ $0.bounds.width >= 72 }) else { return }
            if fixture {
                guard library.buttons.count == 2, library.buttons.allSatisfy({ !$0.isEnabled && $0.bounds.width <= 85 }),
                      let row = library.rows.first,
                      let interaction = row.interactions.compactMap({ $0 as? UIContextMenuInteraction }).first,
                      library.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero) != nil else { return }
            } else {
                guard library.rows.isEmpty, library.apps.isEmpty, library.containers.isEmpty,
                      labels.contains("尚未获取应用"), labels.contains("容器功能暂未开放") else { return }
            }
            func mark(_ name: String) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try! Data("pass".utf8).write(to: url, options: .atomic)
            }
            mark(fixture ? "fixture" : "home")
            if fixture && CommandLine.arguments.contains("detail") {
                DispatchQueue.main.async {
                    library.rows[0].sendActions(for: .touchUpInside)
                    if library.navigationController?.topViewController?.title == "Notes Demo" { mark("detail") }
                }
            }
        }
    }
}
#endif
