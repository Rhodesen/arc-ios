@main
struct Checks {
    static func main() {
        for stage in Stage.allCases {
            precondition(stage.failure(http: 401, apple: -80046) == stage.rawValue + " · 失败 · HTTP 401 · Apple -80046")
            precondition(stage.failure(http: 401, apple: nil) == stage.rawValue + " · 失败 · HTTP 401")
            precondition(stage.failure(http: nil, apple: -80046) == stage.rawValue + " · 失败 · Apple -80046")
            precondition(stage.failure(http: 503, apple: -1) == stage.rawValue + " · 失败")
        }
        print("24 classification checks passed")
    }
}
