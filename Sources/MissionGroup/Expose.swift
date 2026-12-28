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
            let key = w.groupKey
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(w)
        }
        return order.map { key in
            var ws = dict[key]!
            // 묶음 크기는 맨 앞 창으로 정해지므로, 맨 앞이 유난히 작은 창(말풍선 등)이면
            // 그다음으로 앞에 있는 큰 창을 대표로 올린다
            let area = { (w: WindowItem) in w.frame.width * w.frame.height }
            let maxArea = ws.map(area).max() ?? 0
            if area(ws[0]) < maxArea / 4, let i = ws.firstIndex(where: { area($0) >= maxArea / 4 }) {
                ws.insert(ws.remove(at: i), at: 0)
            }
            return AppGroup(id: key, appName: ws[0].appName, windows: ws)
        }
    }
}

// MARK: - Layout

struct TileSlot: Identifiable {
    enum Label { case none, app, title }
    let item: WindowItem
    let groupID: String
    /// 썸네일이 그려지는 영역 그대로 (라벨은 이 영역 아래에 따로 그린다)
    var rect: CGRect
    var z: Double
    var opacity: Double
    let depth: Int            // 접힌 묶음에서 뒤로 몇 번째 카드인지 (0 = 맨 앞)
    let labelStyle: Label
    let label: String
    /// 접힌 묶음의 앱 이름 옆에 표시할 창 개수 (2개 이상일 때만, 아니면 0)
    var count = 0
    var id: CGWindowID { item.id }
    /// 클릭·호버를 받는 영역. 펼친 창은 아래 제목까지 포함해, 제목을 눌렀을 때 뒤의 흐려진 창이 대신 골라지지 않게 한다.
    var hitRect: CGRect {
        guard labelStyle == .title else { return rect }
        return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + ExposeLayout.titleRoom)
    }
}

/// 미션 컨트롤식 배치: 모든 창을 같은 배율로 줄여 실제 크기 비율을 유지하고,
/// 실제 화면 위치 순서(위→아래, 왼→오른)대로 줄을 나눠 놓는다.
enum MissionLayout {
    /// 묶음 뒤 카드가 위로 삐져나오는 공간
    static let topRoom = ExposeLayout.stackShift * CGFloat(ExposeLayout.maxStackDepth)
    /// 썸네일 아래 큰 앱 아이콘(반쯤 겹침) + 앱 이름
    static let labelRoom: CGFloat = 54
    /// 창이 적어도 실제 크기 그대로 꽉 채우지 않게
    static let maxScale: CGFloat = 0.8

    /// 각 그룹 맨 앞 창의 썸네일 영역 (화면 좌표, 좌상단 원점)
    static func rects(for groups: [AppGroup], origin: CGPoint, in bounds: CGSize) -> [CGRect] {
        let fronts = groups.map { $0.windows[0].frame }
        return rects(sizes: fronts.map(\.size),
                     centers: fronts.map { CGPoint(x: $0.midX - origin.x, y: $0.midY - origin.y) },
                     in: bounds)
    }

