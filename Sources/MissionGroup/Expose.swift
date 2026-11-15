import SwiftUI

// MARK: - Grouping

struct AppGroup: Identifiable {
    let id: String            // bundleID (없으면 pid)
    let appName: String
    let windows: [WindowItem] // 앞 → 뒤
}

extension Array where Element == WindowItem {
    /// 이미 앞→뒤로 정렬된 창 목록을 앱별로 묶는다. 그룹 순서 = 가장 앞 창 기준.
    func groupedByApp() -> [AppGroup] {
        var order: [String] = []
        var dict: [String: [WindowItem]] = [:]
        for w in self {
            let key = w.bundleID.isEmpty ? "pid:\(w.pid)" : w.bundleID
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(w)
        }
        return order.map { AppGroup(id: $0, appName: dict[$0]![0].appName, windows: dict[$0]!) }
    }
}

// MARK: - Layout

struct TileSlot: Identifiable {
    let item: WindowItem
    let groupID: String
    let rect: CGRect
    let z: Double
    let opacity: Double
    let depth: Int            // 접힌 묶음에서 뒤로 몇 번째 카드인지 (0 = 맨 앞)
    let showLabel: Bool
    let label: String
    let badge: Int?
    var id: CGWindowID { item.id }
}

struct ExposeLayout {
    private(set) var slots: [TileSlot] = []
    private(set) var cells: [String: CGRect] = [:]
    private(set) var hotAreas: [String: CGRect] = [:]
    private var multi: Set<String> = []

    static let maxStackDepth = 2   // 맨 앞 카드 뒤로 보이는 카드 수
    static let stackShift: CGFloat = 20

    init(groups: [AppGroup], bounds: CGSize, expanded: String?) {
        let cellRects = GridLayout.rects(for: groups.map { $0.windows[0].frame.size }, in: bounds, padding: 90, gap: 56)
        let expandedValid = groups.contains { $0.id == expanded && $0.windows.count > 1 }

        for (gi, g) in groups.enumerated() {
            let cell = cellRects[gi]
            let n = g.windows.count
            cells[g.id] = cell
            if n > 1 { multi.insert(g.id) }

            if expandedValid && g.id == expanded {
                // 펼친 상태: 묶음 주변에 미니 격자
                let region = Self.expandedRegion(around: cell, count: n, bounds: bounds)
                let rects = GridLayout.rects(for: g.windows.map { $0.frame.size }, in: region.size, padding: 0, gap: 24)
                hotAreas[g.id] = region.union(cell).insetBy(dx: -24, dy: -24)
                for (k, w) in g.windows.enumerated() {
                    slots.append(TileSlot(
                        item: w, groupID: g.id,
                        rect: rects[k].offsetBy(dx: region.minX, dy: region.minY),
                        z: 1000 + Double(n - k), opacity: 1, depth: 0,
                        showLabel: true, label: w.title.isEmpty ? w.appName : w.title, badge: nil))
                }
            } else {
                // 접힌 상태: 카드 더미
                hotAreas[g.id] = cell
                let dim = expandedValid ? 0.3 : 1.0
                for (k, w) in g.windows.enumerated() {
                    let d = min(k, Self.maxStackDepth)
                    let f = 1 - 0.05 * CGFloat(d)
                    let size = CGSize(width: cell.width * f, height: cell.height * f)
                    let center = CGPoint(x: cell.midX, y: cell.midY - CGFloat(d) * Self.stackShift)
                    slots.append(TileSlot(
                        item: w, groupID: g.id,
                        rect: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
                        z: Double(10 - k), opacity: (k <= Self.maxStackDepth ? 1 : 0) * dim, depth: d,
                        showLabel: k == 0,
                        label: n > 1 ? g.appName : (w.title.isEmpty ? w.appName : w.title),
                        badge: n > 1 ? n : nil))
                }
            }
        }
    }

