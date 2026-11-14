import AppKit

/// 시스템 설정을 열고, 사용자가 시스템 설정 창을 닫으면 우리 앱의 창(설정/권한 안내)을 다시 맨 앞으로 가져온다.
/// 메뉴바 전용 앱은 다른 앱이 닫힐 때 자동으로 앞으로 돌아오지 않고 다른 앱 창 뒤에 깔려서 "같이 꺼진" 것처럼 보이기 때문.
///
/// 창만 닫는 경우(앱은 남음)와 앱 종료 모두 잡기 위해 0.4초 간격으로 시스템 설정 창 존재 여부를 확인한다.
@MainActor
enum SystemSettingsOpener {
    nonisolated private static let bundleID = "com.apple.systempreferences"
    private static var timer: Timer?
    private static weak var returnWindow: NSWindow?
    private static var sawSettingsWindow = false
    private static var startedAt = Date()

    static func open(_ url: String) {
        returnWindow = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.level == .normal && $0.canBecomeKey }
        NSWorkspace.shared.open(URL(string: url)!)
        startWatching()
    }

    private static func startWatching() {
        sawSettingsWindow = false
        startedAt = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
    }

    private static func tick() {
        // 우리 창이 이미 닫혔거나, 너무 오래(10분) 지나면 감시 종료
        guard let w = returnWindow, w.isVisible, Date().timeIntervalSince(startedAt) < 600 else { stop(); return }

        if settingsWindowVisible() {
            sawSettingsWindow = true
        } else if sawSettingsWindow {
            stop()
            bringBack(w)
        } else if Date().timeIntervalSince(startedAt) > 10 {
            stop()   // 10초 안에 시스템 설정 창이 안 떴으면 포기
        }
    }

    private static func bringBack(_ w: NSWindow) {
        // macOS 14+ 협조적 활성화에서 activate가 거절돼도 창은 맨 앞에 오도록 orderFrontRegardless 병행
        w.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private static func stop() {
        timer?.invalidate()
        timer = nil
    }

    private static func settingsWindowVisible() -> Bool {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return list.contains {
            guard let pid = $0[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  ($0[kCGWindowLayer as String] as? Int) == 0,
                  let b = $0[kCGWindowBounds as String] as? [String: CGFloat], (b["Height"] ?? 0) > 100
            else { return false }
            return true
        }
    }
}
