import AppKit
import SwiftUI

@MainActor
final class DockPreviewModel: ObservableObject {
    @Published var appName = ""
    @Published var items: [WindowItem] = []
    @Published var layout = DockPreviewLayout(windows: [], height: 100, edge: .bottom, screen: .zero)
    @Published var hovered: CGWindowID?
}

struct DockPreviewView: View {
    @ObservedObject var model: DockPreviewModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 6) {
                if let icon = model.items.first?.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                }
                Text(model.appName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .frame(width: max(0, model.layout.size.width - DockPreviewLayout.padding * 2), height: 16)
            .offset(x: DockPreviewLayout.padding, y: DockPreviewLayout.padding - 2)

            ForEach(Array(zip(model.items, model.layout.tiles)), id: \.0.id) { item, rect in
                tile(item, rect)
            }
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func tile(_ item: WindowItem, _ rect: CGRect) -> some View {
        let on = item.id == model.hovered
        let title = item.title.isEmpty ? item.appName : item.title
        let image = item.image == nil ? rect.size : DockPreviewLayout.imageSize(window: item.frame.size, tile: rect.size)
        return VStack(spacing: 0) {
            thumbnail(item)
                .frame(width: image.width, height: image.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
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
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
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
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick(location(event)) }
}