    static func rects(sizes: [CGSize], centers: [CGPoint], in bounds: CGSize,
                      padding: CGFloat = 56, gap: CGFloat = 40) -> [CGRect] {
        let n = sizes.count
        guard n > 0 else { return [] }
        let W = bounds.width - padding * 2, H = bounds.height - padding * 2
        let byY = (0..<n).sorted { centers[$0].y < centers[$1].y }
        let rowH = { (row: [Int]) in row.map { sizes[$0].height }.max() ?? 0 }

        var best: (s: CGFloat, rows: [[Int]]) = (-1, [byY])
        for r in 1...n {
            let rows = split(byY, into: r, widths: sizes.map(\.width))
                .map { $0.sorted { centers[$0].x < centers[$1].x } }
            var s = maxScale
            for row in rows {
                let w = row.reduce(0) { $0 + sizes[$1].width }
                s = min(s, (W - gap * CGFloat(row.count - 1)) / max(w, 1))
            }
            let fixed = CGFloat(rows.count) * (topRoom + labelRoom) + gap * CGFloat(rows.count - 1)
            s = min(s, (H - fixed) / max(rows.reduce(0) { $0 + rowH($1) }, 1))
            // 거의 같으면 줄이 적은 쪽 (창이 더 크게 모여 보임)
            if s > best.s * 1.02 { best = (s, rows) }
        }

        let s = max(best.s, 0.02)
        let rows = best.rows
        let heights = rows.map { rowH($0) * s }
        let total = heights.reduce(0, +) + CGFloat(rows.count) * (topRoom + labelRoom) + gap * CGFloat(rows.count - 1)
        var y = (bounds.height - total) / 2
        var out = Array(repeating: CGRect.zero, count: n)
        for (ri, row) in rows.enumerated() {
            let rh = heights[ri]
            let rw = row.reduce(0) { $0 + sizes[$1].width * s } + gap * CGFloat(row.count - 1)
            var x = (bounds.width - rw) / 2
            let band = y + topRoom
            for i in row {
                let w = sizes[i].width * s, h = sizes[i].height * s
                out[i] = CGRect(x: x, y: band + (rh - h) / 2, width: w, height: h)
                x += w + gap
            }
            y += topRoom + rh + labelRoom + gap
        }
        return out
    }

    /// 위→아래로 정렬된 목록을 줄 너비가 비슷하도록 r줄로 나눈다
    private static func split(_ order: [Int], into r: Int, widths: [CGFloat]) -> [[Int]] {
        let total = order.reduce(0) { $0 + widths[$1] }
        var rows: [[Int]] = [[]]
        var acc: CGFloat = 0
        for (k, i) in order.enumerated() {
            let itemsLeft = order.count - k
            let rowsLeft = r - rows.count
            if !rows[rows.count - 1].isEmpty, rows.count < r,
               acc + widths[i] / 2 > total * CGFloat(rows.count) / CGFloat(r) || itemsLeft <= rowsLeft {
                rows.append([])
            }
            rows[rows.count - 1].append(i)
            acc += widths[i]
        }
        return rows
    }

    /// 칸 안에서 아래 라벨 자리를 빼고 비율을 지켜 가운데 맞춘 썸네일 영역
    static func fit(_ size: CGSize, in cell: CGRect, labelH: CGFloat) -> CGRect {
        let availH = max(cell.height - labelH, 1)
        let f = min(cell.width / max(size.width, 1), availH / max(size.height, 1))
        let w = size.width * f, h = size.height * f
        return CGRect(x: cell.midX - w / 2, y: cell.minY + (availH - h) / 2, width: w, height: h)
    }
}

struct ExposeLayout {
    private(set) var slots: [TileSlot] = []
    private(set) var cells: [String: CGRect] = [:]
    private(set) var hotAreas: [String: CGRect] = [:]
    private var multi: Set<String> = []
    /// 실제로 펼쳐져 있는 묶음
    private(set) var expandedID: String?

    static let maxStackDepth = 2   // 맨 앞 카드 뒤로 보이는 카드 수
    static let stackShift: CGFloat = 20
    static let titleRoom: CGFloat = 30   // 펼친 창 아래 제목 자리

