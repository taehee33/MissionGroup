import AppKit
import SwiftUI

@MainActor
final class DockPreviewModel: ObservableObject {
    @Published var appName = ""
    @Published var appIcon: NSImage?
    /// 창이 없는 앱의 안내 문구. nil이면 썸네일을 보여 준다.
    @Published var message: String?
    @Published var messageHovered = false
    @Published var items: [WindowItem] = []
    @Published var layout = DockPreviewLayout.message()
    @Published var hovered: CGWindowID?
    /// 끌어서 옮기는 중인 창
    @Published var drag: WindowDrag?
}

struct DockPreviewView: View {
    @ObservedObject var model: DockPreviewModel
    @AppStorage(SettingsKey.dockPreviewMarkRecent) private var markRecent = true

    var body: some View {
        let recentID = markRecent ? model.items.mostRecentID : nil
        ZStack(alignment: .topLeading) {
            HStack(spacing: 6) {
                if let icon = model.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                }
                Text(model.appName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .frame(width: max(0, model.layout.size.width - DockPreviewLayout.padding * 2), height: 16)
            .offset(x: DockPreviewLayout.padding, y: DockPreviewLayout.padding - 2)

            if let message = model.message {
                VStack(spacing: 3) {
                    Text(message).font(.system(size: 12))
                    Text("클릭하면 앱 열기").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(width: model.layout.size.width, height: model.layout.size.height - DockPreviewLayout.padding * 2 - 18)
                .offset(y: DockPreviewLayout.padding + 18)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }

            ForEach(Array(zip(model.items, model.layout.tiles)), id: \.0.id) { item, rect in
                tile(item, model.drag.map { $0.id == item.id ? $0.moved(rect) : rect } ?? rect, recent: item.id == recentID)
                    .zIndex(model.drag?.id == item.id ? 1 : 0)
            }
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(
            model.messageHovered ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: model.messageHovered ? 2 : 1))
    }

    private func tile(_ item: WindowItem, _ rect: CGRect, recent: Bool) -> some View {
        let on = item.id == model.hovered
        let title = item.title.isEmpty ? item.appName : item.title
        let image = item.image == nil ? rect.size : DockPreviewLayout.imageSize(window: item.frame.size, tile: rect.size)
        return VStack(spacing: 0) {
            thumbnail(item)
                .frame(width: image.width, height: image.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(item.isMinimized && !on ? 0.6 : 1)
                .overlay(alignment: .topLeading) { if item.isMinimized { minimizedBadge } }
                .overlay { if recent { RecentMark(colorKey: SettingsKey.dockPreviewRecentColor, cornerRadius: 6, ring: !on, fontSize: 10) } }
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: on ? 3 : 0))
                .frame(width: rect.width, height: rect.height)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(on ? .primary : .secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: rect.width, height: DockPreviewLayout.titleH, alignment: .bottom)
        }
        .offset(x: rect.minX, y: rect.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.isMinimized ? "\(title), 최소화됨" : recent ? "\(title), 최근에 쓴 창" : title)
        .accessibilityAddTraits(.isButton)
    }

    /// macOS 창의 노란 최소화 버튼과 같은 모양
    private var minimizedBadge: some View {
        Image(systemName: "minus")
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(Color(red: 0.60, green: 0.34, blue: 0.07))
            .frame(width: 16, height: 16)
            .background(Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)))
            .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
            .padding(5)
    }

    @ViewBuilder private func thumbnail(_ item: WindowItem) -> some View {
        if let img = item.image {
            Image(decorative: img, scale: 1).resizable()
        } else {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.08))
                .overlay {
                    if let icon = item.appIcon { Image(nsImage: icon).resizable().frame(width: 32, height: 32).opacity(0.6) }
                }
        }
    }
}

/// 우리 앱이 비활성인 채로도 마우스 이동과 첫 클릭을 받는 호스팅 뷰.
/// (SwiftUI 버튼·호버는 비활성 앱의 패널에서 첫 클릭을 놓치거나 반응하지 않을 수 있다)
final class DockPreviewHostingView: NSHostingView<DockPreviewView> {
    var onMove: (CGPoint?) -> Void = { _ in }
    var onClick: (CGPoint) -> Void = { _ in }
    /// (누른 곳, 지금 위치)
    var onDrag: (CGPoint, CGPoint) -> Void = { _, _ in }
    private var pressed: CGPoint?
    private var dragging = false
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    /// 좌상단 원점의 패널 안 좌표
    private func location(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseEntered(with event: NSEvent) { onMove(location(event)) }
    override func mouseMoved(with event: NSEvent) { onMove(location(event)) }
    override func mouseExited(with event: NSEvent) { onMove(nil) }
    override func mouseDown(with event: NSEvent) { pressed = location(event) }
    override func mouseDragged(with event: NSEvent) {
        let p = location(event)
        guard let pressed, hypot(p.x - pressed.x, p.y - pressed.y) >= 6 || dragging else { return }
        dragging = true
        onDrag(pressed, p)
    }
    override func mouseUp(with event: NSEvent) {
        pressed = nil
        dragging = false
        onClick(location(event))
    }
}
