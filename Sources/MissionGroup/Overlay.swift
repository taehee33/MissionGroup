import AppKit
import SwiftUI
import ScreenCaptureKit

// MARK: - Model

@MainActor
final class OverlayModel: ObservableObject {
    enum State { case loading, needsPermission, ready([WindowItem]), failed(String) }
    @Published var state: State = .loading
    /// 열 때마다 증가. 이전에 열었을 때의 늦은 결과가 덮어쓰지 않게 하고, 뷰 상태(펼침 등)를 초기화하는 데 쓴다.
    @Published private(set) var generation = 0
    /// false = 타일이 실제 창 위치에 있음, true = 격자 자리에 도착. 이 값이 바뀌면서 창이 스르르 움직인다.
    @Published var settled = true
    /// 진짜 창 ↔ 썸네일 넘겨받기 시간. 출발·도착 순간(타일이 실제 창에 정확히 겹친 때)에 패널 전체를 이만큼 페이드.
    /// 타일과 배경을 따로 투명하게 하면 둘 다 반투명한 순간 배경이 창 영역에 비쳐 깜빡이므로,
    /// 패널 창 자체의 투명도(WindowServer가 합성)로 한 번에 넘긴다.
    static let handoff: TimeInterval = 0.08
    /// 패널 전체 페이드 (컨트롤러가 채움)
    var onReveal: () -> Void = {}
    /// 닫는 중 → 늦게 온 출발 신호(대비 타이머 등)로 다시 펼쳐지지 않게
    private var closing = false
    /// 클릭해서 고른 창 (닫힐 때 맨 위로 날아가게)
    @Published var selectedID: CGWindowID?
    /// 미션 컨트롤처럼 빠르게 출발해서 부드럽게 멈추는, 튕김 없는 곡선
    static let moveDuration: TimeInterval = 0.38
    /// 처음부터 끝까지 고르게 가속·감속 (앞쪽에서 휙 튀어나가지 않도록)
    static let moveAnimation = Animation.timingCurve(0.3, 0.05, 0.2, 1, duration: moveDuration)
    /// 이 시각까지는 움직이는 중 → 썸네일 교체·캡처를 미뤄 버벅임 방지
    private var motionUntil = Date.distantPast
    var isMoving: Bool { Date() < motionUntil }
    /// 움직이는 동안 true. 이때는 마우스 호버로 그룹이 펼쳐지는 등 배치가 바뀌지 않게 막는다.
    @Published private(set) var moving = false

