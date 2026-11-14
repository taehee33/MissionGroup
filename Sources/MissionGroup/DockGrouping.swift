import Foundation

/// macOS 시스템 설정 > 데스크탑 및 Dock > "응용 프로그램별로 윈도우 그룹 생성" 옵션 제어.
/// 내부적으로 `com.apple.dock expose-group-apps` 키를 읽고 쓴 뒤 Dock을 재시작한다.
@MainActor
final class DockGrouping: ObservableObject {
    static let shared = DockGrouping()

    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var lastError: String?

    private static let domain = "com.apple.dock"
    private static let key = "expose-group-apps"

    init() { refresh() }

    func refresh() {
        let out = Self.run("/usr/bin/defaults", ["read", Self.domain, Self.key])
        // 키가 없으면 macOS 기본값(꺼짐)
        isEnabled = out.status == 0 && out.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    func set(_ enabled: Bool) {
        let write = Self.run("/usr/bin/defaults", ["write", Self.domain, Self.key, "-bool", enabled ? "true" : "false"])
        guard write.status == 0 else {
            lastError = "설정 저장 실패: \(write.stderr)"
            return
        }
        _ = Self.run("/usr/bin/killall", ["Dock"])
        lastError = nil
        refresh()
    }

    func toggle() { set(!isEnabled) }

    private static func run(_ path: String, _ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        p.waitUntilExit()
        let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (p.terminationStatus, o, e)
    }
}