    /// 검색 중(`matches`가 있을 때)에는 맞는 창만 하나씩 따로 늘어놓는다. 묶어 두면 뒤에 쌓인 창을 키보드로 고를 수 없다
    /// (스페이스가 글자로 쓰이므로). 맞지 않는 창도 투명한 채 원래 자리에 남겨 두어, 닫을 때 제자리로 돌아가며 나타난다.
    init(items: [WindowItem], matches: Set<CGWindowID>?, origin: CGPoint, bounds: CGSize, expanded: String?,
         expandedSize: CGFloat = SettingsKey.defaultExpandedSize, top: CGFloat = 0, order: WindowOrder? = nil) {
        defer { shiftDown(top) }
        guard let matches else {
            self.init(groups: items.groupedByApp(), origin: origin, bounds: bounds, expanded: expanded, expandedSize: expandedSize,
                      order: order)
            return
        }
        let found = items.filter { matches.contains($0.id) }
            .map { AppGroup(id: "window:\($0.id)", appName: $0.appName, windows: [$0]) }
        self.init(groups: found, origin: origin, bounds: bounds, expanded: nil, expandedSize: expandedSize, titled: true)
        let rest = ExposeLayout(groups: items.groupedByApp(), origin: origin, bounds: bounds, expanded: nil)
        slots += rest.slots.filter { !matches.contains($0.id) }.map { s in
            var s = s
            s.opacity = 0
            s.z = -1
            return s
        }
    }

    /// 화면 위쪽의 데스크탑 줄만큼 전체를 내린다 (bounds는 그만큼 뺀 크기로 받는다)
    private mutating func shiftDown(_ top: CGFloat) {
        guard top > 0 else { return }
        for i in slots.indices { slots[i].rect.origin.y += top }
        cells = cells.mapValues { $0.offsetBy(dx: 0, dy: top) }
        hotAreas = hotAreas.mapValues { $0.offsetBy(dx: 0, dy: top) }
    }