    private func beginMotion() {
        motionUntil = Date().addingTimeInterval(Self.moveDuration)
        moving = true
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.moveDuration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation, !self.isMoving else { return }
                self.moving = false
            }
        }
    }
    static var movesWindows: Bool { UserDefaults.standard.bool(forKey: SettingsKey.windowMotion) }

    /// 격자 자리로 이동 시작. 타일이 실제 창 위치에 그려진 첫 프레임이 화면에 나간 뒤에 불러야 움직임이 보인다.
    func settleIfNeeded(force: Bool = false) {
        guard !settled, !closing else { return }
        // 썸네일이 없는 창은 실제 자리에서 날아올 수 없어(투명) 패널이 덮는 순간 그 창이 통째로 사라졌다 나타났다.
        // 그래서 모든 창 썸네일이 준비될 때까지 출발을 잠깐 미룬다 (첫 캡처는 보통 수십 ms, 최대 flyDeadline까지)
        if !force, Date() < flyDeadline, case .ready(let items) = state,
           items.contains(where: { $0.image == nil }) { return }
        beginMotion()
        withAnimation(Self.moveAnimation) { settled = true }
        // 출발 직후 아직 거의 안 움직였을 때 진짜 창 → 썸네일로 넘겨받기 (패널 페이드 인)
        onReveal()
    }

    /// 창 타일이 없는 화면(빈 화면 등)에서도 배경은 나타나도록 하는 대비책
    func settleFallback(after delay: TimeInterval) {
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation else { return }
                self.settleIfNeeded(force: true)
            }
        }
    }
    /// 썸네일을 기다려 줄 수 있는 한도
    static let flyWait: TimeInterval = 0.3
    private var flyDeadline = Date.distantPast

    /// 닫을 때 실제 창 자리로 되돌아가기. 실제 창 자리에 도착하면 `arrived`.
    /// (패널 페이드 아웃은 컨트롤러가 도착 후에 한다 → 어긋난 썸네일과 진짜 창이 겹쳐 보이지 않음)
    func unsettle(arrived: @escaping () -> Void) {
        closing = true
        beginMotion()
        withAnimation(Self.moveAnimation, completionCriteria: .logicallyComplete) {
            settled = false
        } completion: {
            arrived()
        }
    }
    var onClose: () -> Void = {}
    private var loadTask: Task<Void, Never>?
    /// 닫을 때 남겨 두는 작은 썸네일. 다음에 열 때 새 캡처가 올 때까지 먼저 보여준다.
    private var thumbCache: [CGWindowID: CGImage] = [:]
    /// 날아가는 동안 확대돼 보이므로 너무 작으면 흐림 → 600px (창 20개 ≈ 20MB)
    private static let cacheSide: CGFloat = 600

    func reload() {
        guard WindowCatalog.hasScreenCapturePermission else {
            WindowCatalog.requestScreenCapturePermission()
            state = .needsPermission
            return
        }
        generation += 1
        let gen = generation
        loadTask?.cancel()
        pendingImages = [:]
        selectedID = nil
        settled = !Self.movesWindows
        closing = false
        flyDeadline = Date().addingTimeInterval(Self.flyWait)

        // 1) 창 목록은 동기로 바로 → 패널이 뜨는 첫 프레임부터 타일 배치
        var items = WindowCatalog.quickList()
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in items.indices where items[i].image == nil { items[i].image = thumbCache[items[i].id] }
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        // 지금 없는 창의 캐시는 버림
        let ids = Set(items.map(\.id))
        thumbCache = thumbCache.filter { ids.contains($0.key) }
        state = .ready(items)
        let sides = Self.thumbnailSides(for: items)

        // 2) 썸네일은 앞쪽 창부터 병렬 캡처, 도착하는 대로 프레임 단위로 묶어서 반영
        loadTask = Task { [weak self] in
            guard let sc = try? await WindowCatalog.shareableWindows() else { return }
            guard let self, gen == self.generation else { return }
            // ScreenCaptureKit이 보이지 않는 창으로 판단한 것은 제외
            // (움직이는 중에 빼면 타일 배치가 통째로 바뀌며 깜빡이므로 끝난 뒤에)
            while self.isMoving { try? await Task.sleep(for: .milliseconds(20)) }
            guard gen == self.generation else { return }
            if case .ready(let cur) = self.state {
                let kept = cur.filter { sc[$0.id] != nil || $0.pid == myPID }
                if kept.count != cur.count { self.state = .ready(kept) }
            }
            let targets = items.filter { $0.pid != myPID }.compactMap { i in sc[i.id].map { (id: i.id, window: $0, side: sides[i.id] ?? 900) } }
            // 이전 썸네일이 있는 창은 움직임이 끝난 뒤 캡처 (캡처가 GPU·WindowServer를 같이 써서 애니메이션이 끊김)
            let uncached = targets.filter { t in !items.contains { $0.id == t.id && $0.image != nil } }
            let cached = targets.filter { t in !uncached.contains { $0.id == t.id } }

            @MainActor func run(_ list: [(id: CGWindowID, window: SCWindow, side: CGFloat)]) async -> Bool {
                await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                    var next = 0
                    func addNext() {
                        guard next < list.count else { return }
                        let t = list[next]; next += 1
                        group.addTask { (t.id, try? await WindowCatalog.capture(t.window, maxSide: t.side)) }
                    }
                    for _ in 0..<Self.maxConcurrentCaptures { addNext() }
                    for await (id, img) in group {
                        guard gen == self.generation, !Task.isCancelled else { group.cancelAll(); return false }
                        addNext()
                        if let img { self.enqueue(id, img, gen: gen) }
                    }
                    return true
                }
            }
            guard await run(uncached) else { return }
            while self.isMoving { try? await Task.sleep(for: .milliseconds(30)) }
            guard gen == self.generation else { return }
            _ = await run(cached)
        }
    }

    nonisolated private static let maxConcurrentCaptures = 8
    private var pendingImages: [CGWindowID: CGImage] = [:]
    private var flushScheduled = false

    private func enqueue(_ id: CGWindowID, _ img: CGImage, gen: Int) {
        pendingImages[id] = img
        scheduleFlush(gen: gen)
    }

    private func scheduleFlush(gen: Int) {
        guard !flushScheduled else { return }
        flushScheduled = true
        // 움직이는 중이면 끝난 뒤에 한꺼번에 반영
        let wait = max(1.0 / 60, motionUntil.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                guard gen == self.generation else { return }
                if self.isMoving { self.scheduleFlush(gen: gen); return }
                guard case .ready(var items) = self.state else { return }
                for i in items.indices { if let img = self.pendingImages[items[i].id] { items[i].image = img } }
                self.pendingImages = [:]
                self.state = .ready(items)
                // 출발 대기 중이었으면, 썸네일이 실제 창 자리에 그려진 다음 런루프에서 출발
                if !self.settled {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, gen == self.generation else { return }
                            self.settleIfNeeded()
                        }
                    }
                }
            }
        }
    }

    /// 화면에 그려질 타일 크기(픽셀)에 맞춰 캡처 해상도를 정한다. 필요 이상으로 크게 찍지 않도록.
    private static func thumbnailSides(for items: [WindowItem]) -> [CGWindowID: CGFloat] {
        var out: [CGWindowID: CGFloat] = [:]
        let quality = ThumbnailQuality.current.scale
        let displays = DisplayArea.current
        for screen in NSScreen.screens {
            let b = screen.cgBounds
            let groups = items.onDisplay(screen.displayID, among: displays).groupedByApp()
            let cells = MissionLayout.rects(for: groups, origin: b.origin, in: screen.frame.size)
            for (g, cell) in zip(groups, cells) {
                let side = max(160, ceil(min(900, max(cell.width, cell.height) * screen.backingScaleFactor) * quality))
                for w in g.windows { out[w.id] = side }
            }
        }
        return out
    }

    /// 닫힌 뒤 썸네일을 메모리에서 비운다 (다음에 열 때 어차피 새로 캡처)
    func clear() {
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache), case .ready(let items) = state {
            let shots = items.compactMap { i in i.image.map { (i.id, $0) } }
            thumbCache = [:]
            let side = Self.cacheSide
            Task.detached(priority: .utility) {
                var small: [CGWindowID: CGImage] = [:]
                for (id, img) in shots { if let s = Self.downscale(img, maxSide: side) { small[id] = s } }
                let done = small
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    // 그사이 다시 열어 새로 찍은 게 있으면 그걸 우선
                    for (id, s) in done where self.thumbCache[id] == nil { self.thumbCache[id] = s }
                }
            }
        } else {
            thumbCache = [:]
        }
        loadTask?.cancel()
        loadTask = nil
        generation += 1   // 진행 중이던 캡처 결과가 늦게 도착해도 무시
        pendingImages = [:]
        state = .loading
    }

    nonisolated private static func downscale(_ img: CGImage, maxSide: CGFloat) -> CGImage? {
        let w = CGFloat(img.width), h = CGFloat(img.height)
        let f = min(1, maxSide / max(w, h))
        if f >= 1 { return img }
        let W = max(1, Int(w * f)), H = max(1, Int(h * f))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        return ctx.makeImage()
    }

    func activate(_ item: WindowItem) {
        selectedID = item.id
        onClose()
        // 손쉬운 사용(AX) 호출은 상대 앱 응답을 기다리느라 수십 ms 걸릴 수 있다.
        // 메인 스레드에서 하면 닫기 애니메이션 시작이 그만큼 밀리고 중간에 끊긴다 → 백그라운드에서.
        WindowActivator.focusInBackground(item)
        if !WindowActivator.isTrusted { PermissionGuide.shared.show() }
    }
}

