import CoreGraphics

/// Dock이 붙어 있는 화면 가장자리
enum DockEdge { case bottom, left, right }

/// Dock 미리보기 패널의 배치 계산. 모두 전역 CG 좌표(좌상단 원점) 또는 패널 안 좌표(좌상단 원점)를 쓴다.
struct DockPreviewLayout {
    static let padding: CGFloat = 12, gap: CGFloat = 12
    static let headerH: CGFloat = 24, titleH: CGFloat = 20
    /// 아이콘 영역과 패널 사이. Dock이 알려 주는 영역에는 그림 바깥 여백이 있고 macOS 이름표의 꼬리가 그 안까지 내려온다
    /// → 여백만큼 겹쳐 놓아 이름표를 완전히 덮는다 (아이콘 그림은 가리지 않음).
    static let iconGap: CGFloat = -8

    /// 사용자가 정하는 크기
    struct Options {
        var height: CGFloat = 130          // 썸네일 높이
        var maxWidth: CGFloat = 260        // 썸네일 최대 너비
        var panelWidth: CGFloat = 0.9      // 패널 최대 너비 (화면 대비)
        var panelHeight: CGFloat = 0.75    // 패널 최대 높이 (화면 대비)
    }
    private static let minHeight: CGFloat = 48

    /// 썸네일 영역 (제목은 이 영역 아래 titleH만큼)
    let tiles: [CGRect]
    let size: CGSize

    /// 창이 없는 앱의 안내 패널 (썸네일 없음)
    static func message(minWidth: CGFloat = 0) -> DockPreviewLayout {
        DockPreviewLayout(tiles: [], size: CGSize(width: max(190, minWidth), height: 82))
    }

    private init(tiles: [CGRect], size: CGSize) {
        self.tiles = tiles
        self.size = size
    }

    /// 썸네일 높이를 `height`로 맞추고 줄을 나눈다. 아래 Dock은 가로로, 옆 Dock은 세로로 늘어놓고
    /// 화면을 넘으면 줄(칸)을 늘리다가, 그래도 넘치면 썸네일을 줄인다.
    /// minWidth: 패널 최소 너비 (긴 앱 이름과 그 뒤의 macOS 이름표를 덮을 만큼)
    init(windows: [CGSize], options o: Options, minWidth: CGFloat = 0, edge: DockEdge, screen: CGSize) {
        // 옆 Dock은 커진 아이콘이 차지하는 너비를 남겨 둔다
        let maxW: CGFloat = edge == .bottom ? 0.95 : 0.8
        let full = CGSize(width: screen.width * min(0.9, maxW), height: screen.height * 0.75)
        let wanted = CGSize(width: screen.width * min(o.panelWidth, maxW), height: screen.height * o.panelHeight)
        let fit = Self.shrink(windows, o, minWidth: minWidth, edge: edge, limit: wanted)
        // 창이 너무 많아 정한 크기에 도저히 안 들어가면 화면에 맞춘다
        let ok = fit.size.width <= max(full.width, wanted.width) && fit.size.height <= full.height
        let best = ok ? fit : Self.shrink(windows, o, minWidth: minWidth, edge: edge, limit: full)
        tiles = best.tiles
        size = best.size
    }

    private static func shrink(_ windows: [CGSize], _ o: Options, minWidth: CGFloat, edge: DockEdge,
                               limit: CGSize) -> (tiles: [CGRect], size: CGSize) {
        var h = o.height
        func arranged() -> (tiles: [CGRect], size: CGSize) {
            arrange(windows, h: h, maxW: max(40, o.maxWidth * h / o.height), minWidth: minWidth, edge: edge, limit: limit)
        }
        var best = arranged()
        while h > minHeight, best.size.width > limit.width || best.size.height > limit.height {
            h = max(minHeight, (h * 0.9).rounded(.down))
            best = arranged()
        }
        return best
    }