    /// titled: 앱 이름 대신 창 제목을 붙인다
    /// order: 펼친 묶음 안의 고정 순서. 접힌 더미의 맨 앞은 언제나 최근에 쓴 창이다.
    init(groups: [AppGroup], origin: CGPoint, bounds: CGSize, expanded: String?,
         expandedSize: CGFloat = SettingsKey.defaultExpandedSize, titled: Bool = false,
         order: WindowOrder? = nil) {
        let cellRects = MissionLayout.rects(for: groups, origin: origin, in: bounds)
        let expandedValid = groups.contains { $0.id == expanded && $0.windows.count > 1 }
        expandedID = expandedValid ? expanded : nil

        for (gi, g) in groups.enumerated() {
            let cell = cellRects[gi]
            let n = g.windows.count
            let stackH = Self.stackShift * CGFloat(min(n - 1, Self.maxStackDepth))
            // 뒤 카드가 위로 삐져나온 부분까지 포함
            let area = CGRect(x: cell.minX, y: cell.minY - stackH, width: cell.width, height: cell.height + stackH)
            cells[g.id] = area
            if n > 1 { multi.insert(g.id) }

            if expandedValid && g.id == expanded {
                // 펼친 상태: 묶음 주변에 미니 격자
                let windows = order?.arrange(g.windows) ?? g.windows
                let shown = AppGroup(id: g.id, appName: g.appName, windows: windows)
                let (thumbs, region) = Self.expandedThumbs(for: shown, around: cell, bounds: bounds, fraction: expandedSize)
                hotAreas[g.id] = region.union(area).insetBy(dx: -24, dy: -24)
                for (k, w) in windows.enumerated() {
                    slots.append(TileSlot(
                        item: w, groupID: g.id,
                        rect: thumbs[k],
                        z: 1000 + Double(n - k), opacity: 1, depth: 0,
                        labelStyle: .title, label: Self.title(of: w)))
                }
            } else {
                // 접힌 상태: 카드 더미 (뒤 카드는 조금 작게, 위로 비켜서)
                hotAreas[g.id] = area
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
                        labelStyle: k > 0 ? .none : (titled ? .title : .app), label: titled ? Self.title(of: w) : g.appName,
                        count: k == 0 && n > 1 ? n : 0))
                }
            }
        }
    }

    private static func title(of w: WindowItem) -> String { w.title.isEmpty ? w.appName : w.title }

    /// 그룹을 펼쳤을 때 각 창의 썸네일 영역과, 칸 전체를 감싸는 영역
    static func expandedThumbs(for g: AppGroup, around cell: CGRect, bounds: CGSize, fraction: CGFloat) -> (rects: [CGRect], region: CGRect) {
        let (grid, region) = expandedGrid(for: g.windows.map { $0.frame.size }, around: cell, bounds: bounds,
                                          fraction: fraction, labelH: titleRoom)
        return (zip(g.windows, grid).map { MissionLayout.fit($0.frame.size, in: $1, labelH: titleRoom) }, region)
    }

    /// 펼친 그룹의 격자: 화면의 fraction(가로·세로 비율, 설정값)까지 써서 창을 크게 보여 준다.
    /// 실제 창보다 커지지 않게 막고, 격자 전체를 묶음 쪽으로 붙여 놓되 화면 밖으로는 나가지 않게 한다.
    /// 반환: (화면 좌표의 칸들, 칸 전체를 감싸는 영역)
    private static func expandedGrid(for sizes: [CGSize], around cell: CGRect, bounds: CGSize,
                                     fraction: CGFloat, labelH: CGFloat) -> ([CGRect], CGRect) {
        let margin: CGFloat = 40, gap: CGFloat = 28
        var avail = CGSize(width: min(bounds.width * fraction, bounds.width - margin * 2),
                           height: min(bounds.height * fraction, bounds.height - margin * 2))
        // 창이 실제 크기보다 커 보이지 않게: 실제 크기로 격자를 짰을 때 필요한 영역까지만
        let maxW = sizes.map(\.width).max() ?? 0, maxH = sizes.map(\.height).max() ?? 0
        let cols = Int(ceil(sqrt(Double(sizes.count))))
        let rows = Int(ceil(Double(sizes.count) / Double(cols)))
        avail.width = min(avail.width, maxW * CGFloat(cols) + gap * CGFloat(cols - 1))
        avail.height = min(avail.height, (maxH + labelH) * CGFloat(rows) + gap * CGFloat(rows - 1))

        let grid = GridLayout.rects(for: sizes, in: avail, padding: 0, gap: gap, labelH: labelH)
        let box = grid.dropFirst().reduce(grid.first ?? .zero) { $0.union($1) }
        let x = min(max(cell.midX - box.width / 2, margin), bounds.width - margin - box.width)
        let y = min(max(cell.midY - box.height / 2, margin), bounds.height - margin - box.height)
        let dx = x - box.minX, dy = y - box.minY
        return (grid.map { $0.offsetBy(dx: dx, dy: dy) }, box.offsetBy(dx: dx, dy: dy))
    }

    /// 포인터 아래 맨 위 창. 다른 그룹이 펼쳐져 흐려진 창도 포함하고, 더미 뒤에 완전히 숨은 카드(opacity 0)만 뺀다.
    /// 겹치면 z가 큰 펼친 그룹이 우선.
    func topSlot(at p: CGPoint) -> TileSlot? {
        slots.filter { $0.opacity > 0 && $0.hitRect.contains(p) }.max { $0.z < $1.z }
    }

    /// 포인터 아래에 있는, 창이 2개 이상인 묶음
    func multiGroup(at p: CGPoint) -> String? {
        cells.first { multi.contains($0.key) && $0.value.contains(p) }?.key
    }

    /// 앱마다 그 안에서 가장 최근에 쓴 창에 "최근" 표시를 붙인다: 펼친 묶음에서 하나, 검색 중이면 앱마다 하나.
    /// 접힌 묶음은 맨 앞이 이미 최근 창이라 붙이지 않는다.
    /// all: 모든 화면의 창
    func recentTiles(all: [WindowItem], searching: Bool) -> Set<CGWindowID> {
        if searching { return Set(Dictionary(grouping: all, by: \.groupKey).values.compactMap(\.mostRecentID)) }
        guard let expandedID else { return [] }
        return Set([slots.filter { $0.groupID == expandedID }.map(\.item).mostRecentID].compactMap { $0 })
    }

    func hotArea(_ id: String) -> CGRect? { hotAreas[id] }

    func isMulti(_ id: String) -> Bool { multi.contains(id) }

    /// 키보드로 멈출 수 있는 타일. 펼친 묶음이 있으면 그 안의 창들만, 아니면 묶음마다 맨 앞 카드 하나.
    var stops: [TileSlot] {
        slots.filter { s in
            if let expandedID { return s.groupID == expandedID }
            return s.opacity > 0 && s.depth == 0
        }
    }
}

