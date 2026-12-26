import AppKit

/// 앱 안에서 창을 늘어놓는 순서를 고정한다 (기본값, 설정에서 최근에 쓴 순으로 바꿀 수 있음). 창 보기와 Dock 미리보기가 같은 순서를 쓴다.
/// 끌어서 옮긴 순서가 있으면 그대로, 나머지 창은 만들어진 순서로 그 뒤에 놓는다.
/// 창 번호로 기억하므로 창을 닫거나 앱을 다시 켜면 그 창의 자리는 잊는다.
struct WindowOrder {
    /// 앱(groupKey) → 끌어서 정한 창 순서
    private(set) var saved: [String: [CGWindowID]] = [:]

    func arrange(_ windows: [WindowItem]) -> [WindowItem] {
        guard let key = windows.first?.groupKey else { return windows }
        let rank = Dictionary((saved[key] ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // 창 번호는 만들어질 때마다 커진다
        return windows.sorted { (rank[$0.id] ?? .max, $0.id) < (rank[$1.id] ?? .max, $1.id) }
    }

    /// `windows` 안에서 `id` 창을 `target` 창의 자리로 옮긴다.
    mutating func move(_ id: CGWindowID, to target: CGWindowID, in windows: [WindowItem]) {
        var ids = arrange(windows).map(\.id)
        guard let key = windows.first?.groupKey, id != target,
              let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return }
        ids.insert(ids.remove(at: from), at: to)
        // 지금 보이지 않는 창(다른 모니터·데스크탑)의 자리는 그대로 두고, 보이는 창의 자리에만 새 순서를 채운다
        let shown = Set(ids)
        var rest = ids[...]
        saved[key] = (saved[key] ?? []).map { shown.contains($0) ? rest.removeFirst() : $0 } + rest
    }

    // MARK: 저장

    /// 순서 고정이 꺼져 있으면 nil (최근에 쓴 순서)
    static func load() -> WindowOrder? {
        guard UserDefaults.standard.bool(forKey: SettingsKey.fixedOrder) else { return nil }
        let raw = UserDefaults.standard.dictionary(forKey: SettingsKey.savedOrder) as? [String: [Int]] ?? [:]
        return WindowOrder(saved: raw.mapValues { $0.compactMap { CGWindowID(exactly: $0) } })
    }

    /// 없어진 창은 빼고 저장한다
    func save() {
        let alive = WindowCatalog.allWindowIDs()
        let kept = saved.mapValues { $0.filter(alive.contains).map(Int.init) }.filter { !$0.value.isEmpty }
        UserDefaults.standard.set(kept, forKey: SettingsKey.savedOrder)
    }
}

/// 끌고 있는 창. 좌표는 그 창이 그려지는 뷰 기준.
struct WindowDrag {
    let id: CGWindowID
    /// 잡은 곳에서 썸네일 중심까지
    let grab: CGSize
    var point: CGPoint
    /// 방금 자리를 바꾼 창. 자리를 바꾼 뒤에도 마우스 밑에 있으면 다시 바꾸며 왔다 갔다 하므로 벗어날 때까지 무시한다.
    private var last: CGWindowID?

    init(id: CGWindowID, rect: CGRect, at p: CGPoint) {
        self.id = id
        grab = CGSize(width: rect.midX - p.x, height: rect.midY - p.y)
        point = p
    }

    var center: CGPoint { CGPoint(x: point.x + grab.width, y: point.y + grab.height) }

    func moved(_ rect: CGRect) -> CGRect {
        CGRect(x: center.x - rect.width / 2, y: center.y - rect.height / 2, width: rect.width, height: rect.height)
    }

    /// 마우스가 `hit` 창 위로 왔다. 자리를 바꿔야 하면 그 창.
    mutating func target(over hit: CGWindowID?) -> CGWindowID? {
        guard hit != last else { return nil }
        last = hit == id ? nil : hit
        return last
    }
}