    private static func arrange(_ windows: [CGSize], h: CGFloat, maxW: CGFloat, minWidth: CGFloat, edge: DockEdge, limit: CGSize) -> (tiles: [CGRect], size: CGSize) {
        let widths = windows.map { min(h * max($0.width / max($0.height, 1), 0.6), maxW).rounded() }
        let rowH = h + titleH + gap
        var rows: [[Int]] = [[]]
        if edge == .bottom {
            var x: CGFloat = 0
            for (i, w) in widths.enumerated() {
                if !rows[rows.count - 1].isEmpty, x + w > limit.width - padding * 2 { rows.append([]); x = 0 }
                rows[rows.count - 1].append(i)
                x += w + gap
            }
        } else {
            let fit = max(1, Int((limit.height - padding * 2 - headerH + gap) / rowH))
            let perRow = max(1, Int((Double(windows.count) / Double(fit)).rounded(.up)))
            rows = stride(from: 0, to: windows.count, by: perRow).map { Array($0..<min($0 + perRow, windows.count)) }
        }
        let rowW = rows.map { r in r.reduce(0) { $0 + widths[$1] } + gap * CGFloat(max(0, r.count - 1)) }
        let inner = max(rowW.max() ?? 0, 120, minWidth - padding * 2)   // 창이 아주 좁아도 앱 이름이 들어가게
        var tiles = [CGRect](repeating: .zero, count: windows.count)
        for (n, row) in rows.enumerated() {
            var x = padding + ((inner - rowW[n]) / 2).rounded()
            for i in row {
                tiles[i] = CGRect(x: x, y: padding + headerH + CGFloat(n) * rowH, width: widths[i], height: h)
                x += widths[i] + gap
            }
        }
        return (tiles, CGSize(width: inner + padding * 2,
                              height: padding * 2 + headerH + rowH * CGFloat(rows.count) - gap))
    }

    /// 칸 안에서 썸네일이 차지하는 크기. 캡처한 그림의 픽셀 비율이 아니라 창 크기로 정해,
    /// 새 그림으로 바뀌어도 썸네일과 테두리 크기가 달라지지 않게 한다.
    static func imageSize(window: CGSize, tile: CGSize) -> CGSize {
        let aspect = max(window.width, 1) / max(window.height, 1)
        let w = min(tile.width, tile.height * aspect)
        return CGSize(width: max(1, w.rounded()), height: max(1, min(tile.height, w / aspect).rounded()))
    }

    /// 썸네일과 제목을 합친 클릭 영역에서 `p`에 있는 창 번호
    func index(at p: CGPoint) -> Int? { tiles.firstIndex { Self.hitArea($0).contains(p) } }

    static func hitArea(_ tile: CGRect) -> CGRect {
        CGRect(x: tile.minX, y: tile.minY, width: tile.width, height: tile.height + titleH).insetBy(dx: -gap / 2, dy: -4)
    }

    /// 아이콘에서 가장 가까운 화면 가장자리
    static func edge(icon: CGRect, screen b: CGRect) -> DockEdge {
        let left = icon.midX - b.minX, right = b.maxX - icon.midX, bottom = b.maxY - icon.midY
        if bottom <= min(left, right) { return .bottom }
        return left < right ? .left : .right
    }

    /// Dock이 붙은 가장자리와 아이콘 사이의 간격. 자동 숨김 Dock이 올라오는 동안 점점 커진다.
    static func edgeGap(icon: CGRect, edge: DockEdge, screen b: CGRect) -> CGFloat {
        switch edge {
        case .bottom: b.maxY - icon.maxY
        case .left: icon.minX - b.minX
        case .right: b.maxX - icon.maxX
        }
    }

    /// 아이콘 안쪽에 놓은 패널 위치. 화면 밖으로는 나가지 않게 한다.
    static func panelFrame(size: CGSize, icon: CGRect, edge: DockEdge, screen b: CGRect) -> CGRect {
        var o: CGPoint
        switch edge {
        case .bottom: o = CGPoint(x: icon.midX - size.width / 2, y: icon.minY - iconGap - size.height)
        case .left: o = CGPoint(x: icon.maxX + iconGap, y: icon.midY - size.height / 2)
        case .right: o = CGPoint(x: icon.minX - iconGap - size.width, y: icon.midY - size.height / 2)
        }
        o.x = max(min(o.x, b.maxX - size.width - 8), b.minX + 8)
        o.y = max(min(o.y, b.maxY - size.height - 8), b.minY + 8)
        return CGRect(origin: o, size: size)
    }

    /// 마우스가 여기 있으면 패널을 유지한다: 패널 + 아이콘으로 이어지는 틈
    static func keepZone(panel: CGRect, edge: DockEdge) -> CGRect {
        let m: CGFloat = 6, bridge = max(0, iconGap) + 6
        var z = panel.insetBy(dx: -m, dy: -m)
        switch edge {
        case .bottom: z.size.height += bridge
        case .left: z.origin.x -= bridge; z.size.width += bridge
        case .right: z.size.width += bridge
        }
        return z
    }
}
