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
    /// 앱 안의 고정 순서 (nil = 최근에 쓴 순서)
    private var order: WindowOrder?
    /// 방금 Dock에서 클릭한 앱. 클릭 직후 같은 아이콘의 알림으로 다시 뜨지 않게 한다.
    private var clicked: (bundleID: String, at: Date)?
    private var lastHover: String?
    private var enteredPanel = false
    private var lastIconCheck = Date.distantPast
    private var followTask: Task<Void, Never>?
    /// 떠 있는 미리보기가 붙어 있는 아이콘 위치
    private var shownIcon = CGRect.zero
    /// 표시할 때마다 1씩 늘어난다. 늦게 온 조회 결과가 지금 떠 있는 미리보기의 것인지 가린다.
    private var showCount = 0
    /// Dock이 다 올라왔을 때 아이콘과 화면 가장자리의 간격
    private var restGap: [DockEdge: CGFloat] = [:]
    private var hoverStart = ContinuousClock.now
    /// 메뉴 막대 앱의 타이머는 App Nap으로 밀릴 수 있어, 호버 중에만 막아 둔다
    private var activity: NSObjectProtocol?
    private var cache: [CGWindowID: CGImage] = [:]

    private lazy var hosting: DockPreviewHostingView = {
        let v = DockPreviewHostingView(rootView: DockPreviewView(model: model))
        v.sizingOptions = []
        v.onMove = { [weak self] in self?.panelMouseMoved($0) }
        v.onClick = { [weak self] in self?.panelReleased($0) }
        v.onDrag = { [weak self] in self?.panelDragged(from: $0, to: $1) }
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
            hosting.layoutSubtreeIfNeeded()   // 첫 표시가 늦지 않게 뷰를 미리 만든다
            _ = panel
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
        if shown?.bundleID == hover.bundleID {
            // Dock이 늦게 알려 줘서 마우스는 이미 떠났을 수도 있다
            if shouldKeep() { hideTask?.cancel(); hideTask = nil } else { scheduleHide() }
            return
        }
        if let c = clicked, c.bundleID == hover.bundleID, Date().timeIntervalSince(c.at) < 1 { return }
        clicked = nil

        watchMouse()
        hoverStart = .now
        showTask = Task { [weak self] in
            let delay = max(0, Int(UserDefaults.standard.double(forKey: SettingsKey.dockPreviewDelayMs)))
            // 준비(창 조회)는 기다리는 시간의 마지막 100ms에 겹쳐서 한다. 지나가기만 한 아이콘에는 일을 시키지 않는다.
            let lead = min(delay, Self.prefetchLeadMs)
            if delay > lead { try? await Task.sleep(for: .milliseconds(delay - lead), tolerance: .zero) }
            guard !Task.isCancelled else { return }
            let minimized = Task { await Self.minimizedItems(bundleID: hover.bundleID) }
            let shareable = WindowCatalog.hasScreenCapturePermission
                ? Task { try? await WindowCatalog.shareableWindows() } : nil
            if lead > 0 { try? await Task.sleep(for: .milliseconds(lead), tolerance: .zero) }
            guard !Task.isCancelled else { return }

            let icon = await self?.settledIcon(of: hover.bundleID)
            // 최소화된 창은 상대 앱이 답해야 알 수 있다. 바쁜 앱이면 보이는 창부터 띄우고 나중에 덧붙인다.
            var hidden = await Self.value(of: minimized, withinMs: 30)
            if hidden == nil, !WindowCatalog.quickList().contains(where: { $0.bundleID == hover.bundleID }) {
                hidden = await minimized.value   // 보이는 창이 없으면 "열린 창 없음"인지 확실해야 한다
            }
            guard !Task.isCancelled, let self else { return }
            self.showTask = nil   // 여기부터는 예약이 아니다
            guard let icon else { self.showFailed(); return }
            self.show(icon, minimized: hidden ?? [], shareable: shareable)
            if hidden == nil { self.addMinimized(await minimized.value, bundleID: hover.bundleID, shownBy: self.showCount) }
        }
    }

    private static let prefetchLeadMs = 100

    /// 제한 시간 안에 끝나면 그 값, 아니면 nil. 작업은 취소하지 않고 계속 둔다.
    private static func value<T: Sendable>(of task: Task<T, Never>, withinMs ms: Int) async -> T? {
        let (stream, out) = AsyncStream<T?>.makeStream()
        Task { out.yield(await task.value) }
        let timeout = Task { try? await Task.sleep(for: .milliseconds(ms), tolerance: .zero); out.yield(nil) }
        defer { timeout.cancel(); out.finish() }
        for await v in stream { return v }
        return nil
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
        return Self.onIcon(raised(icon.iconFrame))
    }

    /// 자동 숨김 Dock이 올라오는 중이면 다 올라올 때까지(최대 약 0.6초) 기다린 위치.
    /// 그사이 마우스가 아이콘을 벗어났으면 nil.
    ///
    /// Dock이 붙은 쪽 가장자리와의 간격만 본다: 확대 효과를 켜면 마우스를 움직이는 내내 아이콘의 위치와 크기가
    /// 바뀌어서, 전체 위치가 멈추기를 기다리면 마우스를 멈출 때까지 뜨지 않는다.
    /// 다 올라왔을 때의 간격을 기억해 두고, 다음부터는 올라오는 중이어도 기다리지 않고 멈출 위치를 미리 계산한다
    /// (실측: 올라오는 데 약 0.3초). 남은 오차와 확대는 `followIcon`이 맞춘다.
    private func settledIcon(of bundleID: String) async -> DockHover? {
        let deadline = ContinuousClock.now + .milliseconds(600)
        var last: CGFloat?
        while !Task.isCancelled, let now = monitor.current(), now.bundleID == bundleID {
            let late = ContinuousClock.now >= deadline
            if let (edge, gap) = Self.edgeGap(now.iconFrame) {
                // 막 올라오기 시작할 때는 아주 느려 멈춘 것처럼 보인다 → 화면 안에 다 들어온 뒤에만 멈춘 것으로 본다
                let still = gap >= 0 && last.map { abs($0 - gap) < 0.5 } ?? false
                if still, restGap[edge] == nil { restGap[edge] = gap }
                if restGap[edge] != nil || late {
                    var hover = now
                    hover.iconFrame = raised(now.iconFrame)
                    return Self.onIcon(hover.iconFrame) ? hover : nil
                }
                last = gap
            } else if late { return nil }
            try? await Task.sleep(for: .milliseconds(8), tolerance: .zero)
        }
        return nil
    }

    /// Dock이 올라오는 중이면 다 올라왔을 때의 아이콘 위치. 그 간격을 아직 모르면 그대로.
    private func raised(_ icon: CGRect) -> CGRect {
        guard let (edge, gap) = Self.edgeGap(icon), let rest = restGap[edge], gap < rest else { return icon }
        switch edge {
        case .bottom: return icon.offsetBy(dx: 0, dy: gap - rest)
        case .left: return icon.offsetBy(dx: rest - gap, dy: 0)
        case .right: return icon.offsetBy(dx: gap - rest, dy: 0)
        }
    }

    /// 아이콘과 Dock이 붙은 화면 가장자리 사이. 올라오기 전의 아이콘은 화면 밖(다른 모니터 안일 수도 있음)이라
    /// 마우스가 있는 화면을 먼저 본다.
    private static func edgeGap(_ icon: CGRect) -> (DockEdge, CGFloat)? {
        let m = mouse
        guard let b = (NSScreen.screens.first { $0.cgBounds.contains(m) } ?? screen(of: icon))?.cgBounds else { return nil }
        let edge = DockPreviewLayout.edge(icon: icon, screen: b)
        return (edge, DockPreviewLayout.edgeGap(icon: icon, edge: edge, screen: b))
    }

    private static func screen(of icon: CGRect) -> NSScreen? {
        let mid = CGPoint(x: icon.midX, y: icon.midY)
        return NSScreen.screens.first { $0.cgBounds.contains(mid) }
    }

    private func showFailed() { if shown == nil { hide() } else { scheduleHide() } }

    private static var mouse: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    private static func onIcon(_ icon: CGRect) -> Bool { icon.insetBy(dx: -8, dy: -8).contains(mouse) }

    // MARK: 표시

    private func show(_ hover: DockHover, minimized: [WindowItem], shareable: Task<[CGWindowID: SCWindow]?, Never>?) {
        // 창 보기가 열려 있거나 무언가를 끌고 있으면 방해하지 않는다
        guard running, !OverlayController.shared.isVisible, NSEvent.pressedMouseButtons == 0 else { hide("표시 불가 상태"); return }
        var items = WindowCatalog.quickList().filter { $0.bundleID == hover.bundleID }
        // 최소화된 창은 보이는 창 뒤에
        items += minimized.filter { m in !items.contains { $0.id == m.id } }
        order = WindowOrder.load()
        items = order?.arrange(items) ?? items
        let icon = hover.iconFrame
        guard let screen = Self.screen(of: icon) else { hide("화면 없음"); return }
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
        shownIcon = icon
        showCount += 1
        place(items, screen: screen, bundleID: hover.bundleID)
        panel.orderFrontRegardless()
        watchMouse()
        followIcon(screen: screen, bundleID: hover.bundleID)
        Self.log.debug("표시 +\(self.sinceHover)ms: 창 \(items.count)개 (최소화 \(items.filter(\.isMinimized).count)개), 패널 \(NSStringFromRect(self.panel.frame), privacy: .public)")
        capture(items, screen: screen, bundleID: hover.bundleID, shareable: shareable)
    }

    /// 마우스가 아이콘에 올라간 뒤 지난 시간 (로그용)
    private var sinceHover: Int { Int((ContinuousClock.now - hoverStart) / .milliseconds(1)) }

    /// 늦게 답한 앱의 최소화된 창을 떠 있는 미리보기 뒤에 덧붙인다.
    /// 이미 패널에서 고르는 중이면 썸네일이 밀려 잘못 누를 수 있으므로 그대로 둔다.
    private func addMinimized(_ found: [WindowItem], bundleID: String, shownBy count: Int) {
        guard shown?.bundleID == bundleID, showCount == count, !enteredPanel, model.message == nil,
              let screen = Self.screen(of: shownIcon) else { return }
        var new = found.filter { m in !model.items.contains { $0.id == m.id } }
        guard !new.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in new.indices where new[i].image == nil { new[i].image = cache[new[i].id] }
        }
        let items = order?.arrange(model.items + new) ?? model.items + new
        place(items, screen: screen, bundleID: bundleID)
        capture(items, screen: screen, bundleID: bundleID, shareable: nil)
    }

    /// Dock이 올라오거나 확대 효과로 아이콘이 커지는 도중에 띄웠으면, 아이콘이 멈출 때까지 잠깐(최대 약 0.8초) 패널을 따라 붙인다.
    private func followIcon(screen: NSScreen, bundleID: String) {
        followTask?.cancel()
        followTask = Task { [weak self] in
            var still = 0
            var last = CGRect.null
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(16), tolerance: .zero)
                guard !Task.isCancelled, let self, self.shown?.bundleID == bundleID, !self.enteredPanel,
                      let icon = self.monitor.current(), icon.bundleID == bundleID else { return }
                let now = icon.iconFrame
                still = Self.near(now, last) ? still + 1 : 0
                last = now
                let done = still >= 6
                // 멈췄으면 그 간격이 맞는 값이다 (Dock 크기를 바꿨을 수 있음)
                if done, let (edge, gap) = Self.edgeGap(now), gap >= 0 { self.restGap[edge] = gap }
                let target = self.raised(now)
                if !Self.near(target, self.shownIcon) {
                    self.shownIcon = target
                    self.movePanel(screen: screen, bundleID: bundleID)
                }
                if done { return }
            }
        }
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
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
        shownIcon = hover.iconFrame
        showCount += 1
        place(.message(minWidth: Self.minWidth(for: model.appName)), screen: screen, bundleID: hover.bundleID)
        panel.orderFrontRegardless()
        watchMouse()
        followIcon(screen: screen, bundleID: hover.bundleID)
        Self.log.debug("안내 표시 +\(self.sinceHover)ms: \(self.model.message ?? "", privacy: .public)")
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

    private func place(_ items: [WindowItem], screen: NSScreen, bundleID: String) {
        let b = screen.cgBounds
        let edge = DockPreviewLayout.edge(icon: shownIcon, screen: b)
        let layout = DockPreviewLayout(windows: items.map(\.frame.size),
                                       options: Self.options, minWidth: Self.minWidth(for: model.appName),
                                       edge: edge, screen: b.size)
        model.items = items
        place(layout, screen: screen, bundleID: bundleID)
    }

    private func place(_ layout: DockPreviewLayout, screen: NSScreen, bundleID: String) {
        model.layout = layout
        movePanel(screen: screen, bundleID: bundleID)
        panel.invalidateShadow()
    }

    /// 지금 배치의 패널을 `shownIcon` 옆에 놓는다
    private func movePanel(screen: NSScreen, bundleID: String) {
        let b = screen.cgBounds
        let edge = DockPreviewLayout.edge(icon: shownIcon, screen: b)
        let f = DockPreviewLayout.panelFrame(size: model.layout.size, icon: shownIcon, edge: edge, screen: b)
        // CG(위 원점) → AppKit(아래 원점)
        panel.setFrame(CGRect(x: screen.frame.minX + f.minX - b.minX, y: screen.frame.maxY - (f.minY - b.minY) - f.height,
                              width: f.width, height: f.height), display: true)
        shown = (bundleID, DockPreviewLayout.keepZone(panel: f, edge: edge))
    }

    /// shareable: 표시하기 전에 미리 조회해 둔 창 목록. 최소화된 창은 들어 있지 않다.
    private func capture(_ items: [WindowItem], screen: NSScreen, bundleID: String,
                         shareable: Task<[CGWindowID: SCWindow]?, Never>?) {
        captureTask?.cancel()
        guard WindowCatalog.hasScreenCapturePermission else { return }   // 아이콘과 제목만 보여 준다
        let myPID = ProcessInfo.processInfo.processIdentifier
        let scale = screen.backingScaleFactor * ThumbnailQuality.current.scale
        let tiles = model.layout.tiles
        let sides = Dictionary(uniqueKeysWithValues: zip(items, tiles).map { ($0.id, max(160, max($1.width, $1.height) * scale)) })
        captureTask = Task { [weak self] in
            let offscreen = items.contains(where: \.isMinimized)
            var ready: [CGWindowID: SCWindow]?
            if !offscreen { ready = await shareable?.value }
            // 미리 조회한 뒤에 생긴 창이 있으면 다시 조회한다
            if ready == nil || items.contains(where: { ready?[$0.id] == nil && $0.pid != myPID }) {
                ready = try? await WindowCatalog.shareableWindows(includeOffscreen: offscreen)
            }
            guard let sc = ready, let self,
                  !Task.isCancelled, self.shown?.bundleID == bundleID else { return }
            // ScreenCaptureKit이 보이지 않는 창으로 판단한 것은 뺀다
            let kept = self.model.items.filter { $0.isMinimized || sc[$0.id]?.isOnScreen == true || $0.pid == myPID }
            if kept.isEmpty { self.hide("캡처할 창 없음"); return }
            if kept.count != items.count { self.place(kept, screen: screen, bundleID: bundleID) }

            let targets = kept.filter { $0.pid != myPID }.compactMap { i in sc[i.id].map { (i.id, $0) } }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var rest = targets[...]
                func addNext() {
                    guard let (id, window) = rest.popFirst() else { return }
                    let side = sides[id] ?? 400
                    group.addTask { (id, await WindowCatalog.captureIfVisible(window, maxSide: side)) }
                }
                var first = true
                for _ in 0..<6 { addNext() }
                for await (id, img) in group {
                    guard !Task.isCancelled, self.shown?.bundleID == bundleID else { group.cancelAll(); return }
                    addNext()
                    guard let i = self.model.items.firstIndex(where: { $0.id == id }) else { continue }
                    if self.model.items[i].isMinimized { Self.log.debug("최소화된 창 캡처 = \(img != nil)") }
                    guard let img else { continue }   // 이전 썸네일이나 아이콘을 그대로 둔다
                    self.model.items[i].image = img
                    if first { first = false; Self.log.debug("첫 썸네일 +\(self.sinceHover)ms") }
                    self.cache[id] = img
                }
            }
        }
    }

    // MARK: 숨기기

    func hide(_ reason: StaticString = "") {
        showTask?.cancel(); hideTask?.cancel(); captureTask?.cancel(); followTask?.cancel()
        showTask = nil; hideTask = nil; captureTask = nil; followTask = nil
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        DockAutoHideHold.end()
        guard shown != nil else { return }
        shown = nil
        panel.orderOut(nil)
        if model.drag != nil { model.drag = nil; order?.save() }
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
        guard hideTask == nil, model.drag == nil else { return }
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
        return Self.onIcon(raised(icon.iconFrame))
    }

    // MARK: 마우스

    /// macOS 27.2의 Dock은 마우스가 벗어날 때 알림을 보내지 않는다(실측).
    /// → 호버가 시작된 뒤부터 닫힐 때까지만 다른 앱 위의 마우스를 지켜본다.
    private func watchMouse() {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Dock 미리보기")
        }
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
        // 자동 숨김을 끈 채로 Dock 아이콘을 클릭하면 Chrome 등이 꽉 찬 창을 Dock 높이만큼 줄인다.
        // 클릭할 때 되돌리면 늦을 수 있으니 패널을 벗어나자마자 되돌린다. (Dock 위의 마우스가 Dock을 붙잡아 준다)
        if model.drag == nil { DockAutoHideHold.end() }
        if model.hovered != nil { model.hovered = nil }
        if model.messageHovered { model.messageHovered = false }
        guard shown != nil else { return }
        // Dock에 묻는 것은 프로세스 간 호출이라 너무 자주 하지 않는다
        guard hideTask == nil, Date().timeIntervalSince(lastIconCheck) > 0.05 else { return }
        lastIconCheck = Date()
        if !shouldKeep() { scheduleHide() }
    }

    private func panelMouseMoved(_ p: CGPoint?) {
        guard shown != nil, model.drag == nil else { return }
        guard let p else {
            DockAutoHideHold.end()
            model.hovered = nil; model.messageHovered = false; scheduleHide(); return
        }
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

    /// 순서 고정이 켜져 있으면 썸네일을 끌어 자리를 바꾼다
    private func panelDragged(from start: CGPoint, to p: CGPoint) {
        guard shown != nil, order != nil, model.message == nil, model.items.count > 1 else { return }
        if model.drag == nil {
            guard let i = model.layout.index(at: start), model.items.indices.contains(i) else { return }
            model.drag = WindowDrag(id: model.items[i].id, rect: model.layout.tiles[i], at: start)
            model.hovered = model.items[i].id
        }
        guard var d = model.drag, let bundleID = shown?.bundleID, let screen = Self.screen(of: shownIcon) else { return }
        d.point = p
        let hit = zip(model.items, model.layout.tiles).first { $0.0.id != d.id && DockPreviewLayout.hitArea($0.1).contains(p) }?.0.id
        let target = d.target(over: hit)
        model.drag = d
        if let target {
            order?.move(d.id, to: target, in: model.items)
            let items = order?.arrange(model.items) ?? model.items
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { place(items, screen: screen, bundleID: bundleID) }
        }
    }

    private func panelReleased(_ p: CGPoint) {
        guard model.drag != nil else { panelClicked(p); return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.drag = nil }
        order?.save()
        panelMouseMoved(hosting.bounds.contains(p) ? p : nil)
    }

    private func panelClicked(_ p: CGPoint) {
        if let url = openURL {
            DockAutoHideHold.end {
                // Dock 아이콘을 클릭한 것과 같다: 실행 중이면 창을 다시 열라고 알리고, 아니면 실행한다
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                    Self.log.debug("앱 열기 결과: \(error == nil)")
                }
            }
            hide("앱 열기")
            return
        }
        guard let i = model.layout.index(at: p), model.items.indices.contains(i) else { return }
        let item = model.items[i]
        let held = DockAutoHideHold.holding
        DockAutoHideHold.end {
            WindowActivator.focusInBackground(item, fromInactiveApp: true)
            if held { WindowActivator.restoreHeightIfShrunk(item) }
        }
        hide("창 선택")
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