// MARK: - View

/// 한 화면의 타일들. 배치와 선택은 모델이 정하고, 여기서는 그리고 마우스를 전달하기만 한다.
struct ExposeView: View {
    let layout: ExposeLayout
    /// 이 화면의 전역 좌표 영역 (창 실제 위치 → 패널 좌표 변환용)
    let bounds: CGRect
    /// false면 타일을 실제 창 위치·크기에 그린다 (열고 닫을 때 움직임의 시작/끝)
    let settled: Bool
    /// 마우스나 키보드로 가리키고 있는 창
    let focusedID: CGWindowID?
    let selectedID: CGWindowID?
    /// "최근" 표시를 붙일 타일
    var recentTiles: Set<CGWindowID> = []
    let onHover: (CGPoint?) -> Void
    let onTap: (CGPoint) -> Void
    /// 끌어서 옮기는 중인 창
    var drag: WindowDrag?
    /// (누른 곳, 지금 위치). 옮길 수 있는 창이 아니면 아무 일도 하지 않는다.
    var onDrag: (CGPoint, CGPoint) -> Void = { _, _ in }
    var onDrop: (CGPoint, CGPoint) -> Void = { _, _ in }

    private var origin: CGPoint { bounds.origin }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.slots) { slot in
                // 썸네일이 있는 창만 실제 위치에서 날아온다. 없는 창(회색 칸)은 격자 자리에서 나타남.
                let fly = !settled && slot.item.image != nil
                let m = fly ? Self.motion(slot, origin: origin) : .identity
                TileView(slot: slot, highlighted: settled && slot.id == focusedID && slot.opacity > 0,
                         recent: recentTiles.contains(slot.id), chrome: settled, cornerRadius: 10 / max(m.scale, 0.01))
                    // 크기는 항상 격자 크기로 고정하고, 움직임은 GPU 변환(scale+offset)만으로 → 매 프레임 레이아웃 없음
                    .frame(width: slot.rect.width, height: slot.rect.height)
                    .scaleEffect(m.scale)
                    .offset(m.offset)
                    .position(slot.id == drag?.id ? drag!.center : CGPoint(x: slot.rect.midX, y: slot.rect.midY))
                    .opacity(settled ? slot.opacity : (slot.item.image != nil ? 1 : 0))
                    .zIndex(zIndex(for: slot))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): onHover(p)
            case .ended: onHover(nil)
            }
        }
        .gesture(DragGesture(minimumDistance: 6)
            .onChanged { onDrag($0.startLocation, $0.location) }
            .onEnded { onDrop($0.startLocation, $0.location) }
            .exclusively(before: SpatialTapGesture().onEnded { onTap($0.location) }))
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
        // TileView 안에서 썸네일이 실제로 그려지는 영역 (aspect fit, 가운데)
        let availW = cell.width, availH = max(cell.height, 1)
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
        if slot.id == drag?.id { return 90_000 }
        return settled ? slot.z : 50_000 - Double(slot.item.zIndex)
    }
}

struct TileView: View {
    let slot: TileSlot
    let highlighted: Bool
    /// 가장 최근에 쓴 창
    var recent = false
    /// 라벨·그림자·어둡게 처리 등 격자용 꾸밈 (움직이는 중엔 숨겨서 가볍게)
    var chrome = true
    /// 확대된 상태에서도 실제 창 모서리처럼 보이도록 배율만큼 줄인 반경
    var cornerRadius: CGFloat = 10

