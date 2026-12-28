import AppKit

/// 미리보기를 보는 동안 자동 숨김 Dock이 내려가지 않게 잠시 자동 숨김을 끈다.
///
/// 사용자의 시스템 설정을 잠깐 바꾸는 것이므로 반드시 되돌린다: 바꾸기 전에 표시를 남겨 두고,
/// 마우스가 미리보기를 벗어날 때·미리보기가 닫힐 때·앱이 종료될 때 복원한다. 강제 종료나 오류로 못 했으면 다음 실행 때 복원한다.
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

    private(set) static var holding = false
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

    /// 되돌린 뒤 다른 앱의 창을 앞으로 가져올 때 쓴다. 붙잡고 있지 않았으면 바로 실행한다.
    ///
    /// 되돌린 것이 화면 크기에 반영되기 전에 창을 가져오면, Chrome 등이 아직 Dock 자리를 뺀 화면으로 알고
    /// 꽉 찬 창을 그만큼 줄인다(실측: 반영까지 약 0.03초). 상대 앱이 늦게 알아챌 것까지 넉넉히 기다린다.
    static func end(then action: @escaping @MainActor () -> Void) {
        guard holding else { action(); return }
        end()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { action() } }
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
