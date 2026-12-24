import AppKit
import ScreenCaptureKit
import SwiftUI

/// 창 보기 위쪽에 보이는 데스크탑 줄의 내용. 지금 데스크탑의 창은 창 보기 것을 그대로 쓰고,
/// 다른 데스크탑의 창만 여기서 작게 찍는다.
@MainActor
final class DesktopStripModel: ObservableObject {
    struct Window: Identifiable {
        let id: CGWindowID
        let frame: CGRect   // 전역 좌표
        let pid: pid_t
    }

    @Published private(set) var desktops: [CGDirectDisplayID: [Desktop]] = [:]
    /// 다른 데스크탑의 창 (데스크탑 번호 → 앞에서 뒤 순서)
    @Published private(set) var windows: [Int: [Window]] = [:]
    /// 닫아도 남겨 두어 다음에 열 때 먼저 보여 준다 (작은 그림이라 가볍다)
    @Published private(set) var images: [CGWindowID: CGImage] = [:]
    private var task: Task<Void, Never>?

    static var enabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.showDesktops) }

    /// 열 때. 목록은 바로 읽고, 그림은 여는 움직임을 방해하지 않게 `ready` 뒤에 찍는다.
    func load(displays: [DisplayArea], ready: @escaping () async -> Void) {
        task?.cancel()
        desktops = Self.enabled ? Desktops.current() : [:]
        guard !desktops.isEmpty else {
            windows = [:]
            images = [:]
            return
        }
        windows = Self.windows(on: desktops.values.flatMap { $0 }.filter { !$0.isCurrent })
        let ids = Set(windows.values.joined().map(\.id))
        images = images.filter { ids.contains($0.key) }
        guard !ids.isEmpty else { return }

        var sides: [CGWindowID: CGFloat] = [:]
        for d in displays {
            let f = DesktopStrip.thumbHeight(d.bounds.height) / d.bounds.height * d.scale
            for desktop in desktops[d.id] ?? [] {
                for w in windows[desktop.id] ?? [] { sides[w.id] = max(w.frame.width, w.frame.height) * f }
            }
        }
        task = Task { [weak self] in
            await ready()
            guard !Task.isCancelled, let sc = try? await WindowCatalog.shareableWindows(includeOffscreen: true) else { return }
            for (id, side) in sides {
                guard !Task.isCancelled, let w = sc[id] else { continue }
                // 투명하게 찍히는 보이지 않는 창은 nil → 그리지 않는다
                let img = await WindowCatalog.captureIfVisible(w, maxSide: side)
                guard let self, !Task.isCancelled else { return }
                self.images[id] = img
            }
        }
    }

    func stop() { task?.cancel() }

    private static func windows(on others: [Desktop]) -> [Int: [Window]] {
        guard !others.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        let myPID = ProcessInfo.processInfo.processIdentifier   // 우리 창은 ScreenCaptureKit이 찍지 못한다
        let all = list.compactMap { info -> Window? in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bd = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bd),
                  frame.width >= 80, frame.height >= 60 else { return nil }
            return Window(id: id, frame: frame, pid: pid)
        }
        return Dictionary(uniqueKeysWithValues: others.map { d in
            let ids = Desktops.windowIDs(on: d.id)
            return (d.id, all.filter { ids.contains($0.id) })
        })
    }
}

/// 한 모니터의 데스크탑 줄
struct DesktopStrip: View {
    let desktops: [Desktop]
    let display: DisplayArea
    /// 지금 데스크탑의 창 (앞에서 뒤 순서)
    let currentItems: [WindowItem]
    @ObservedObject var model: DesktopStripModel
    let onPick: (Desktop) -> Void
    let onAdd: () -> Void
    let onRemove: (Desktop) -> Void

    private static let gap: CGFloat = 24, below: CGFloat = 32

    static func thumbHeight(_ screen: CGFloat) -> CGFloat { min(110, max(64, screen * 0.095)) }

    /// 줄 전체 높이. notch: 화면 위쪽에서 비워 둘 높이
    static func height(screen: CGFloat, notch: CGFloat) -> CGFloat {
        top(notch) + thumbHeight(screen) + below
    }
    private static func top(_ notch: CGFloat) -> CGFloat { notch > 0 ? notch + 8 : 16 }