    /// 미션 컨트롤처럼 썸네일 아래 가장자리에 반쯤 걸치는 앱 아이콘 크기
    static let iconSize: CGFloat = 52

    var body: some View {
        thumbnail
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                // 움직이는 중에는 실제 창과 똑같이 보여야 하므로 숨긴다
                if recent { RecentMark(colorKey: SettingsKey.recentColor, cornerRadius: cornerRadius, ring: !highlighted).opacity(chrome ? 1 : 0) }
            }
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(Color.accentColor, lineWidth: highlighted ? 3 : 0))
            .shadow(color: .black.opacity(chrome ? 0.4 : 0), radius: highlighted ? 18 : (chrome ? 10 : 0), y: chrome ? 4 : 0)
            .brightness(chrome && slot.depth > 0 ? -0.15 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                label
                    .fixedSize()
                    .offset(y: slot.labelStyle == .app ? slot.rect.height - Self.iconSize / 2 : slot.rect.height + 8)
                    .opacity(chrome ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(highlighted ? 1.03 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: highlighted)
    }

    @ViewBuilder private var label: some View {
        switch slot.labelStyle {
        case .none:
            EmptyView()
        case .app:
            VStack(spacing: 2) {
                if let icon = slot.item.appIcon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                }
                HStack(spacing: 6) {
                    Text(slot.label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
                        .lineLimit(1)
                    if slot.count > 1 { CountBadge(count: slot.count) }
                }
            }
        case .title:
            HStack(spacing: 6) {
                if let icon = slot.item.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(slot.label).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(highlighted ? 0.55 : 0.3)))
            .frame(maxWidth: max(slot.rect.width, 120))
        }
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

/// 가장 최근에 쓴 창 표시: 테두리와 왼쪽 위 "최근". 색은 설정에서 고른다 (기본 주황).
/// 가리킨 창의 강조색 테두리와 헷갈리지 않게 색을 달리하고, 색만으로 구분하지 않도록 글자를 함께 쓴다.
struct RecentMark: View {
    var cornerRadius: CGFloat
    /// 가리킨 창이면 강조색 테두리에 자리를 내준다
    var ring: Bool
    var fontSize: CGFloat
    @AppStorage private var colorValue: String

    /// colorKey: 색이 저장된 설정 키 (창 보기용 또는 Dock 미리보기용)
    init(colorKey: String, cornerRadius: CGFloat, ring: Bool = true, fontSize: CGFloat = 12) {
        self.cornerRadius = cornerRadius
        self.ring = ring
        self.fontSize = fontSize
        _colorValue = AppStorage(wrappedValue: RecentColor.defaultValue, colorKey)
    }

    var body: some View {
        let color = RecentColor.color(colorValue)
        RoundedRectangle(cornerRadius: cornerRadius)
            .stroke(Color(nsColor: color), lineWidth: ring ? 2.5 : 0)
            .overlay(alignment: .topLeading) {
                Text("최근")
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(RecentColor.textColor(on: color))
                    .fixedSize()
                    .padding(.horizontal, fontSize * 0.6)
                    .padding(.vertical, fontSize * 0.15)
                    .background(Capsule().fill(Color(nsColor: color)))
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .padding(fontSize * 0.5)
            }
            .allowsHitTesting(false)
    }
}

/// 접힌 묶음에 창이 몇 개 있는지 (카드는 최대 3장만 보이므로).
/// 모서리에 숫자만 두면 알림 개수처럼 보여, 앱 이름 옆에 글자로 쓴다.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text("창 \(count)개")
            .font(.system(size: 14, weight: .medium))
            .monospacedDigit()
            .fixedSize()   // 없으면 격자 안에서 앱 이름에 따라 "창…"으로 잘린다
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Capsule().fill(.black.opacity(0.45)))
    }
}
