// Appended ONLY to an isolated simulator copy of Lab.swift by restore.sh.
#if targetEnvironment(simulator)
extension LabController {
    func verifyRestoration() {
        guard let phase = CommandLine.arguments.first(where: { ["seed","restart","update"].contains($0) }) else { return }
        let dir = FileManager.default.temporaryDirectory
        func mark(_ outcome: String) {
            do { try Data(outcome.utf8).write(to:dir.appendingPathComponent(phase), options:.atomic) }
            catch { preconditionFailure("Cannot write simulator test state") }
        }
        func check(_ tries: Int) {
            let label = pairing.text ?? ""
            let restored = ["已有配对记录","RPPairing","已保存","已加载","未认证","未连接"].allSatisfy { label.contains($0) }
            let sourceOK = phase == "seed" ? (traceLabel.text ?? "").contains("保存并回读成功") : selectedName.isHidden && traceLabel.text == nil
            if restored && sourceOK && pairing.window != nil && !pairing.isHidden {
                mark("ok")
            } else if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { check(tries-1) }
            } else { mark("failed") }
        }
        if phase == "seed" {
            let url = dir.appendingPathComponent("Sample.plist")
            do { try Samples.data("Sample.plist").write(to:url,options:.atomic) }
            catch { mark("write failed"); return }
            importDocument(url, picker:true)
        }
        check(80)
    }
}
#endif
