import AppKit

/// 미리보기를 보는 동안 자동 숨김 Dock이 내려가지 않게 잠시 자동 숨김을 끈다.
///
/// 사용자의 시스템 설정을 잠깐 바꾸는 것이므로 반드시 되돌린다: 바꾸기 전에 표시를 남겨 두고,
/// 미리보기가 닫힐 때·앱이 종료될 때 복원한다. 강제 종료나 오류로 못 했으면 다음 실행 때 복원한다.
/// 비공개 함수(CoreDock)를 쓰며, 찾지 못하면 아무것도 하지 않는다.
@MainActor
enum DockAutoHideHold {
    private typealias GetFn = @convention(c) () -> Bool
    private typealias SetFn = @convention(c) (Bool) -> Void

    private static let functions: (get: GetFn, set: SetFn)? = {
        let all = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let g = dlsym(all, "CoreDockGetAutoHideEnabled"),
              let s = dlsym(all, "CoreDockSetAutoHideEnabled") else { return nil }
        return (unsafeBitCast(g, to: GetFn.self), unsafeBitCast(s, to: SetFn.self))
    }()

    private static var holding = false
    private static var termSource: DispatchSourceSignal?

    static func begin() {
        guard !holding, let f = functions, f.get() else { return }   // 원래 꺼져 있으면 할 일이 없다
        holding = true
        UserDefaults.standard.set(true, forKey: SettingsKey.dockPreviewRestoreAutoHide)
        f.set(false)
    }

    static func end() {
        guard holding else { return }
        holding = false
        functions?.set(true)
        UserDefaults.standard.removeObject(forKey: SettingsKey.dockPreviewRestoreAutoHide)
    }

    /// 앱 시작 시 한 번: 지난번에 되돌리지 못한 설정을 복원하고, kill(SIGTERM)로 꺼질 때도 되돌리게 한다.
    static func prepare() {
        if UserDefaults.standard.bool(forKey: SettingsKey.dockPreviewRestoreAutoHide) {
            functions?.set(true)
            UserDefaults.standard.removeObject(forKey: SettingsKey.dockPreviewRestoreAutoHide)
        }
        guard termSource == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { end(); exit(0) } }
        s.resume()
        termSource = s
    }
}
