import AppKit
import ApplicationServices

/// 마우스가 올라간 Dock 앱 아이콘
struct DockHover: Equatable {
    let title: String
    let bundleID: String
    let url: URL
    /// Dock이 실행 중으로 표시하는지 (아이콘 아래 점)
    let isRunning: Bool
    /// 전역 CG 좌표 (주 디스플레이 좌상단 원점)
    let iconFrame: CGRect
}

/// Dock의 손쉬운 사용 정보에서 "선택된 항목" 변화를 받아 어떤 앱 아이콘에 마우스가 있는지 알려 준다.
/// 손쉬운 사용 권한 필요. Dock 내부 구조에 기대므로, 읽지 못하면 아무것도 하지 않고 false를 돌려준다.
@MainActor
final class DockHoverMonitor {
    private let onChange: (DockHover?) -> Void
    private var observer: AXObserver?
    private var list: AXUIElement?
    private var exitSource: DispatchSourceProcess?
    private var running = false
    private var retryTask: Task<Void, Never>?

    init(onChange: @escaping (DockHover?) -> Void) { self.onChange = onChange }

    func start() {
        guard !running else { return }
        running = true
        attachWithRetry()
    }

    func stop() {
        guard running else { return }
        running = false
        retryTask?.cancel()
        retryTask = nil
        detach()
    }

    /// Dock이 재시작되면(설정 변경, 오류 등) 이전 연결은 죽으므로 다시 붙는다.
    /// Dock은 백그라운드 앱이라 NSWorkspace 실행 알림이 오지 않는다 → 프로세스 종료를 직접 지켜본다.
    private func watchExit(of pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                DockPreviewController.log.debug("Dock 종료 감지")
                self.detach()
                self.onChange(nil)
                self.attachWithRetry()
            }
        }
        source.resume()
        exitSource = source
    }

    /// 막 시작한 Dock은 목록이 아직 준비되지 않았을 수 있고, 권한을 나중에 허용할 수도 있어
    /// 처음 5초는 자주, 그 뒤로는 5초마다 다시 시도한다.
    private func attachWithRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard self?.attach() == false else { return }
                tries += 1
                try? await Task.sleep(for: .milliseconds(tries < 10 ? 500 : 5000))
            }
        }
    }

    private func attach() -> Bool {
        detach()
        guard AXIsProcessTrusted() else { return false }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .first(where: { !$0.isTerminated }) else { return false }

        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let children: [AXUIElement] = Self.value(app, kAXChildrenAttribute) ?? []
        guard let list = children.first(where: { Self.value($0, kAXRoleAttribute) == kAXListRole }) else { return false }

        var made: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<DockHoverMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.selectionChanged() }   // 메인 런루프에 붙인 소스라 항상 메인 스레드
        }
        guard AXObserverCreate(dock.processIdentifier, callback, &made) == .success, let made else { return false }
        let err = AXObserverAddNotification(made, list, kAXSelectedChildrenChangedNotification as CFString,
                                            Unmanaged.passUnretained(self).toOpaque())
        guard err == .success else { DockPreviewController.log.error("Dock 알림 등록 실패: \(err.rawValue)"); return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        observer = made
        self.list = list
        watchExit(of: dock.processIdentifier)
        DockPreviewController.log.debug("Dock 연결됨")
        return true
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        list = nil
        exitSource?.cancel()
        exitSource = nil
    }

    private func selectionChanged() { onChange(current()) }

    /// 지금 마우스가 올라가 있는 앱 아이콘. 폴더·휴지통·구분선 등은 nil.
    /// 자동 숨김이나 확대 효과로 아이콘이 움직이므로 표시 직전에 다시 읽어야 정확하다.
    func current() -> DockHover? {
        guard let list,
              let item = (Self.value(list, kAXSelectedChildrenAttribute) as [AXUIElement]?)?.first,
              Self.value(item, kAXSubroleAttribute) == "AXApplicationDockItem",
              let url: URL = Self.value(item, kAXURLAttribute),
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              let frame = Self.frame(item) else { return nil }
        return DockHover(title: Self.value(item, kAXTitleAttribute) ?? "", bundleID: bundleID, url: url,
                         isRunning: Self.value(item, "AXIsApplicationRunning") ?? false, iconFrame: frame)
    }

    private static func value<T>(_ e: AXUIElement, _ key: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size,
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }
}
