import AppKit
import SwiftUI

// MARK: - Model

@MainActor
final class OverlayModel: ObservableObject {
    enum State { case loading, needsPermission, ready([WindowItem]), failed(String) }
    @Published var state: State = .loading
    var onClose: () -> Void = {}

    func reload() {
        guard WindowCatalog.hasScreenCapturePermission else {
            WindowCatalog.requestScreenCapturePermission()
            state = .needsPermission
            return
        }
        state = .loading
        Task {
            do { state = .ready(try await WindowCatalog.load()) }
            catch { state = .failed(error.localizedDescription) }
        }
    }

    func activate(_ item: WindowItem) {
        // M2: 해당 앱을 앞으로. 특정 창 raise는 M4(손쉬운 사용 API)에서.
        NSRunningApplication(processIdentifier: item.pid)?.activate()
        onClose()
    }
}

// MARK: - Panel

final class OverlayPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

@MainActor
final class OverlayController {
    static let shared = OverlayController()

    private var panel: OverlayPanel?
    private let model = OverlayModel()
    private var resignObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? close() : show() }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(screen.frame, display: false)

        model.onClose = { [weak self] in self?.close() }
        model.reload()

        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 }) {
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> OverlayPanel {
        let p = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.onCancel = { [weak self] in self?.close() }
        p.contentView = NSHostingView(rootView: OverlayView(model: model))
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: p, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        return p
    }
}

// MARK: - Views

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        ZStack {
            VisualEffectBackground()
                .overlay(Color.black.opacity(0.25))
                .contentShape(Rectangle())
                .onTapGesture { model.onClose() }

            switch model.state {
            case .loading:
                ProgressView().controlSize(.large)
            case .needsPermission:
                PermissionPrompt()
            case .failed(let msg):
                Text("창 목록을 가져오지 못했습니다\n\(msg)").multilineTextAlignment(.center).foregroundStyle(.white)
            case .ready(let items) where items.isEmpty:
                Text("열린 창이 없습니다").font(.title2).foregroundStyle(.white.opacity(0.8))
            case .ready(let items):
                WindowGrid(items: items, onSelect: model.activate)
            }
        }
        .ignoresSafeArea()
    }
}

struct WindowGrid: View {
    let items: [WindowItem]
    let onSelect: (WindowItem) -> Void

    var body: some View {
        GeometryReader { geo in
            let rects = GridLayout.rects(for: items.map { $0.frame.size }, in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    WindowTile(item: item, onSelect: { onSelect(item) })
                        .frame(width: rects[i].width, height: rects[i].height)
                        .position(x: rects[i].midX, y: rects[i].midY)
                }
            }
        }
    }
}

struct WindowTile: View {
    let item: WindowItem
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if let img = item.image {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.1))
                        .aspectRatio(item.frame.width / item.frame.height, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: hovering ? 3 : 0))
            .shadow(color: .black.opacity(0.35), radius: hovering ? 18 : 10, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                if let icon = item.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(item.title.isEmpty ? item.appName : item.title)
                    .lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(hovering ? 0.55 : 0.3)))
        }
        .scaleEffect(hovering ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onSelect)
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
