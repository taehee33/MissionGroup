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
    /// 안내 패널을 클릭하면 열 앱
    private var openURL: URL?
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
            // 아이콘이 멈추기를 기다리는 동안 최소화된 창도 같이 조회한다
            async let minimized = Self.minimizedItems(bundleID: hover.bundleID)
            let icon = await self?.settledIcon(of: hover.bundleID)
            let hidden = await minimized
            guard !Task.isCancelled, let self else { return }
            self.showTask = nil   // 여기부터는 예약이 아니다
            if let icon { self.show(icon, minimized: hidden) } else { self.showFailed() }
        }
    }

    private static func minimizedItems(bundleID: String) async -> [WindowItem] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        var out: [WindowItem] = []
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            let pid = app.processIdentifier
            let found: [(id: CGWindowID, title: String, frame: CGRect)]
            if pid == myPID {
                found = NSApp.windows.filter(\.isMiniaturized).map { (CGWindowID($0.windowNumber), $0.title, $0.frame) }
            } else {
                found = await Task.detached(priority: .userInitiated) { WindowActivator.minimizedWindows(pid: pid) }.value
            }
            out += found.map {
                WindowItem(id: $0.id, title: $0.title, appName: app.localizedName ?? "", bundleID: bundleID, pid: pid,
                           frame: $0.frame, zIndex: Int.max, appIcon: app.icon, image: nil, isMinimized: true)
            }
        }
        return out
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

    private func show(_ hover: DockHover, minimized: [WindowItem]) {
        // 창 보기가 열려 있거나 무언가를 끌고 있으면 방해하지 않는다
        guard running, !OverlayController.shared.isVisible, NSEvent.pressedMouseButtons == 0 else { hide("표시 불가 상태"); return }
        var items = WindowCatalog.quickList().filter { $0.bundleID == hover.bundleID }
        // 최소화된 창은 보이는 창 뒤에
        items += minimized.filter { m in !items.contains { $0.id == m.id } }
        let icon = hover.iconFrame
        let mid = CGPoint(x: icon.midX, y: icon.midY)
        guard let screen = NSScreen.screens.first(where: { $0.cgBounds.contains(mid) }) else { hide("화면 없음"); return }
        guard !items.isEmpty else { showMessage(hover, screen: screen); return }
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in items.indices where items[i].image == nil { items[i].image = cache[items[i].id] }
        }

        hideTask?.cancel()
        hideTask = nil
        enteredPanel = false
        model.appName = items[0].appName
        model.appIcon = items[0].appIcon
        model.message = nil
        model.messageHovered = false
        model.hovered = nil
        openURL = nil
        place(items, icon: icon, screen: screen, bundleID: hover.bundleID)
        panel.orderFrontRegardless()
        watchMouse()
        Self.log.debug("표시: 창 \(items.count)개 (최소화 \(items.filter(\.isMinimized).count)개), 패널 \(NSStringFromRect(self.panel.frame), privacy: .public)")
        capture(items, icon: icon, screen: screen, bundleID: hover.bundleID)
    }

    /// 창이 없는 실행 중인 앱: 안내와 함께 클릭하면 앱을 여는 작은 패널.
    /// 실행 중이 아닌 앱은 Dock 이름표만으로 충분하므로 띄우지 않는다.
    private func showMessage(_ hover: DockHover, screen: NSScreen) {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: hover.bundleID)
        guard hover.isRunning || !apps.isEmpty else { hide("실행 중 아님"); return }
        captureTask?.cancel()
        hideTask?.cancel()
        hideTask = nil
        enteredPanel = false
        openURL = hover.url
        model.items = []
        model.hovered = nil
        model.messageHovered = false
        model.appName = apps.first?.localizedName ?? hover.title
        model.appIcon = apps.first?.icon ?? NSWorkspace.shared.icon(forFile: hover.url.path)
        if apps.contains(where: \.isHidden) {
            model.message = "숨겨진 앱"
        } else if apps.contains(where: { WindowCatalog.hasWindowOnOtherSpace(pid: $0.processIdentifier) }) {
            model.message = "다른 데스크탑에 창 있음"
        } else {
            model.message = "열린 창 없음"
        }
        place(.message(minWidth: Self.minWidth(for: model.appName)), icon: hover.iconFrame, screen: screen, bundleID: hover.bundleID)
        panel.orderFrontRegardless()
        watchMouse()
        Self.log.debug("안내 표시: \(self.model.message ?? "", privacy: .public)")
    }

    private static var options: DockPreviewLayout.Options {
        let d = UserDefaults.standard
        return .init(height: d.double(forKey: SettingsKey.dockPreviewSize),
                     maxWidth: d.double(forKey: SettingsKey.dockPreviewWidth),
                     panelWidth: d.double(forKey: SettingsKey.dockPreviewPanelWidth),
                     panelHeight: d.double(forKey: SettingsKey.dockPreviewPanelHeight))
    }

    /// 앱 이름이 잘리지 않고 뒤의 macOS 이름표까지 덮는 너비
    private static func minWidth(for name: String) -> CGFloat {
        let w = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        return min(ceil(w) + 56, 400)
    }

    private func place(_ items: [WindowItem], icon: CGRect, screen: NSScreen, bundleID: String) {
        let b = screen.cgBounds
        let edge = DockPreviewLayout.edge(icon: icon, screen: b)
        let layout = DockPreviewLayout(windows: items.map(\.frame.size),
                                       options: Self.options, minWidth: Self.minWidth(for: model.appName),
                                       edge: edge, screen: b.size)
        model.items = items
        place(layout, icon: icon, screen: screen, bundleID: bundleID)
    }

    private func place(_ layout: DockPreviewLayout, icon: CGRect, screen: NSScreen, bundleID: String) {
        let b = screen.cgBounds
        let edge = DockPreviewLayout.edge(icon: icon, screen: b)
        let f = DockPreviewLayout.panelFrame(size: layout.size, icon: icon, edge: edge, screen: b)
        model.layout = layout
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
            guard let sc = try? await WindowCatalog.shareableWindows(includeOffscreen: items.contains(where: \.isMinimized)), let self,
                  !Task.isCancelled, self.shown?.bundleID == bundleID else { return }
            // ScreenCaptureKit이 보이지 않는 창으로 판단한 것은 뺀다
            let kept = items.filter { $0.isMinimized || sc[$0.id]?.isOnScreen == true || $0.pid == myPID }
            if kept.isEmpty { self.hide("캡처할 창 없음"); return }
            if kept.count != items.count { self.place(kept, icon: icon, screen: screen, bundleID: bundleID) }

            let targets = kept.filter { $0.pid != myPID }.compactMap { i in sc[i.id].map { (i.id, $0) } }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var rest = targets[...]
                func addNext() {
                    guard let (id, window) = rest.popFirst() else { return }
                    let side = sides[id] ?? 400
                    group.addTask { (id, await WindowCatalog.captureIfVisible(window, maxSide: side)) }
                }
                for _ in 0..<6 { addNext() }
                for await (id, img) in group {
                    guard !Task.isCancelled, self.shown?.bundleID == bundleID else { group.cancelAll(); return }
                    addNext()
                    guard let i = self.model.items.firstIndex(where: { $0.id == id }) else { continue }
                    if self.model.items[i].isMinimized { Self.log.debug("최소화된 창 캡처 = \(img != nil)") }
                    guard let img else { continue }   // 이전 썸네일이나 아이콘을 그대로 둔다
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
        model.message = nil
        model.messageHovered = false
        openURL = nil
        // 닫힌 창의 썸네일은 버린다
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            let alive = WindowCatalog.allWindowIDs()   // 최소화된 창은 새로 찍지 못할 수 있어 마지막 썸네일을 남긴다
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
        if model.messageHovered { model.messageHovered = false }
        guard shown != nil else { return }
        // Dock에 묻는 것은 프로세스 간 호출이라 너무 자주 하지 않는다
        guard hideTask == nil, Date().timeIntervalSince(lastIconCheck) > 0.05 else { return }
        lastIconCheck = Date()
        if !shouldKeep() { scheduleHide() }
    }

    private func panelMouseMoved(_ p: CGPoint?) {
        guard shown != nil else { return }
        guard let p else { model.hovered = nil; model.messageHovered = false; scheduleHide(); return }
        hideTask?.cancel()
        hideTask = nil
        // 패널로 오는 길에 옆 아이콘을 스쳤어도 다른 앱으로 바뀌지 않게
        cancelPendingShow()
        if !enteredPanel { enteredPanel = true; Self.log.debug("패널에 들어옴") }
        if UserDefaults.standard.bool(forKey: SettingsKey.dockPreviewKeepDock) { DockAutoHideHold.begin() }
        if model.message != nil, !model.messageHovered { model.messageHovered = true }
        let id = model.layout.index(at: p).flatMap { model.items.indices.contains($0) ? model.items[$0].id : nil }
        if model.hovered != id { model.hovered = id }
    }

    private func panelClicked(_ p: CGPoint) {
        if let url = openURL {
            hide("앱 열기")
            // Dock 아이콘을 클릭한 것과 같다: 실행 중이면 창을 다시 열라고 알리고, 아니면 실행한다
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                Self.log.debug("앱 열기 결과: \(error == nil)")
            }
            return
        }
        guard let i = model.layout.index(at: p), model.items.indices.contains(i) else { return }
        let item = model.items[i]
        hide("창 선택")
        WindowActivator.focusInBackground(item, fromInactiveApp: true)
        if !WindowActivator.isTrusted { PermissionGuide.shared.showOnce() }
        for wait in [0.4, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == item.pid
                let visible = WindowCatalog.quickList().contains { $0.id == item.id }
                Self.log.debug("클릭 \(wait)초 뒤: 최소화였음 \(item.isMinimized), 앱이 앞 \(front), 창 보임 \(visible)")
            }
        }
    }
}
