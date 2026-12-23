import AppKit
import OSLog
import ScreenCaptureKit
import SwiftUI

/// Dock 아이콘에 마우스를 올리면 그 앱의 창 썸네일을 띄우고, 클릭한 창을 앞으로 가져온다.
/// 꺼져 있으면 Dock을 전혀 지켜보지 않는다.
@MainActor
final class DockPreviewController {
    static let shared = DockPreviewController()
    nonisolated static let log = Logger(subsystem: "io.github.taehee33.MissionGroup", category: "DockPreview")

    private lazy var monitor = DockHoverMonitor { [weak self] in self?.hoverChanged($0) }
    private let model = DockPreviewModel()
    private var running = false
    private var spaceObserver: NSObjectProtocol?
    private var mouseMonitors: [Any] = []
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?

    /// 지금 떠 있는 미리보기
    private var shown: (bundleID: String, keepZone: CGRect)?
    /// 방금 Dock에서 클릭한 앱. 클릭 직후 같은 아이콘의 알림으로 다시 뜨지 않게 한다.
    private var clicked: (bundleID: String, at: Date)?
    private var lastHover: String?
    private var enteredPanel = false
    private var lastIconCheck = Date.distantPast
    private var cache: [CGWindowID: CGImage] = [:]

    private lazy var hosting: DockPreviewHostingView = {
        let v = DockPreviewHostingView(rootView: DockPreviewView(model: model))
        v.sizingOptions = []
        v.onMove = { [weak self] in self?.panelMouseMoved($0) }
        v.onClick = { [weak self] in self?.panelClicked($0) }
        return v
    }()

    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu   // Dock과 Dock의 이름표보다 위
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = hosting
        return p
    }()

    // MARK: 켜고 끄기

    func setEnabled(_ on: Bool) {
        guard on != running else { return }
        running = on
        if on {
            monitor.start()
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.hide("데스크탑 전환") } }
        } else {
            monitor.stop()
            if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
            spaceObserver = nil
            hide()
            cache = [:]
        }
    }

    // MARK: 호버

    private func hoverChanged(_ hover: DockHover?) {
        cancelPendingShow()
        lastHover = hover?.bundleID
        guard let hover else { if shown != nil { scheduleHide() } else { hide() }; return }
        // 떠 있는 앱의 아이콘으로 돌아왔거나 확대 효과로 위치만 바뀐 것
        if shown?.bundleID == hover.bundleID { hideTask?.cancel(); hideTask = nil; return }
        if let c = clicked, c.bundleID == hover.bundleID, Date().timeIntervalSince(c.at) < 1 { return }
        clicked = nil

        watchMouse()
        showTask = Task { [weak self] in
            let delay = UserDefaults.standard.double(forKey: SettingsKey.dockPreviewDelayMs)
            try? await Task.sleep(for: .milliseconds(Int(delay)))
            let icon = await self?.settledIcon(of: hover.bundleID)
            guard !Task.isCancelled, let self else { return }
            self.showTask = nil   // 여기부터는 예약이 아니다
            if let icon { self.show(icon) } else { self.showFailed() }
        }
    }

    private func cancelPendingShow() {
        showTask?.cancel()
        showTask = nil
    }

    /// 다른 앱 아이콘 위에서 그 앱의 미리보기를 기다리는 중인지
    private func isWaitingOnIcon() -> Bool {
        guard showTask != nil, let icon = monitor.current(), icon.bundleID == lastHover else { return false }
        return Self.onIcon(icon.iconFrame)
    }

    /// 자동 숨김 Dock이 올라오는 중이면 아이콘이 계속 움직인다 → 멈출 때까지(최대 약 0.6초) 기다린 위치.
    /// 그사이 마우스가 아이콘을 벗어났으면 nil.
    private func settledIcon(of bundleID: String) async -> DockHover? {
        var last: CGRect?
        for _ in 0..<20 {
            guard !Task.isCancelled, let now = monitor.current(), now.bundleID == bundleID else { return nil }
            if let last, abs(last.minY - now.iconFrame.minY) < 1, abs(last.minX - now.iconFrame.minX) < 1 { break }
            last = now.iconFrame
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard let now = monitor.current(), now.bundleID == bundleID, Self.onIcon(now.iconFrame) else { return nil }
        return now
    }

    private func showFailed() { if shown == nil { hide() } else { scheduleHide() } }

    private static var mouse: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    private static func onIcon(_ icon: CGRect) -> Bool { icon.insetBy(dx: -8, dy: -8).contains(mouse) }

    // MARK: 표시

    private func show(_ hover: DockHover) {
        // 창 보기가 열려 있거나 무언가를 끌고 있으면 방해하지 않는다
        guard running, !OverlayController.shared.isVisible, NSEvent.pressedMouseButtons == 0 else { hide("표시 불가 상태"); return }
        var items = WindowCatalog.quickList().filter { $0.bundleID == hover.bundleID }
        let icon = hover.iconFrame
        let mid = CGPoint(x: icon.midX, y: icon.midY)
        guard !items.isEmpty, let screen = NSScreen.screens.first(where: { $0.cgBounds.contains(mid) }) else { hide("보이는 창 없음"); return }
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in items.indices where items[i].image == nil { items[i].image = cache[items[i].id] }
        }

        hideTask?.cancel()
        hideTask = nil
        enteredPanel = false
        model.appName = items[0].appName
        model.hovered = nil
        place(items, icon: icon, screen: screen, bundleID: hover.bundleID)
        panel.orderFrontRegardless()
        watchMouse()
        Self.log.debug("표시: 창 \(items.count)개, 패널 \(NSStringFromRect(self.panel.frame), privacy: .public)")
        capture(items, icon: icon, screen: screen, bundleID: hover.bundleID)
    }

    private func place(_ items: [WindowItem], icon: CGRect, screen: NSScreen, bundleID: String) {
        let b = screen.cgBounds
        let edge = DockPreviewLayout.edge(icon: icon, screen: b)
        let layout = DockPreviewLayout(windows: items.map(\.frame.size),
                                       height: UserDefaults.standard.double(forKey: SettingsKey.dockPreviewSize),
                                       edge: edge, screen: b.size)
        let f = DockPreviewLayout.panelFrame(size: layout.size, icon: icon, edge: edge, screen: b)
        model.layout = layout
        model.items = items
        // CG(위 원점) → AppKit(아래 원점)
        panel.setFrame(CGRect(x: screen.frame.minX + f.minX - b.minX, y: screen.frame.maxY - (f.minY - b.minY) - f.height,
                              width: f.width, height: f.height), display: true)
        panel.invalidateShadow()
        shown = (bundleID, DockPreviewLayout.keepZone(panel: f, edge: edge))
    }

    private func capture(_ items: [WindowItem], icon: CGRect, screen: NSScreen, bundleID: String) {
        captureTask?.cancel()
        guard WindowCatalog.hasScreenCapturePermission else { return }   // 아이콘과 제목만 보여 준다
        let myPID = ProcessInfo.processInfo.processIdentifier
        let scale = screen.backingScaleFactor * ThumbnailQuality.current.scale
        let tiles = model.layout.tiles
        let sides = Dictionary(uniqueKeysWithValues: zip(items, tiles).map { ($0.id, max(160, max($1.width, $1.height) * scale)) })
        captureTask = Task { [weak self] in
            guard let sc = try? await WindowCatalog.shareableWindows(), let self,
                  !Task.isCancelled, self.shown?.bundleID == bundleID else { return }
            // ScreenCaptureKit이 보이지 않는 창으로 판단한 것은 뺀다
            let kept = items.filter { sc[$0.id] != nil || $0.pid == myPID }
            if kept.isEmpty { self.hide("캡처할 창 없음"); return }
            if kept.count != items.count { self.place(kept, icon: icon, screen: screen, bundleID: bundleID) }

            let targets = kept.filter { $0.pid != myPID }.compactMap { i in sc[i.id].map { (i.id, $0) } }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var rest = targets[...]
                func addNext() {
                    guard let (id, window) = rest.popFirst() else { return }
                    let side = sides[id] ?? 400
                    group.addTask { (id, try? await WindowCatalog.capture(window, maxSide: side)) }
                }
                for _ in 0..<6 { addNext() }
                for await (id, img) in group {
                    guard !Task.isCancelled, self.shown?.bundleID == bundleID else { group.cancelAll(); return }
                    addNext()
                    guard let img, let i = self.model.items.firstIndex(where: { $0.id == id }) else { continue }
                    self.model.items[i].image = img
                    self.cache[id] = img
                }
            }
        }
    }

    // MARK: 숨기기

    func hide(_ reason: StaticString = "") {
        showTask?.cancel(); hideTask?.cancel(); captureTask?.cancel()
        showTask = nil; hideTask = nil; captureTask = nil
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
        DockAutoHideHold.end()
        guard shown != nil else { return }
        shown = nil
        panel.orderOut(nil)
        model.items = []
        model.hovered = nil
        // 닫힌 창의 썸네일은 버린다
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            let alive = Set(WindowCatalog.quickList().map(\.id))
            cache = cache.filter { alive.contains($0.key) }
        } else {
            cache = [:]
        }
        Self.log.debug("닫기: \(reason.description, privacy: .public)")
    }

    /// 아이콘에서 패널로 옮기다 잠깐 벗어나는 것은 봐준다
    private func scheduleHide() {
        guard hideTask == nil else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.hideTask = nil
            // 다른 앱 아이콘으로 옮겨 간 것이면 닫지 않고 그 앱의 미리보기로 바뀌게 둔다.
            // (hide는 예약된 표시까지 취소하는데, Dock은 같은 아이콘에 대해 다시 알려 주지 않아 영영 안 떴다)
            if self.isWaitingOnIcon() { return }
            if !self.shouldKeep() { self.hide("마우스 벗어남") }
        }
    }

    private func shouldKeep() -> Bool {
        guard let shown else { return false }
        if shown.keepZone.contains(Self.mouse) { return true }
        guard let icon = monitor.current(), icon.bundleID == shown.bundleID else { return false }
        return Self.onIcon(icon.iconFrame)
    }

    // MARK: 마우스

    /// macOS 27.2의 Dock은 마우스가 벗어날 때 알림을 보내지 않는다(실측).
    /// → 호버가 시작된 뒤부터 닫힐 때까지만 다른 앱 위의 마우스를 지켜본다.
    private func watchMouse() {
        guard mouseMonitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMovedOutside() }
        }) { mouseMonitors.append(m) }
        // Dock 아이콘이나 다른 곳을 클릭하면 닫는다
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clicked = self.lastHover.map { ($0, Date()) }
                self.hide("다른 곳 클릭")
            }
        }) { mouseMonitors.append(m) }
    }

    private func mouseMovedOutside() {
        // 우리 앱은 비활성이라, 패널 위에서 움직여도 앞에 있는 앱으로 간 이벤트가 여기로도 들어온다.
        // 그때 선택을 풀면 panelMouseMoved가 바로 다시 선택하면서 테두리가 깜빡인다.
        if panel.isVisible, panel.frame.contains(NSEvent.mouseLocation) { return }
        if model.hovered != nil { model.hovered = nil }
        guard shown != nil else { return }
        // Dock에 묻는 것은 프로세스 간 호출이라 너무 자주 하지 않는다
        guard hideTask == nil, Date().timeIntervalSince(lastIconCheck) > 0.05 else { return }
        lastIconCheck = Date()
        if !shouldKeep() { scheduleHide() }
    }

    private func panelMouseMoved(_ p: CGPoint?) {
        guard shown != nil else { return }
        guard let p else { model.hovered = nil; scheduleHide(); return }
        hideTask?.cancel()
        hideTask = nil
        // 패널로 오는 길에 옆 아이콘을 스쳤어도 다른 앱으로 바뀌지 않게
        cancelPendingShow()
        if !enteredPanel { enteredPanel = true; Self.log.debug("패널에 들어옴") }
        if UserDefaults.standard.bool(forKey: SettingsKey.dockPreviewKeepDock) { DockAutoHideHold.begin() }
        let id = model.layout.index(at: p).flatMap { model.items.indices.contains($0) ? model.items[$0].id : nil }
        if model.hovered != id { model.hovered = id }
    }

    private func panelClicked(_ p: CGPoint) {
        guard let i = model.layout.index(at: p), model.items.indices.contains(i) else { return }
        let item = model.items[i]
        hide("창 선택")
        WindowActivator.focusInBackground(item, fromInactiveApp: true)
        if !WindowActivator.isTrusted { PermissionGuide.shared.show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            Self.log.debug("클릭: 앱이 앞으로 옴 = \(front == item.pid)")
        }
    }
}
