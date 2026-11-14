import AppKit

/// 시스템 설정을 열고, 사용자가 시스템 설정을 닫으면 우리 앱의 창(설정/권한 안내)을 다시 앞으로 가져온다.
/// 메뉴바 전용 앱은 다른 앱이 닫힐 때 자동으로 앞으로 돌아오지 않아서 창이 닫힌 것처럼 보이기 때문.
@MainActor
enum SystemSettingsOpener {
    nonisolated private static let bundleID = "com.apple.systempreferences"
    private static var observers: [NSObjectProtocol] = []
    private static weak var returnWindow: NSWindow?

    static func open(_ url: String) {
        // 지금 앞에 있는 우리 창을 기억
        returnWindow = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey && $0.level == .normal }
        NSWorkspace.shared.open(URL(string: url)!)
        watch()
    }

    private static func watch() {
        guard observers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter

        // 시스템 설정 앱이 종료되면 → 복귀
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == bundleID else { return }
            MainActor.assumeIsolated { comeBack() }
        })

        // 창만 닫고 앱은 남아 있는 경우: 다른 앱이 활성화될 때 시스템 설정 창이 남아 있는지 확인
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier != bundleID,
                  app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated {
                if !systemSettingsHasWindow() { comeBack() }
            }
        })
    }

    private static func comeBack() {
        stopWatching()
        guard let w = returnWindow, w.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private static func stopWatching() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    private static func systemSettingsHasWindow() -> Bool {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return list.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
    }
}