    var body: some View {
        let h = Self.thumbHeight(display.bounds.height)
        let full = h * display.bounds.width / display.bounds.height
        // 많으면 화면 안에 들어오도록 줄인다
        let n = CGFloat(desktops.count + 1)   // 끝의 추가 칸까지
        let w = min(full, (display.bounds.width - Self.gap * (n + 1)) / n)
        // 미션 컨트롤처럼 마지막 하나와 전체 화면 앱은 지울 수 없다
        let removable = desktops.filter { $0.number != nil }.count > 1
        HStack(alignment: .bottom, spacing: Self.gap) {
            ForEach(desktops) { d in
                DesktopTile(label: d.number.map { desktops.count == 1 ? "데스크탑" : "데스크탑 \($0)" } ?? app(of: d)?.localizedName ?? "전체 화면",
                            isCurrent: d.isCurrent, onPick: { onPick(d) },
                            onRemove: removable && d.number != nil ? { onRemove(d) } : nil) {
                    preview(d, width: w)
                }
            }
            AddDesktopTile(width: w, height: w * display.bounds.height / display.bounds.width, onAdd: onAdd)
        }
        .padding(.top, Self.top(display.notch))
        .frame(width: display.bounds.width, height: display.strip, alignment: .top)
        .background { Color.black.opacity(0.35).allowsHitTesting(false) }
    }

    /// 전체 화면 데스크탑을 차지한 앱
    private func app(of d: Desktop) -> NSRunningApplication? {
        let pid = d.isCurrent ? currentItems.first?.pid : model.windows[d.id]?.first?.pid
        return pid.flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    private func preview(_ d: Desktop, width: CGFloat) -> some View {
        let f = width / display.bounds.width
        let shown: [(id: CGWindowID, frame: CGRect, image: CGImage)] = d.isCurrent
            ? currentItems.compactMap { i in i.image.map { (i.id, i.frame, $0) } }
            : (model.windows[d.id] ?? []).compactMap { w in model.images[w.id].map { (w.id, w.frame, $0) } }
        return ZStack(alignment: .topLeading) {
            if !d.isFullScreen, let wp = Wallpaper.images[display.id] {
                Image(decorative: wp, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: width, height: display.bounds.height * f)
            } else {
                Color(white: 0.12)
            }
            ForEach(shown.reversed(), id: \.id) { w in
                Image(decorative: w.image, scale: 1).resizable().interpolation(.medium)
                    .frame(width: w.frame.width * f, height: w.frame.height * f)
                    .offset(x: (w.frame.minX - display.bounds.minX) * f, y: (w.frame.minY - display.bounds.minY) * f)
            }
        }
        .frame(width: width, height: display.bounds.height * f, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            // 화면에 없는 전체 화면 창은 macOS가 찍어 주지 않는다(-3811) → 앱 아이콘으로 대신
            if d.isFullScreen, shown.isEmpty, let icon = app(of: d)?.icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 44, height: 44)
            }
        }
    }
}

/// 데스크탑 목록 끝의 추가 칸. 데스크탑과 같은 크기의 빈 화면에 +
private struct AddDesktopTile: View {
    let width: CGFloat, height: CGFloat
    let onAdd: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        VStack(spacing: 6) {
            shape.fill(.white.opacity(hovering ? 0.22 : 0.1))
                .overlay(shape.strokeBorder(.white.opacity(hovering ? 0.8 : 0.4), style: StrokeStyle(lineWidth: hovering ? 2 : 1, dash: [6, 4])))
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .regular))
                        .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                }
                .frame(width: width, height: height)
            Text("추가")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                .lineLimit(1)
                .fixedSize()
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onAdd)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("데스크탑 추가")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onAdd)
    }
}

private struct DesktopTile<Preview: View>: View {
    let label: String
    let isCurrent: Bool
    let onPick: () -> Void
    /// nil이면 지울 수 없음
    let onRemove: (() -> Void)?
    @ViewBuilder let preview: Preview
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            preview
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isCurrent ? Color.accentColor : .white.opacity(hovering ? 0.8 : 0.2), lineWidth: isCurrent ? 3 : (hovering ? 2 : 1)))
                .shadow(color: .black.opacity(0.4), radius: 5, y: 2)
                .overlay(alignment: .topLeading) {
                    if hovering, let onRemove { RemoveButton(action: onRemove) }
                }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                .lineLimit(1)
                .fixedSize()
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onPick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onPick)
        .accessibilityActions { if let onRemove { Button("데스크탑 삭제", action: onRemove) } }
    }
}

private struct RemoveButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.black.opacity(0.8))
            .frame(width: 20, height: 20)
            .background(Circle().fill(.white.opacity(hovering ? 1 : 0.85)))
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
            .padding(4)   // 조금 빗나가도 데스크탑으로 이동하지 않게
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: action)
            .help("데스크탑 삭제 (창은 옆 데스크탑으로 옮겨집니다)")
    }
}