// MARK: - Panel

final class OverlayPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// 모니터마다 패널 하나씩. 각 패널은 그 모니터에 있는 창만 보여준다.
/// 패널과 SwiftUI 호스팅 뷰는 한 번 만들어 재사용한다 (열 때마다 새로 만들면 느림).
@MainActor
final class OverlayController {
    static let shared = OverlayController()

    private var panels: [CGDirectDisplayID: OverlayPanel] = [:]
    private let model = OverlayModel()
    private var resignObserver: NSObjectProtocol?
    private var shown = false

    /// 열기·닫기마다 증가. 닫는 도중 다시 열면(또 닫으면) 이전 닫기의 늦은 콜백과 대비 타이머가 끼어들지 못하게 한다.
    private var session = 0

    var isVisible: Bool { shown }
    /// 닫히는 애니메이션이 끝나 패널이 완전히 치워질 때까지 true
    var isOnScreen: Bool { shown || panels.values.contains { $0.isVisible } }

    /// 지금 열려 있는 패널들
    private var activePanels: [OverlayPanel] = []

    init() {
        model.onClose = { [weak self] in self?.close() }
        model.onReveal = { [weak self] in
            guard let self, self.shown else { return }
            let panels = self.activePanels
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = OverlayModel.handoff
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panels.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    func toggle() { isVisible ? close() : show() }

    /// 시작 시 패널을 미리 만들어 첫 표시를 빠르게
    func prepare() {
        for screen in NSScreen.screens { _ = panel(for: screen, isPrimary: false) }
    }

    func show() {
        guard !shown else { return }
        // 화면 기록 권한이 없으면 빈 화면 대신 안내 창
        guard WindowCatalog.hasScreenCapturePermission else {
            PermissionGuide.shared.show()
            return
        }
        shown = true
        session += 1
        DockPreviewController.shared.hide()
        model.reload()
        // 바탕화면을 아직 못 찍었으면 다시 시도 (다음에 열 때부터 보임)
        if NSScreen.screens.contains(where: { Wallpaper.images[$0.displayID] == nil }) { Wallpaper.refresh() }

        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let ids = Set(screens.map(\.displayID))
        // 분리된 모니터의 패널 정리
        for (id, p) in panels where !ids.contains(id) { p.orderOut(nil); panels[id] = nil }

        NSApp.activate(ignoringOtherApps: true)
        var active: [OverlayPanel] = []
        for screen in screens {
            let isPrimary = NSMouseInRect(mouse, screen.frame, false)
            let p = panel(for: screen, isPrimary: isPrimary)
            active.append(p)
            p.alphaValue = 0
            if isPrimary { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
        }
        if !active.contains(where: { $0.isKeyWindow }) { active.first?.makeKeyAndOrderFront(nil) }
        activePanels = active
        if OverlayModel.movesWindows {
            // 창 이동 애니메이션: 타일은 실제 창 자리에서 출발.
            // 패널을 투명한 채로 먼저 새 첫 프레임(실제 창 자리)을 그려 두고, 출발 신호(settleIfNeeded)와 함께
            // 패널 전체를 짧게 페이드 인한다. (먼저 보이게 하면 지난번 마지막 화면이 한 프레임 빤짝 보임)
            active.forEach { $0.contentView?.layoutSubtreeIfNeeded(); $0.displayIfNeeded() }
            // 실제 출발 신호는 ExposeView가 첫 프레임을 그린 뒤 보냄. 타일이 없는 화면용 대비책만 여기서.
            model.settleFallback(after: OverlayModel.flyWait)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
                active.forEach { $0.animator().alphaValue = 1 }
            }
        }

        // 다른 앱으로 포커스가 넘어가면 닫기
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        }
    }

    func close() {
        guard shown else { return }
        shown = false
        session += 1
        let current = session
        let closing = panels.values.filter { $0.isVisible }
        var finished = false
        let finish = { [weak self] in
            // 애니메이션 완료 / 대비 타이머 중 먼저 온 쪽만
            guard !finished else { return }
            finished = true
            // 닫히는 도중 다시 열렸으면(그 뒤 또 닫혔어도) 이 닫기는 무효
            guard let self, self.session == current else { return }
            // 숨기기 전에 완전히 투명하게 → 다음에 열 때 이번 마지막 화면이 남아 보이지 않게
            closing.forEach { $0.alphaValue = 0; $0.orderOut(nil) }
            self.model.clear()
            Wallpaper.refresh()   // 닫혀 있는 동안 바탕화면을 다시 찍어 둔다
        }
        if OverlayModel.movesWindows {
            // 타일이 실제 창 자리로 돌아가 정확히 겹치면 페이드 없이 패널을 치운다 (밑에 진짜 창이 그대로 있음)
            // 타일이 실제 창 자리에 정확히 도착한 뒤, 패널 전체를 짧게 페이드 아웃 → 밑의 진짜 창으로 넘겨준다.
            // 패널 창 투명도로 페이드하면 화면 = a·(타일) + (1-a)·(진짜 창) 이라 배경이 창 위에 비치지 않는다.
            let selected = model.selectedID
            let fadeOut = { [weak self] in
                // 그사이 다시 열렸으면 새로 열린 패널을 투명하게 만들지 않는다
                guard let self, self.session == current else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = OverlayModel.handoff
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    closing.forEach { $0.animator().alphaValue = 0 }
                }) {
                    MainActor.assumeIsolated { finish() }
                }
            }
            model.unsettle {
                MainActor.assumeIsolated {
                    // 고른 창이 실제로 맨 앞에 올라온 뒤에 페이드한다.
                    // (앱 활성화·창 올리기는 비동기라 늦을 수 있음 → 그 전에 페이드하면 고른 창 자리에
                    //  뒤에 있던 다른 창이 잠깐 비쳐 보이며 깜빡였다. 녹화로 확인)
                    Self.waitUntilFront(selected, deadline: Date().addingTimeInterval(0.5), then: fadeOut)
                }
            }
            // 혹시 완료 콜백이 안 오는 경우 대비
            DispatchQueue.main.asyncAfter(deadline: .now() + OverlayModel.moveDuration + OverlayModel.handoff + 0.9) {
                MainActor.assumeIsolated { finish() }
            }
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
            closing.forEach { $0.animator().alphaValue = 0 }
        }) {
            MainActor.assumeIsolated { finish() }
        }
    }

    /// `id` 창이 일반 창들 중 맨 앞이 될 때까지 한 프레임 간격으로 확인 (최대 deadline까지)
    private static func waitUntilFront(_ id: CGWindowID?, deadline: Date, then action: @escaping () -> Void) {
        guard let id, Date() < deadline else { action(); return }
        // 다른 앱 창을 골랐으면 우리 앱이 비활성으로 바뀐 것까지 확인
        // (아직 활성인 채로 패널을 치우면 AppKit이 우리 설정 창을 대신 앞으로 올린다)
        let ours = NSApp.windows.contains { $0.windowNumber == Int(id) }
        if frontmostNormalWindow() == id && (ours || !NSApp.isActive) { action(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
            MainActor.assumeIsolated { waitUntilFront(id, deadline: deadline, then: action) }
        }
    }

    /// 현재 화면에서 가장 앞에 있는 일반(레이어 0) 창 번호
    private static func frontmostNormalWindow() -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list where (info[kCGWindowLayer as String] as? Int) == 0 {
            if let bd = info[kCGWindowBounds as String] as? NSDictionary,
               let f = CGRect(dictionaryRepresentation: bd), f.width < 80 || f.height < 60 { continue }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
        return nil
    }

    private func panel(for screen: NSScreen, isPrimary: Bool) -> OverlayPanel {
        let root = OverlayView(model: model, displayID: screen.displayID, displayBounds: screen.cgBounds,
                               displays: DisplayArea.current, isPrimary: isPrimary)
        if let p = panels[screen.displayID] {
            if p.frame != screen.frame { p.setFrame(screen.frame, display: false) }
            (p.contentView as? NSHostingView<OverlayView>)?.rootView = root
            return p
        }
        let p = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        p.setFrame(screen.frame, display: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        // NSPanel은 기본적으로 앱이 비활성화되는 순간 바로 숨는다 → 창을 고르면(다른 앱 활성화)
        // 돌아가는 애니메이션 없이 팍 사라졌다. 끝까지 애니메이션한 뒤 직접 치운다.
        p.hidesOnDeactivate = false
        p.alphaValue = 0
        p.onCancel = { [weak self] in self?.close() }
        p.contentView = NSHostingView(rootView: root)
        panels[screen.displayID] = p
        return p
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// 전역 CG 좌표(주 디스플레이 좌상단 원점) 기준 화면 영역 — SCWindow.frame과 같은 좌표계
    var cgBounds: CGRect {
        CGDisplayBounds(displayID)
    }
}

/// 창을 화면에 배정할 때 쓰는 디스플레이 영역 (전역 CG 좌표)
struct DisplayArea {
    let id: CGDirectDisplayID
    let bounds: CGRect

    @MainActor static var current: [DisplayArea] {
        NSScreen.screens.map { DisplayArea(id: $0.displayID, bounds: $0.cgBounds) }
    }

    /// 창과 가장 많이 겹치는 화면. 중심점으로 정하면 중심이 모든 화면 밖인 창이 일부가 보여도 빠진다.
    /// 똑같이 겹치면 앞의 화면, 어디와도 겹치지 않으면 nil → 한 창은 많아야 한 화면에만 배정된다.
    static func best(for frame: CGRect, among displays: [DisplayArea]) -> CGDirectDisplayID? {
        var best: (id: CGDirectDisplayID, area: CGFloat)?
        for d in displays {
            let r = d.bounds.intersection(frame)
            let area = r.width * r.height   // 겹치지 않으면 크기 0
            if area > (best?.area ?? 0) { best = (d.id, area) }
        }
        return best?.id
    }
}

extension Array where Element == WindowItem {
    /// `id` 화면에 배정된 창만 (순서 유지)
    func onDisplay(_ id: CGDirectDisplayID, among displays: [DisplayArea]) -> [WindowItem] {
        filter { DisplayArea.best(for: $0.frame, among: displays) == id }
    }
}

// MARK: - Views

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    let displayID: CGDirectDisplayID
    let displayBounds: CGRect
    /// 열 때의 전체 화면 구성 (창마다 어느 화면에 보일지 정하는 데 씀)
    let displays: [DisplayArea]
    let isPrimary: Bool
    @AppStorage(SettingsKey.showWallpaper) private var showWallpaper = true
    @AppStorage(SettingsKey.blurBackground) private var blur = true
    @AppStorage(SettingsKey.blurAmount) private var blurAmount = SettingsKey.defaultBlurAmount

    var body: some View {
        ZStack {
            Group {
                if showWallpaper, let wp = Wallpaper.images[displayID] {
                    // 미션 컨트롤처럼 창 뒤에 바탕화면이 보이게 (살짝 어둡게)
                    ZStack {
                        Image(decorative: wp, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: displayBounds.width, height: displayBounds.height)
                            .clipped()
                        Color.black.opacity(0.2)
                    }
                } else if blur {
                    // 블러 레이어의 투명도로 강도 조절 (0 = 블러 없음, 1 = 최대)
                    ZStack {
                        Color.black.opacity(0.35 * (1 - blurAmount))
                        VisualEffectBackground().opacity(blurAmount)
                        Color.black.opacity(0.25)
                    }
                } else {
                    Color.black.opacity(0.55)
                }
            }
            // 배경은 타일과 같은 짧은 넘겨받기 타이밍으로만 나타나고 사라진다.
            // 이동 내내 서서히 바꾸면 밑에 있는 진짜 창이 비쳐서 창이 두 벌로 보이며 빤짝임.
            .contentShape(Rectangle())
            .onTapGesture { model.onClose() }

            switch model.state {
            case .loading:
                if isPrimary { ProgressView().controlSize(.large) }
            case .needsPermission:
                if isPrimary { PermissionPrompt() }
            case .failed(let msg):
                if isPrimary {
                    Text("창 목록을 가져오지 못했습니다\n\(msg)").multilineTextAlignment(.center).foregroundStyle(.white)
                }
            case .ready(let all):
                let items = all.onDisplay(displayID, among: displays)
                if items.isEmpty {
                    if isPrimary { Text("열린 창이 없습니다").font(.title2).foregroundStyle(.white.opacity(0.8)) }
                } else {
                    ExposeView(items: items, origin: displayBounds.origin,
                               settled: model.settled, moving: model.moving,
                               selectedID: model.selectedID,
                               onSelect: model.activate, onDismiss: model.onClose)
                        .id(model.generation)   // 새로 열 때 펼침/호버 상태 초기화
                        .onAppear {
                            // 이 시점엔 타일이 실제 창 자리로 렌더 트리에 들어가 있음 → 다음 런루프에서 출발하면 거기서부터 움직인다
                            DispatchQueue.main.async { model.settleIfNeeded() }
                        }
                }
            }
        }
        .ignoresSafeArea()
    }
}

struct PermissionPrompt: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.dashed.badge.record").font(.system(size: 44))
            Text("화면 기록 권한이 필요합니다").font(.title2.bold())
            Text("시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서\nMissionGroup을 켠 뒤 앱을 다시 실행해 주세요.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("설정 열기") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            }
            .controlSize(.large)
        }
        .padding(32)
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .fullScreenUI
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Layout

enum GridLayout {
    /// 모든 셀이 같은 크기인 격자. 열 개수는 썸네일이 가장 크게 나오는 값으로 선택.
    static func rects(for sizes: [CGSize], in bounds: CGSize, padding: CGFloat = 60, gap: CGFloat = 28, labelH: CGFloat = 30) -> [CGRect] {
        let n = sizes.count
        guard n > 0 else { return [] }
        let avgAspect = sizes.reduce(0) { $0 + $1.width / max($1.height, 1) } / CGFloat(n)
        let W = bounds.width - padding * 2, H = bounds.height - padding * 2

        var best = (cols: 1, score: CGFloat(0))
        for cols in 1...n {
            let rows = Int(ceil(Double(n) / Double(cols)))
            let cw = (W - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let ch = (H - gap * CGFloat(rows - 1)) / CGFloat(rows) - labelH
            guard cw > 0, ch > 0 else { continue }
            let thumbW = min(cw, ch * avgAspect)
            if thumbW > best.score { best = (cols, thumbW) }
        }

        let cols = best.cols
        let rows = Int(ceil(Double(n) / Double(cols)))
        let cw = (W - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let ch = (H - gap * CGFloat(rows - 1)) / CGFloat(rows)
        // 셀을 썸네일 크기에 맞게 줄여 화면 중앙에 모음
        let cellW = min(cw, best.score)
        let cellH = min(ch, best.score / avgAspect + labelH)
        let totalH = cellH * CGFloat(rows) + gap * CGFloat(rows - 1)
        let top = (bounds.height - totalH) / 2

        return (0..<n).map { i in
            let r = i / cols, c = i % cols
            let inRow = (r == rows - 1) ? n - r * cols : cols   // 마지막 줄은 가운데 정렬
            let rowW = cellW * CGFloat(inRow) + gap * CGFloat(inRow - 1)
            let left = (bounds.width - rowW) / 2
            return CGRect(x: left + CGFloat(c) * (cellW + gap), y: top + CGFloat(r) * (cellH + gap), width: cellW, height: cellH)
        }
    }
}
