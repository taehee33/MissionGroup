import AppKit
import SwiftUI

// MARK: - Model

@MainActor
final class OverlayModel: ObservableObject {
    enum State { case loading, needsPermission, ready([WindowItem]), failed(String) }
    @Published var state: State = .loading
    /// 열 때마다 증가. 이전에 열었을 때의 늦은 결과가 덮어쓰지 않게 하고, 뷰 상태(펼침 등)를 초기화하는 데 쓴다.
    @Published private(set) var generation = 0
    var onClose: () -> Void = {}
    private var loadTask: Task<Void, Never>?
    /// 닫을 때 남겨 두는 작은 썸네일. 다음에 열 때 새 캡처가 올 때까지 먼저 보여준다.
    private var thumbCache: [CGWindowID: CGImage] = [:]
    private static let cacheSide: CGFloat = 200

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

        // 1) 창 목록은 동기로 바로 → 패널이 뜨는 첫 프레임부터 타일 배치
        var items = WindowCatalog.quickList()
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in items.indices { items[i].image = thumbCache[items[i].id] }
        }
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
            if case .ready(let cur) = self.state {
                let kept = cur.filter { sc[$0.id] != nil }
                if kept.count != cur.count { self.state = .ready(kept) }
            }
            let targets = items.compactMap { i in sc[i.id].map { (id: i.id, window: $0, side: sides[i.id] ?? 900) } }

            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var next = 0
                func addNext() {
                    guard next < targets.count else { return }
                    let t = targets[next]; next += 1
                    group.addTask { (t.id, try? await WindowCatalog.capture(t.window, maxSide: t.side)) }
                }
                for _ in 0..<Self.maxConcurrentCaptures { addNext() }
                for await (id, img) in group {
                    guard gen == self.generation, !Task.isCancelled else { group.cancelAll(); return }
                    addNext()
                    if let img { self.enqueue(id, img, gen: gen) }
                }
            }
        }
    }

    private static let maxConcurrentCaptures = 8
    private var pendingImages: [CGWindowID: CGImage] = [:]
    private var flushScheduled = false

    private func enqueue(_ id: CGWindowID, _ img: CGImage, gen: Int) {
        pendingImages[id] = img
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                guard gen == self.generation, case .ready(var items) = self.state else { return }
                for i in items.indices { if let img = self.pendingImages[items[i].id] { items[i].image = img } }
                self.pendingImages = [:]
                self.state = .ready(items)
            }
        }
    }

    /// 화면에 그려질 타일 크기(픽셀)에 맞춰 캡처 해상도를 정한다. 필요 이상으로 크게 찍지 않도록.
    private static func thumbnailSides(for items: [WindowItem]) -> [CGWindowID: CGFloat] {
        var out: [CGWindowID: CGFloat] = [:]
        let quality = ThumbnailQuality.current.scale
        for screen in NSScreen.screens {
            let b = screen.cgBounds
            let groups = items.filter { b.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.groupedByApp()
            let cells = GridLayout.rects(for: groups.map { $0.windows[0].frame.size }, in: screen.frame.size, padding: 90, gap: 56)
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
        onClose()
        WindowActivator.focus(item)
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

    var isVisible: Bool { shown }

    init() {
        model.onClose = { [weak self] in self?.close() }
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
        model.reload()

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
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
            active.forEach { $0.animator().alphaValue = 1 }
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
        let closing = panels.values.filter { $0.isVisible }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
            closing.forEach { $0.animator().alphaValue = 0 }
        }) { [weak self] in
            MainActor.assumeIsolated {
                // 닫히는 도중 다시 열렸으면 숨기지 않는다
                guard let self, !self.shown else { return }
                closing.forEach { $0.orderOut(nil) }
                self.model.clear()
            }
        }
    }

    private func panel(for screen: NSScreen, isPrimary: Bool) -> OverlayPanel {
        let root = OverlayView(model: model, displayBounds: screen.cgBounds, isPrimary: isPrimary)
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

// MARK: - Views

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    let displayBounds: CGRect
    let isPrimary: Bool
    @AppStorage(SettingsKey.blurBackground) private var blur = true
    @AppStorage(SettingsKey.blurAmount) private var blurAmount = SettingsKey.defaultBlurAmount

    var body: some View {
        ZStack {
            Group {
                if blur {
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
                let items = all.filter { displayBounds.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                if items.isEmpty {
                    if isPrimary { Text("열린 창이 없습니다").font(.title2).foregroundStyle(.white.opacity(0.8)) }
                } else {
                    ExposeView(items: items, onSelect: model.activate, onDismiss: model.onClose)
                        .id(model.generation)   // 새로 열 때 펼침/호버 상태 초기화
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