    /// 펼친 그룹이 차지할 영역: 묶음 셀 크기 기준으로 √n 격자, 화면 밖으로 나가지 않게 보정
    private static func expandedRegion(around cell: CGRect, count n: Int, bounds: CGSize) -> CGRect {
        let margin: CGFloat = 40, gap: CGFloat = 24
        let cols = Int(ceil(sqrt(Double(n))))
        let rows = Int(ceil(Double(n) / Double(cols)))
        var w = CGFloat(cols) * cell.width * 0.95 + CGFloat(cols - 1) * gap
        var h = CGFloat(rows) * cell.height * 0.95 + CGFloat(rows - 1) * gap
        w = min(w, bounds.width - margin * 2)
        h = min(h, bounds.height - margin * 2)
        let x = min(max(cell.midX - w / 2, margin), bounds.width - margin - w)
        let y = min(max(cell.midY - h / 2, margin), bounds.height - margin - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func topSlot(at p: CGPoint) -> TileSlot? {
        slots.filter { $0.opacity > 0.5 && $0.rect.contains(p) }.max { $0.z < $1.z }
    }

    /// 포인터 아래에 있는, 창이 2개 이상인 묶음
    func multiGroup(at p: CGPoint) -> String? {
        cells.first { multi.contains($0.key) && $0.value.contains(p) }?.key
    }

    func hotArea(_ id: String) -> CGRect? { hotAreas[id] }
}

// MARK: - View

struct ExposeView: View {
    let items: [WindowItem]
    /// 이 화면의 전역 좌표 원점 (창 실제 위치 → 패널 좌표 변환용)
    let origin: CGPoint
    /// false면 타일을 실제 창 위치·크기에 그린다 (열고 닫을 때 움직임의 시작/끝)
    let settled: Bool
    /// 날아가는 타일의 불투명도 (출발·도착 순간에만 짧게 0 → 밑의 진짜 창이 보임)
    let tilesOpaque: Bool
    /// 열고 닫는 움직임 중 (호버·클릭 무시)
    let moving: Bool
    let selectedID: CGWindowID?
    let onSelect: (WindowItem) -> Void
    let onDismiss: () -> Void

    @AppStorage(SettingsKey.hoverDelayMs) private var hoverDelayMs = SettingsKey.defaultHoverDelayMs
    @State private var expanded: String?
    @State private var pending: String?
    @State private var hovered: CGWindowID?
    @State private var hoverTask: Task<Void, Never>?

    private static let spring = Animation.spring(response: 0.34, dampingFraction: 0.82)

    var body: some View {
        GeometryReader { geo in
            let layout = ExposeLayout(groups: items.groupedByApp(), bounds: geo.size, expanded: expanded)
            ZStack(alignment: .topLeading) {
                ForEach(layout.slots) { slot in
                    // 썸네일이 있는 창만 실제 위치에서 날아온다. 없는 창(회색 칸)은 격자 자리에서 나타남.
                    let fly = !settled && slot.item.image != nil
                    let m = fly ? Self.motion(slot, origin: origin) : .identity
                    TileView(slot: slot, highlighted: settled && slot.id == hovered && slot.opacity > 0.5,
                             chrome: settled, cornerRadius: 10 / max(m.scale, 0.01))
                        // 크기는 항상 격자 크기로 고정하고, 움직임은 GPU 변환(scale+offset)만으로 → 매 프레임 레이아웃 없음
                        .frame(width: slot.rect.width, height: slot.rect.height)
                        .scaleEffect(m.scale)
                        .offset(m.offset)
                        .position(x: slot.rect.midX, y: slot.rect.midY)
                        .opacity(settled ? slot.opacity : (slot.item.image != nil ? 1 : 0))
                        // 두 투명도는 따로 애니메이션 (이동 곡선 / 짧은 넘겨받기)
                        .opacity(slot.item.image == nil || tilesOpaque ? 1 : 0)
                        .zIndex(zIndex(for: slot))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover(at: p, layout)
                case .ended: hover(at: nil, layout)
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap(at: $0.location, layout) })
        }
    }

    struct Motion {
        var scale: CGFloat
        var offset: CGSize
        static let identity = Motion(scale: 1, offset: .zero)
    }

    /// 격자 칸 안의 썸네일이 실제 창 자리·크기에 정확히 겹치도록 하는 변환
    static func motion(_ slot: TileSlot, origin: CGPoint) -> Motion {
        let cell = slot.rect
        let real = slot.item.frame.offsetBy(dx: -origin.x, dy: -origin.y)
        // TileView 안에서 썸네일이 실제로 그려지는 영역 (아래 라벨 30pt 제외, aspect fit, 가운데)
        let availW = cell.width, availH = max(cell.height - TileView.labelArea, 1)
        let aspect = real.width / max(real.height, 1)
        let tw = min(availW, availH * aspect)
        let thumbCenter = CGPoint(x: cell.midX, y: cell.minY + availH / 2)
        let s = real.width / max(tw, 1)
        // scaleEffect는 칸 중심 기준이므로 썸네일 중심이 실제 창 중심에 오도록 보정
        let dx = real.midX - cell.midX - s * (thumbCenter.x - cell.midX)
        let dy = real.midY - cell.midY - s * (thumbCenter.y - cell.midY)
        return Motion(scale: s, offset: CGSize(width: dx, height: dy))
    }

    /// 제자리에 있을 땐 실제 창 겹침 순서, 고른 창은 항상 맨 위
    private func zIndex(for slot: TileSlot) -> Double {
        if slot.id == selectedID { return 100_000 }
        return settled ? slot.z : 50_000 - Double(slot.item.zIndex)
    }

    private func hover(at p: CGPoint?, _ layout: ExposeLayout) {
        // 날아가는 도중 마우스 밑의 그룹이 펼쳐지면 배치가 바뀌며 깜빡이므로 도착한 뒤에만
        guard settled, !moving else { return }
        hovered = p.flatMap { layout.topSlot(at: $0)?.id }

        // 펼친 영역 안에 있으면 유지
        if let p, let exp = expanded, layout.hotArea(exp)?.contains(p) == true {
            hoverTask?.cancel()
            pending = exp
            return
        }

        let target = p.flatMap { layout.multiGroup(at: $0) }
        guard target != pending else { return }
        pending = target
        hoverTask?.cancel()
        let delay = target == nil ? 90.0 : hoverDelayMs   // 접기는 짧게, 펼치기는 설정값
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(delay)))
            guard !Task.isCancelled else { return }
            withAnimation(Self.spring) { expanded = target }
        }
    }

    private func tap(at p: CGPoint, _ layout: ExposeLayout) {
        guard settled, !moving else { return }
        guard let slot = layout.topSlot(at: p) else { onDismiss(); return }
        onSelect(slot.item)
    }
}

