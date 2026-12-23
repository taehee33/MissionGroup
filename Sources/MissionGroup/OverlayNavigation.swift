import CoreGraphics
import Foundation

/// 창 보기의 키보드 이동 계산
enum OverlayNavigation {
    enum Direction { case up, down, left, right }

    /// 멈출 수 있는 타일 하나 (접힌 묶음은 맨 앞 카드, 펼친 묶음은 그 안의 창들)
    struct Stop: Equatable {
        let id: CGWindowID
        let display: CGDirectDisplayID
        let rect: CGRect   // 전역 좌표
    }

    /// 화살표로 옮겨 갈 타일. 배치가 줄 단위(같은 줄은 세로 중심이 같음)라 줄을 따라 움직이고,
    /// 줄이나 화면의 끝이면 그쪽에 붙은 모니터로 넘어간다. 갈 곳이 없으면 nil.
    static func move(from cur: Stop, _ dir: Direction, stops: [Stop], displays: [DisplayArea]) -> Stop? {
        let same = stops.filter { $0.display == cur.display && $0.id != cur.id }
        let sameRow = { (s: Stop) in abs(s.rect.midY - cur.rect.midY) < 1 }
        switch dir {
        case .left:
            if let s = same.filter({ sameRow($0) && $0.rect.midX < cur.rect.midX }).max(by: { $0.rect.midX < $1.rect.midX }) { return s }
        case .right:
            if let s = same.filter({ sameRow($0) && $0.rect.midX > cur.rect.midX }).min(by: { $0.rect.midX < $1.rect.midX }) { return s }
        case .up:
            let above = same.filter { !sameRow($0) && $0.rect.midY < cur.rect.midY }
            if let s = nearestX(in: lastRow(above), to: cur) { return s }
        case .down:
            let below = same.filter { !sameRow($0) && $0.rect.midY > cur.rect.midY }
            if let s = nearestX(in: firstRow(below), to: cur) { return s }
        }
        return enter(from: cur, dir, stops: stops, displays: displays)
    }

    /// Tab 순서: 화면(왼쪽→오른쪽) → 줄(위→아래) → 왼쪽부터. 끝에서 처음으로 돌아간다.
    static func step(from cur: Stop?, by delta: Int, stops: [Stop], displays: [DisplayArea]) -> Stop? {
        let order = displays.sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) }
            .flatMap { d in readingOrder(stops.filter { $0.display == d.id }) }
        guard !order.isEmpty else { return nil }
        guard let cur, let i = order.firstIndex(where: { $0.id == cur.id }) else {
            return delta > 0 ? order.first : order.last
        }
        return order[((i + delta) % order.count + order.count) % order.count]
    }

    private static func enter(from cur: Stop, _ dir: Direction, stops: [Stop], displays: [DisplayArea]) -> Stop? {
        guard let here = displays.first(where: { $0.id == cur.display })?.bounds else { return nil }
        // 그 방향으로 떨어진 거리. 그쪽에 있지 않으면 nil
        let gap = { (b: CGRect) -> CGFloat? in
            let g = switch dir {
            case .left: here.minX - b.maxX
            case .right: b.minX - here.maxX
            case .up: here.minY - b.maxY
            case .down: b.minY - here.maxY
            }
            return g >= -1 ? g : nil
        }
        let horizontal = dir == .left || dir == .right
        let off = { (b: CGRect) in horizontal ? abs(b.midY - here.midY) : abs(b.midX - here.midX) }
        let next = displays
            .filter { d in d.id != cur.display && stops.contains { $0.display == d.id } }
            .compactMap { d in gap(d.bounds).map { (d.id, $0, off(d.bounds)) } }
            .min { ($0.1, $0.2) < ($1.1, $1.2) }
        guard let next else { return nil }
        let there = stops.filter { $0.display == next.0 }
        switch dir {
        case .up: return nearestX(in: lastRow(there), to: cur)
        case .down: return nearestX(in: firstRow(there), to: cur)
        case .left, .right:
            guard let y = there.min(by: { abs($0.rect.midY - cur.rect.midY) < abs($1.rect.midY - cur.rect.midY) })?.rect.midY else { return nil }
            let row = there.filter { abs($0.rect.midY - y) < 1 }.sorted { $0.rect.midX < $1.rect.midX }
            return dir == .right ? row.first : row.last
        }
    }

    private static func firstRow(_ s: [Stop]) -> [Stop] {
        guard let y = s.map(\.rect.midY).min() else { return [] }
        return s.filter { abs($0.rect.midY - y) < 1 }
    }

    private static func lastRow(_ s: [Stop]) -> [Stop] {
        guard let y = s.map(\.rect.midY).max() else { return [] }
        return s.filter { abs($0.rect.midY - y) < 1 }
    }

    private static func nearestX(in row: [Stop], to cur: Stop) -> Stop? {
        row.min { abs($0.rect.midX - cur.rect.midX) < abs($1.rect.midX - cur.rect.midX) }
    }

    private static func readingOrder(_ s: [Stop]) -> [Stop] {
        var rest = s, out: [Stop] = []
        while !rest.isEmpty {
            let row = firstRow(rest)
            out += row.sorted { $0.rect.midX < $1.rect.midX }
            rest.removeAll { r in row.contains { $0.id == r.id } }
        }
        return out
    }
}
