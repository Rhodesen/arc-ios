import UIKit

enum DS {
    static func color(_ light: Int, _ dark: Int) -> UIColor {
        UIColor { t in
            let c = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(c >> 16)/255, green: CGFloat((c >> 8) & 255)/255,
                           blue: CGFloat(c & 255)/255, alpha: 1)
        }
    }
    static let paper = color(0xF7F6F2, 0x1C1E1B)
    static let ink = color(0x282C25, 0xF2F2EA)
    static let secondary = color(0x656A61, 0xBABFB3)
    static let sage = color(0x829B75, 0xA1B993)
    static let forest = color(0x476443, 0xC0D9B1)
    static let wash = color(0xE6ECDF, 0x384334)
    static let card = color(0xFFFEFB, 0x272A25)
    static let quiet = color(0xEDECE7, 0x32362F)
    static let rule = color(0xE6E6DD, 0x3B4037)
    static let margin: CGFloat = 22
    static let radius: CGFloat = 22
    static let gap: CGFloat = 12
    static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size, weight: weight), maximumPointSize: size * 1.4)
    }
    static func text(_ value: String, _ size: CGFloat = 15, _ weight: UIFont.Weight = .regular,
                     _ color: UIColor = ink) -> UILabel {
        let l = UILabel()
        l.font = font(size, weight)
        l.textColor = color
        l.text = value
        l.numberOfLines = 0
        l.adjustsFontForContentSizeCategory = true
        return l
    }
    static func symbol(_ name: String, _ size: CGFloat, tint: UIColor = forest) -> UIImageView {
        let v = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium)))
        v.tintColor = tint
        v.contentMode = .center
        v.setContentHuggingPriority(.required, for: .horizontal)
        return v
    }
    static func row(_ views: [UIView], _ spacing: CGFloat = gap) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = spacing
        stack.alignment = .center
        return stack
    }
    static func column(_ views: [UIView], _ spacing: CGFloat = gap) -> UIStackView {
        let stack = row(views, spacing)
        stack.axis = .vertical
        stack.alignment = .fill
        return stack
    }
    static func surface(_ v: UIView, _ fill: UIColor = card, _ r: CGFloat = radius) {
        v.backgroundColor = fill
        v.layer.cornerCurve = .continuous
        v.layer.cornerRadius = r
    }
    static func float(_ v: UIView) {
        surface(v, card, 32)
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.09
        v.layer.shadowOffset = CGSize(width: 0, height: 5)
        v.layer.shadowRadius = 14
    }
    static func action(_ title: String, icon: String? = nil, size: CGFloat = 14,
                       tint: UIColor = forest, block: (() -> Void)?) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        config.title = title
        config.baseForegroundColor = tint
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var out = input
            out.font = font(size, .medium)
            return out
        }
        if let icon {
            config.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
            config.imagePadding = title.isEmpty ? 0 : 6
        }
        let b = UIButton(configuration: config)
        if let block { b.addAction(UIAction { _ in block() }, for: .touchUpInside) }
        else { b.isEnabled = false }
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }
    static func change(_ view: UIView, _ update: @escaping () -> Void) {
        UISelectionFeedbackGenerator().selectionChanged()
        if UIAccessibility.isReduceMotionEnabled { update() }
        else { UIView.transition(with: view, duration: 0.18, options: .transitionCrossDissolve, animations: update) }
    }
    static func dock(_ tapped: @escaping (Int) -> Void) -> (UIStackView, [UIButton]) {
        let tabs = ["Library", "Spaces", "Plugins"].enumerated().map { index, name in
            let b = action(name, icon: ["square.stack", "square.grid.2x2", "puzzlepiece.extension"][index],
                           size: 12, tint: .secondaryLabel) { tapped(index) }
            b.setContentHuggingPriority(.defaultLow, for: .horizontal)
            b.titleLabel?.numberOfLines = 1
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            b.configuration?.imagePlacement = .top
            b.configuration?.imagePadding = 3
            b.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 18, weight: .medium)
            surface(b, .clear, 25)
            return b
        }
        let rail = row(tabs, 0)
        rail.distribution = .fillEqually
        rail.alignment = .fill
        rail.pad(6, 6)
        float(rail)
        let plus = action("", icon: "plus", size: 23, block: nil)
        plus.accessibilityLabel = "导入与创建，暂未开放"
        plus.square(58)
        float(plus)
        plus.layer.cornerRadius = 29
        let dock = row([rail, plus], 14)
        dock.heightAnchor.constraint(equalToConstant: 64).isActive = true
        return (dock, tabs)
    }
}

extension UIStackView {
    func pad(_ y: CGFloat, _ x: CGFloat) {
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: y, leading: x, bottom: y, trailing: x)
    }
}
extension UIView {
    func square(_ side: CGFloat) {
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }
    func pin(_ v: UIView, inset: CGFloat = 0) {
        addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            v.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])
    }
}
