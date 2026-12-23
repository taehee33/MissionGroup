import CoreGraphics
import Foundation

/// 썸네일을 몇 픽셀로 찍을지 계산한다.
/// 처음엔 작게 찍어 빨리 열고(first), 움직임이 끝난 뒤 실제로 보이는 크기로 다시 찍는다(sharp → plan).
enum ThumbnailSize {
    /// 첫 캡처의 긴 변 상한
    static let firstLimit: CGFloat = 900
    /// 다시 찍을 때의 긴 변 상한 (6K 화면에 창 하나일 때가 약 4800px)
    static let sharpLimit: CGFloat = 5120
    /// 열려 있는 동안 들고 있을 썸네일 전체 픽셀 수 상한 (4바이트씩 약 190MB).
    /// 넘으면 나머지 창은 첫 캡처 그대로 둔다.
    static let maxTotalPixels: CGFloat = 48_000_000

    static func first(for items: [WindowItem], displays: [DisplayArea], quality: CGFloat) -> [CGWindowID: CGFloat] {
        var out: [CGWindowID: CGFloat] = [:]
        for d in displays {
            let groups = items.onDisplay(d.id, among: displays).groupedByApp()
            let cells = MissionLayout.rects(for: groups, origin: d.bounds.origin, in: d.bounds.size)
            for (g, cell) in zip(groups, cells) {
                let side = max(160, ceil(min(firstLimit, max(cell.width, cell.height) * d.scale) * quality))
                for w in g.windows { out[w.id] = side }
            }
        }
        return out
    }

    /// 접혀 있을 때와 펼쳤을 때, 그리고 지금 배치(`shown`, 검색 결과 등) 중 가장 크게 보이는 크기 (픽셀)
    static func sharp(for items: [WindowItem], displays: [DisplayArea], quality: CGFloat, expandedSize: CGFloat,
                      shown: [CGWindowID: CGRect] = [:]) -> [CGWindowID: CGFloat] {
        var out: [CGWindowID: CGFloat] = [:]
        for d in displays {
            let groups = items.onDisplay(d.id, among: displays).groupedByApp()
            let cells = MissionLayout.rects(for: groups, origin: d.bounds.origin, in: d.bounds.size)
            for (g, cell) in zip(groups, cells) {
                let expanded = g.windows.count > 1
                    ? ExposeLayout.expandedThumbs(for: g, around: cell, bounds: d.bounds.size, fraction: expandedSize).rects : []
                for (k, w) in g.windows.enumerated() {
                    var rects = [MissionLayout.fit(w.frame.size, in: cell, labelH: 0)]
                    if k < expanded.count { rects.append(expanded[k]) }
                    if let r = shown[w.id] { rects.append(r) }
                    let points = min(rects.map { max($0.width, $0.height) }.max() ?? 0, max(w.frame.width, w.frame.height))
                    out[w.id] = min(sharpLimit, ceil(points * d.scale * quality))
                }
            }
        }
        return out
    }

    /// 다시 찍을 창과 크기. 지금 보이는 창부터, 전체 픽셀 상한을 넘지 않는 만큼만.
    /// held: 지금 들고 있는 썸네일의 크기(픽셀)
    static func plan(for items: [WindowItem], need: [CGWindowID: CGFloat], held: [CGWindowID: CGSize],
                     visible: Set<CGWindowID>, limit: CGFloat = maxTotalPixels) -> [(id: CGWindowID, side: CGFloat)] {
        var total = held.values.reduce(0) { $0 + $1.width * $1.height }
        var out: [(id: CGWindowID, side: CGFloat)] = []
        for w in items.filter({ visible.contains($0.id) }) + items.filter({ !visible.contains($0.id) }) {
            guard let side = need[w.id] else { continue }
            let old = held[w.id] ?? .zero
            // 눈에 띄지 않는 차이면 다시 찍지 않는다
            guard side > max(old.width, old.height) * 1.05 else { continue }
            let long = max(w.frame.width, w.frame.height, 1), short = min(w.frame.width, w.frame.height)
            let added = side * side * short / long - old.width * old.height
            guard total + added <= limit else { continue }
            total += added
            out.append((w.id, side))
        }
        return out
    }
}