struct TileView: View {
    let slot: TileSlot
    let highlighted: Bool
    /// 라벨·그림자·어둡게 처리 등 격자용 꾸밈 (움직이는 중엔 숨겨서 가볍게)
    var chrome = true
    /// 확대된 상태에서도 실제 창 모서리처럼 보이도록 배율만큼 줄인 반경
    var cornerRadius: CGFloat = 10

    /// 썸네일 아래 라벨이 차지하는 높이 (간격 8 + 라벨 22)
    static let labelArea: CGFloat = 30

    var body: some View {
        VStack(spacing: 8) {
            thumbnail
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(Color.accentColor, lineWidth: highlighted ? 3 : 0))
                .shadow(color: .black.opacity(chrome ? 0.4 : 0), radius: highlighted ? 18 : (chrome ? 10 : 0), y: chrome ? 4 : 0)
                .brightness(chrome && slot.depth > 0 ? -0.15 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                if let icon = slot.item.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(slot.label).lineLimit(1).truncationMode(.middle)
                if let badge = slot.badge {
                    Text("\(badge)")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(highlighted ? 0.55 : 0.3)))
            .frame(height: 22)
            .opacity(slot.showLabel && chrome ? 1 : 0)
        }
        .scaleEffect(highlighted ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: highlighted)
    }

    @ViewBuilder private var thumbnail: some View {
        if let img = slot.item.image {
            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
        } else {
            RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.1))
                .aspectRatio(slot.item.frame.width / max(slot.item.frame.height, 1), contentMode: .fit)
        }
    }
}
