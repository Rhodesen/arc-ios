enum Stage: String, CaseIterable {
    case resource = "Apple 资源校验"
    case generation = "本地 Anisette 生成"
    case login = "Apple ID 登录"
    case secondFactor = "双重认证"
    case token = "开发者令牌"
    case teams = "团队只读查询"

    // Accept only numeric codes. Never retain the underlying response or error.
    func failure(http: Int?, apple: Int?) -> String {
        var fields = [rawValue, "失败"]
        if http == 401 { fields.append("HTTP 401") }
        if apple == -80046 { fields.append("Apple -80046") }
        return fields.joined(separator: " · ")
    }
}
