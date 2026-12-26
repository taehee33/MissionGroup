import AppKit
import SwiftUI
import ScreenCaptureKit

// MARK: - Model

@MainActor
final class OverlayModel: ObservableObject {
    enum State { case loading, needsPermission, ready([WindowItem]), failed(String) }
    @Published var state: State = .loading
    /// 열 때마다 증가. 이전에 열었을 때의 늦은 결과가 덮어쓰지 않게 하고, 뷰 상태(펼침 등)를 초기화하는 데 쓴다.
    @Published private(set) var generation = 0
    /// false = 타일이 실제 창 위치에 있음, true = 격자 자리에 도착. 이 값이 바뀌면서 창이 스르르 움직인다.
    @Published var settled = true
    /// 진짜 창 ↔ 썸네일 넘겨받기 시간. 출발·도착 순간(타일이 실제 창에 정확히 겹친 때)에 패널 전체를 이만큼 페이드.
    /// 타일과 배경을 따로 투명하게 하면 둘 다 반투명한 순간 배경이 창 영역에 비쳐 깜빡이므로,
    /// 패널 창 자체의 투명도(WindowServer가 합성)로 한 번에 넘긴다.
    static let handoff: TimeInterval = 0.08
    /// 패널 전체 페이드 (컨트롤러가 채움)
    var onReveal: () -> Void = {}
    /// 닫는 중 → 늦게 온 출발 신호(대비 타이머 등)로 다시 펼쳐지지 않게
    private var closing = false
    /// 클릭해서 고른 창 (닫힐 때 맨 위로 날아가게)
    @Published var selectedID: CGWindowID?
    /// 미션 컨트롤처럼 빠르게 출발해서 부드럽게 멈추는, 튕김 없는 곡선
    static let moveDuration: TimeInterval = 0.38
    /// 처음부터 끝까지 고르게 가속·감속 (앞쪽에서 휙 튀어나가지 않도록)
    static let moveAnimation = Animation.timingCurve(0.3, 0.05, 0.2, 1, duration: moveDuration)
    /// 이 시각까지는 움직이는 중 → 썸네일 교체·캡처를 미뤄 버벅임 방지
    private var motionUntil = Date.distantPast
    var isMoving: Bool { Date() < motionUntil }
    /// 움직이는 동안 true. 이때는 마우스 호버로 그룹이 펼쳐지는 등 배치가 바뀌지 않게 막는다.
    @Published private(set) var moving = false
    /// 움직임마다 증가. 여는 움직임의 끝 신호가 그사이 시작된 닫는 움직임을 끝난 것으로 만들지 않게 한다.
    private var motionID = 0

    private func beginMotion() {
        motionUntil = Date().addingTimeInterval(Self.moveDuration)
        moving = true
        motionID += 1
        let id = motionID
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.moveDuration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, id == self.motionID else { return }
                self.moving = false
                self.drainInputs()
            }
        }
    }
    static var movesWindows: Bool { UserDefaults.standard.bool(forKey: SettingsKey.windowMotion) }

    /// 격자 자리로 이동 시작. 타일이 실제 창 위치에 그려진 첫 프레임이 화면에 나간 뒤에 불러야 움직임이 보인다.
    func settleIfNeeded(force: Bool = false) {
        guard !settled, !closing else { return }
        // 썸네일이 없는 창은 실제 자리에서 날아올 수 없어(투명) 패널이 덮는 순간 그 창이 통째로 사라졌다 나타났다.
        // 그래서 모든 창 썸네일이 준비될 때까지 출발을 잠깐 미룬다 (첫 캡처는 보통 수십 ms, 최대 flyDeadline까지)
        if !force, Date() < flyDeadline, case .ready(let items) = state,
           items.contains(where: { $0.image == nil }) { return }
        beginMotion()
        withAnimation(Self.moveAnimation) { settled = true }
        // 출발 직후 아직 거의 안 움직였을 때 진짜 창 → 썸네일로 넘겨받기 (패널 페이드 인)
        onReveal()
    }

    /// 창 타일이 없는 화면(빈 화면 등)에서도 배경은 나타나도록 하는 대비책
    func settleFallback(after delay: TimeInterval) {
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation else { return }
                self.settleIfNeeded(force: true)
            }
        }
    }
    /// 썸네일을 기다려 줄 수 있는 한도
    static let flyWait: TimeInterval = 0.3
    private var flyDeadline = Date.distantPast

    /// 닫을 때 실제 창 자리로 되돌아가기. 실제 창 자리에 도착하면 `arrived`.
    /// (패널 페이드 아웃은 컨트롤러가 도착 후에 한다 → 어긋난 썸네일과 진짜 창이 겹쳐 보이지 않음)
    func unsettle(arrived: @escaping () -> Void) {
        beginMotion()
        withAnimation(Self.moveAnimation, completionCriteria: .logicallyComplete) {
            settled = false
        } completion: {
            arrived()
        }
    }
    /// 닫기 시작. 이후의 입력은 모두 무시하고, 움직임이 끊기지 않게 새 캡처도 시작하지 않는다.
    func beginClosing() {
        closing = true
        if drag != nil { drag = nil; order?.save() }
        queue = []
        hoverTask?.cancel()
        sharpenTask?.cancel()
        strip.stop()
    }
    var onClose: () -> Void = {}

    // MARK: 선택·펼침·검색

    /// 화면마다 같은 앱의 묶음이 있을 수 있어 화면과 함께 기억한다
    struct GroupRef: Equatable {
        let display: CGDirectDisplayID
        let id: String
    }
    /// 열 때의 전체 화면 구성
    private(set) var displays: [DisplayArea] = []
    /// 마우스나 키보드로 가리키고 있는 창 (모든 화면을 통틀어 하나)
    @Published private(set) var focusedID: CGWindowID?
    @Published private(set) var expanded: GroupRef?
    @Published private(set) var query = ""
    /// 검색에 맞는 창 (알맞은 순서). nil = 검색 중 아님
    @Published private(set) var matches: [CGWindowID]?
    private var focusFromKeyboard = false
    private var expandedFromKeyboard = false
    private var expandedSize = CGFloat(SettingsKey.defaultExpandedSize)
    private static let spring = Animation.spring(response: 0.34, dampingFraction: 0.82)

    /// 여는 중에 들어와 도착을 기다리는 입력 (온 순서대로)
    private var queue: [OverlayInput] = []
    private var opening: Bool { !settled || moving }

    /// 마지막으로 키를 눌렀을 때의 마우스 위치. 여기서 실제로 움직일 때까지 호버를 무시한다.
    /// (키로 배치가 바뀌면 가만히 있는 마우스 밑에 다른 창이 와서 선택을 빼앗는다)
    private var keyAnchor: CGPoint?
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    private var hoverDisplay: CGDirectDisplayID?
    private var hoverPending: GroupRef?
    private var hoverTask: Task<Void, Never>?

    private var items: [WindowItem] {
        if case .ready(let items) = state { return items }
        return []
    }

    /// 화면 위쪽의 데스크탑 줄
    let strip = DesktopStripModel()
    /// 닫은 뒤 옮겨 갈 데스크탑
    private(set) var pickedDesktop: (id: Int, display: CGDirectDisplayID)?

    /// 데스크탑을 만들거나 지우는 중. 뒤에서 미션 컨트롤이 열렸다 닫히므로 그동안은 닫지도, 입력을 받지도 않는다.
    @Published var editingDesktops = false
    var onAddDesktop: (CGDirectDisplayID) -> Void = { _ in }
    var onRemoveDesktop: (Desktop, CGDirectDisplayID) -> Void = { _, _ in }

    func loadStrip() {
        let gen = generation
        strip.load(displays: displays) { [weak self] in
            // 창 보기의 첫 캡처가 끝난 뒤에
            while let self, gen == self.generation, !self.closing, !Task.isCancelled, self.opening || !self.firstShotsDone {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private func resetInteraction() {
        displays = DisplayArea.current
        pickedDesktop = nil
        loadStrip()
        for i in displays.indices where strip.desktops[displays[i].id]?.isEmpty == false {
            displays[i].strip = DesktopStrip.height(screen: displays[i].bounds.height, notch: displays[i].notch)
        }
        expandedSize = UserDefaults.standard.double(forKey: SettingsKey.expandedSize)
        queue = []
        focusedID = nil
        expanded = nil
        order = WindowOrder.load()
        drag = nil
        query = ""
        matches = nil
        focusFromKeyboard = false
        expandedFromKeyboard = false
        keyAnchor = nil
        hoverDisplay = nil
        hoverPending = nil
        hoverTask?.cancel()
    }

    func layout(on display: DisplayArea) -> ExposeLayout {
        ExposeLayout(items: items.onDisplay(display.id, among: displays), matches: matches.map(Set.init),
                     origin: display.bounds.origin, bounds: display.gridSize,
                     expanded: expanded?.display == display.id ? expanded?.id : nil, expandedSize: expandedSize, top: display.strip,
                     order: order)
    }

    // MARK: 끌어서 순서 바꾸기

    /// 앱 안의 고정 순서 (nil = 최근에 쓴 순서)
    @Published private var order: WindowOrder?
    @Published private(set) var drag: WindowDrag?

    /// 펼친 그룹 안의 창만, 순서 고정이 켜져 있을 때 옮길 수 있다
    func dragged(from start: CGPoint, to p: CGPoint, on display: DisplayArea) {
        guard order != nil, !opening, !closing, !editingDesktops else { return }
        let layout = layout(on: display)
        guard let group = layout.expandedID else { return }
        if drag == nil {
            guard let slot = layout.topSlot(at: start), slot.groupID == group else { return }
            hoverTask?.cancel()
            drag = WindowDrag(id: slot.id, rect: slot.rect, at: start)
            focus(slot.id)
        }
        guard var d = drag else { return }
        d.point = p
        let hit = layout.slots.first { $0.groupID == group && $0.id != d.id && $0.hitRect.contains(p) }?.id
        let target = d.target(over: hit)
        drag = d
        if let target {
            withAnimation(Self.spring) {
                order?.move(d.id, to: target, in: layout.slots.filter { $0.groupID == group }.map(\.item))
            }
        }
    }

    func dropped(from start: CGPoint, at p: CGPoint, on display: DisplayArea) {
        guard drag != nil else {
            // 옮길 수 없는 창을 살짝 끌며 누른 것은, 같은 창 위에서 뗐으면 클릭으로 본다
            let layout = layout(on: display)
            if layout.topSlot(at: start)?.id == layout.topSlot(at: p)?.id { receive(.tap(p, display.id)) }
            return
        }
        withAnimation(Self.spring) { drag = nil }
        order?.save()
    }

    func receive(_ input: OverlayInput) {
        guard !closing, !editingDesktops else { return }
        guard opening else { handle(input); return }
        switch input {
        case .escape where queue.isEmpty:
            onClose()   // 열리는 도중에도 바로 닫을 수 있게
        case .query:
            // 이어서 친 글자는 마지막 것만 남긴다
            if case .query = queue.last { queue.removeLast() }
            queue.append(input)
        default:
            queue.append(input)
        }
    }

    private func drainInputs() {
        while !opening, !closing, !queue.isEmpty {
            handle(queue.removeFirst(), late: true)
        }
    }

    /// late: 여는 중에 들어왔던 입력
    private func handle(_ input: OverlayInput, late: Bool = false) {
        if case .tap(let p, let id) = input {
            guard let display = displays.first(where: { $0.id == id }) else { return }
            if let slot = layout(on: display).topSlot(at: p) {
                activate(slot.item)
            } else if !late {
                // 여는 중의 빈 곳 클릭은 아직 날아오던 창을 누르려던 것일 수 있어 닫지 않는다
                onClose()
            }
            return
        }
        if case .desktop(let desktop, let display) = input {
            if !desktop.isCurrent { pickedDesktop = (desktop.id, display) }
            onClose()
            return
        }
        if case .addDesktop(let display) = input {
            onAddDesktop(display)
            return
        }
        if case .removeDesktop(let desktop, let display) = input {
            onRemoveDesktop(desktop, display)
            return
        }

        // 키보드를 쓰기 시작하면 마우스가 하려던 펼치기·접기는 취소
        keyAnchor = mouseLocation()
        hoverPending = nil
        hoverTask?.cancel()

        switch input {
        case .tap, .desktop, .addDesktop, .removeDesktop: break
        case .query(let text): search(text)
        case .move(let dir):
            navigate { cur, stops in
                guard let cur else { return self.frontStop(in: stops) }
                return OverlayNavigation.move(from: cur, dir, stops: stops, displays: self.displays)
            }
        case .step(let delta):
            navigate { OverlayNavigation.step(from: $0, by: delta, stops: $1, displays: self.displays) }
        case .activate:
            if let item = items.first(where: { $0.id == focusedID }) { activate(item) }
        case .toggleGroup: toggleGroup()
        case .escape:
            if expanded != nil, expandedFromKeyboard { collapse() } else { onClose() }
        }
    }

    private func stops() -> [OverlayNavigation.Stop] {
        let layouts = displays.map { ($0, layout(on: $0)) }
        // 펼친 그룹이 있으면 그 안에서만 움직인다
        let targets = layouts.filter { $0.1.expandedID != nil }
        return (targets.isEmpty ? layouts : targets).flatMap { d, l in
            l.stops.map { .init(id: $0.id, display: d.id, rect: $0.rect.offsetBy(dx: d.bounds.minX, dy: d.bounds.minY)) }
        }
    }

    /// 창이 있는 자리. 묶음 뒤에 쌓인 창이면 그 묶음의 맨 앞 카드.
    private func stop(for id: CGWindowID, in stops: [OverlayNavigation.Stop]) -> OverlayNavigation.Stop? {
        if let s = stops.first(where: { $0.id == id }) { return s }
        for d in displays {
            let l = layout(on: d)
            guard let group = l.slots.first(where: { $0.id == id })?.groupID,
                  let front = l.stops.first(where: { $0.groupID == group }) else { continue }
            return stops.first { $0.id == front.id }
        }
        return nil
    }

    /// 아직 고른 것이 없을 때 시작할 자리: 지금 맨 앞에 있는 창
    private func frontStop(in stops: [OverlayNavigation.Stop]) -> OverlayNavigation.Stop? {
        for w in items.sorted(by: { $0.zIndex < $1.zIndex }) {
            if let s = stop(for: w.id, in: stops) { return s }
        }
        return nil
    }

    private func navigate(_ next: (OverlayNavigation.Stop?, [OverlayNavigation.Stop]) -> OverlayNavigation.Stop?) {
        let all = stops()
        let current = focusedID.flatMap { stop(for: $0, in: all) }
        guard let target = next(current, all) ?? current else { return }
        focus(target.id)
        // 마우스로 펼친 그룹도 키보드로 다루기 시작했으면 esc로 접을 수 있게
        if expanded != nil { expandedFromKeyboard = true }
    }

    private func focus(_ id: CGWindowID?) {
        focusFromKeyboard = id != nil
        if focusedID != id { focusedID = id }
    }

    private func toggleGroup() {
        if expanded != nil { collapse(); return }
        let all = stops()
        guard let s = focusedID.flatMap({ stop(for: $0, in: all) }) ?? frontStop(in: all),
              let display = displays.first(where: { $0.id == s.display }) else { return }
        focus(s.id)
        let l = layout(on: display)
        guard let group = l.slots.first(where: { $0.id == s.id })?.groupID, l.isMulti(group) else { return }
        expandedFromKeyboard = true
        withAnimation(Self.spring) { expanded = GroupRef(display: display.id, id: group) }
        sharpen(after: 0.4)
    }

    private func collapse() {
        expandedFromKeyboard = false
        withAnimation(Self.spring) { expanded = nil }
        focus(focusedID.flatMap { stop(for: $0, in: stops()) }?.id)
    }

    private func search(_ text: String) {
        guard text != query else { return }
        let found = WindowSearch.matches(text, in: items)
        let wasSearching = matches != nil
        expandedFromKeyboard = false
        withAnimation(Self.spring) {
            query = text
            matches = found
            if found != nil { expanded = nil }
        }
        if let found {
            focus(found.first)
            sharpen(after: 0.4)
        } else if wasSearching {
            // 검색을 지우면 고른 창이 든 묶음을 계속 가리킨다
            focus(focusedID.flatMap { stop(for: $0, in: stops()) }?.id)
        }
    }

    /// 창 목록에서 일부가 빠졌을 때 검색 결과와 선택을 다시 맞춘다
    private func refreshAfterRemoval() {
        if matches != nil { matches = WindowSearch.matches(query, in: items) }
        guard let id = focusedID, !items.contains(where: { $0.id == id }) else { return }
        focus(matches?.first)
    }

    /// 마우스가 이 화면의 p로 움직임 (nil = 화면을 벗어남)
    func hover(at p: CGPoint?, on display: DisplayArea) {
        // 날아가는 도중 마우스 밑의 그룹이 펼쳐지면 배치가 바뀌며 깜빡이므로 도착한 뒤에만
        guard !opening, !closing, drag == nil else { return }
        if let a = keyAnchor {
            let m = mouseLocation()
            guard hypot(m.x - a.x, m.y - a.y) > 2 else { return }
            keyAnchor = nil
        }
        // 다른 모니터로 이미 넘어간 뒤에 온 '벗어남'은 무시
        if p == nil, hoverDisplay != display.id { return }
        hoverDisplay = p == nil ? nil : display.id

        let layout = layout(on: display)
        if let id = p.flatMap({ layout.topSlot(at: $0)?.id }) {
            focusFromKeyboard = false
            if focusedID != id { focusedID = id }
        } else if !focusFromKeyboard, focusedID != nil {
            focusedID = nil
        }

        // 펼친 영역 안에 있으면 유지
        if let p, let exp = expanded, exp.display == display.id, layout.hotArea(exp.id)?.contains(p) == true {
            hoverTask?.cancel()
            hoverPending = exp
            return
        }

        let target = p.flatMap { layout.multiGroup(at: $0) }.map { GroupRef(display: display.id, id: $0) }
        guard target != hoverPending else { return }
        hoverPending = target
        hoverTask?.cancel()
        // 접기는 짧게, 펼치기는 설정값
        let delay = target == nil ? 90.0 : UserDefaults.standard.double(forKey: SettingsKey.hoverDelayMs)
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay)))
            guard let self, !Task.isCancelled, !self.closing else { return }
            self.expandedFromKeyboard = false
            withAnimation(Self.spring) { self.expanded = target }
            if target != nil { self.sharpen(after: 0.4) }
        }
    }

    // MARK: 목록·썸네일

    private var loadTask: Task<Void, Never>?
    /// 닫을 때 남겨 두는 작은 썸네일. 다음에 열 때 새 캡처가 올 때까지 먼저 보여준다.
    private var thumbCache: [CGWindowID: CGImage] = [:]
    /// 날아가는 동안 확대돼 보이므로 너무 작으면 흐림 → 600px (창 20개 ≈ 20MB)
    private static let cacheSide: CGFloat = 600

    func reload() {
        guard WindowCatalog.hasScreenCapturePermission else {
            WindowCatalog.requestScreenCapturePermission()
            state = .needsPermission
            return
        }
        generation += 1
        let gen = generation
        loadTask?.cancel()
        pendingImages = [:]
        selectedID = nil
        settled = !Self.movesWindows
        closing = false
        motionID += 1   // 닫다가 다시 열었으면 닫는 움직임의 끝 신호는 무시
        moving = false
        captureSources = [:]
        firstShotsDone = false
        sharpSides = [:]
        resetInteraction()
        flyDeadline = Date().addingTimeInterval(Self.flyWait)

        // 1) 창 목록은 동기로 바로 → 패널이 뜨는 첫 프레임부터 타일 배치
        var items = WindowCatalog.quickList()
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache) {
            for i in items.indices where items[i].image == nil { items[i].image = thumbCache[items[i].id] }
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        // 지금 없는 창의 캐시는 버림
        let ids = Set(items.map(\.id))
        thumbCache = thumbCache.filter { ids.contains($0.key) }
        state = .ready(items)
        let sides = ThumbnailSize.first(for: items, displays: displays, quality: ThumbnailQuality.current.scale)

        // 2) 썸네일은 앞쪽 창부터 병렬 캡처, 도착하는 대로 프레임 단위로 묶어서 반영
        loadTask = Task { [weak self] in
            guard let sc = try? await WindowCatalog.shareableWindows() else { return }
            guard let self, gen == self.generation else { return }
            // ScreenCaptureKit이 보이지 않는 창으로 판단한 것은 제외
            // (움직이는 중에 빼면 타일 배치가 통째로 바뀌며 깜빡이므로 끝난 뒤에)
            while self.isMoving { try? await Task.sleep(for: .milliseconds(20)) }
            guard gen == self.generation else { return }
            if case .ready(let cur) = self.state {
                let kept = cur.filter { sc[$0.id] != nil || $0.pid == myPID }
                if kept.count != cur.count {
                    self.state = .ready(kept)
                    self.refreshAfterRemoval()
                }
            }
            let targets = items.filter { $0.pid != myPID }.compactMap { i in sc[i.id].map { (id: i.id, window: $0, side: sides[i.id] ?? ThumbnailSize.firstLimit) } }
            // 이전 썸네일이 있는 창은 움직임이 끝난 뒤 캡처 (캡처가 GPU·WindowServer를 같이 써서 애니메이션이 끊김)
            let uncached = targets.filter { t in !items.contains { $0.id == t.id && $0.image != nil } }
            let cached = targets.filter { t in !uncached.contains { $0.id == t.id } }

            guard await self.capture(uncached, gen: gen) else { return }
            while self.isMoving { try? await Task.sleep(for: .milliseconds(30)) }
            guard gen == self.generation else { return }
            guard await self.capture(cached, gen: gen) else { return }
            // 3) 모두 채운 뒤, 실제로 보이는 크기보다 작게 찍은 창만 선명하게 다시
            self.captureSources = sc
            self.firstShotsDone = true
            self.sharpen()
        }
    }

    /// 열려 있는 채로 창 목록을 다시 읽는다. 이미 찍은 그림은 그대로 쓰고 새로 들어온 창만 찍는다.
    func refreshWindows() {
        guard case .ready(let old) = state, !closing else { return }
        let images = Dictionary(old.map { ($0.id, $0.image) }, uniquingKeysWith: { a, _ in a })
        var new = WindowCatalog.quickList()
        guard Set(new.map(\.id)) != Set(old.map(\.id)) else { return }
        for i in new.indices where new[i].image == nil { new[i].image = images[new[i].id] ?? strip.images[new[i].id] }
        withAnimation(Self.spring) { state = .ready(new) }
        refreshAfterRemoval()

        let gen = generation, myPID = ProcessInfo.processInfo.processIdentifier
        let sides = ThumbnailSize.first(for: new, displays: displays, quality: ThumbnailQuality.current.scale)
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let sc = try? await WindowCatalog.shareableWindows(), let self, gen == self.generation else { return }
            let targets = new.filter { $0.pid != myPID && images[$0.id].flatMap { $0 } == nil }
                .compactMap { i in sc[i.id].map { (id: i.id, window: $0, side: sides[i.id] ?? ThumbnailSize.firstLimit) } }
            guard await self.capture(targets, gen: gen) else { return }
            self.captureSources = sc
            self.firstShotsDone = true
            self.sharpen()
        }
    }

    /// 병렬로 찍어 오는 대로 반영한다. 도중에 닫히거나 취소되면 false.
    private func capture(_ list: [(id: CGWindowID, window: SCWindow, side: CGFloat)],
                         concurrency: Int = maxConcurrentCaptures, gen: Int) async -> Bool {
        await withTaskGroup(of: (CGWindowID, CGFloat, CGImage?).self) { group in
            var next = 0
            func addNext() {
                guard next < list.count else { return }
                let t = list[next]; next += 1
                group.addTask { (t.id, t.side, try? await WindowCatalog.capture(t.window, maxSide: t.side)) }
            }
            for _ in 0..<concurrency { addNext() }
            for await (id, side, img) in group {
                guard gen == self.generation, !Task.isCancelled else { group.cancelAll(); return false }
                addNext()
                sharpSides[id] = side
                if let img { self.enqueue(id, img, gen: gen) }
            }
            return true
        }
    }

    /// 첫 캡처가 끝난 뒤 다시 찍을 때 쓸 창 (비어 있으면 아직 첫 캡처 중)
    private var captureSources: [CGWindowID: SCWindow] = [:]
    /// 창이 하나도 없어 captureSources가 비어 있을 때도 첫 캡처가 끝났는지 알 수 있게
    private var firstShotsDone = false
    /// 창마다 마지막으로 요청한 크기. 창이 그보다 작게 찍혀도 같은 크기로 되풀이해 찍지 않게 한다.
    private var sharpSides: [CGWindowID: CGFloat] = [:]
    private var sharpenTask: Task<Void, Never>?

    /// 지금 배치에서 흐리게 보일 창만 실제 크기로 다시 찍는다.
    /// 큰 그림은 메모리를 많이 쓰므로 한 번에 둘씩만. after: 배치가 바뀌는 애니메이션이 끝날 때까지 기다릴 시간
    private func sharpen(after delay: TimeInterval = 0) {
        guard !captureSources.isEmpty, !closing else { return }
        sharpenTask?.cancel()
        let gen = generation
        sharpenTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, gen == self.generation, !self.closing else { return }
            let list = self.sharpenPlan().compactMap { t in self.captureSources[t.id].map { (id: t.id, window: $0, side: t.side) } }
            _ = await self.capture(list, concurrency: 2, gen: gen)
        }
    }

    private func sharpenPlan() -> [(id: CGWindowID, side: CGFloat)] {
        let slots = displays.flatMap { layout(on: $0).slots }.filter { $0.opacity > 0 }
        let need = ThumbnailSize.sharp(for: items, displays: displays, quality: ThumbnailQuality.current.scale,
                                       expandedSize: expandedSize,
                                       shown: Dictionary(slots.map { ($0.id, $0.rect) }, uniquingKeysWith: { a, _ in a }))
        var held: [CGWindowID: CGSize] = [:]
        for w in items {
            if let img = pendingImages[w.id] ?? w.image { held[w.id] = CGSize(width: img.width, height: img.height) }
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        return ThumbnailSize.plan(for: items.filter { $0.pid != myPID && (need[$0.id] ?? 0) > (sharpSides[$0.id] ?? 0) },
                                  need: need, held: held, visible: Set(slots.map(\.id)))
    }

    nonisolated private static let maxConcurrentCaptures = 8
    private var pendingImages: [CGWindowID: CGImage] = [:]
    private var flushScheduled = false

    private func enqueue(_ id: CGWindowID, _ img: CGImage, gen: Int) {
        pendingImages[id] = img
        scheduleFlush(gen: gen)
    }

    private func scheduleFlush(gen: Int) {
        guard !flushScheduled else { return }
        flushScheduled = true
        // 움직이는 중이면 끝난 뒤에 한꺼번에 반영
        let wait = max(1.0 / 60, motionUntil.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                guard gen == self.generation else { return }
                if self.isMoving { self.scheduleFlush(gen: gen); return }
                guard case .ready(var items) = self.state else { return }
                for i in items.indices { if let img = self.pendingImages[items[i].id] { items[i].image = img } }
                self.pendingImages = [:]
                self.state = .ready(items)
                // 출발 대기 중이었으면, 썸네일이 실제 창 자리에 그려진 다음 런루프에서 출발
                if !self.settled {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, gen == self.generation else { return }
                            self.settleIfNeeded()
                        }
                    }
                }
            }
        }
    }

    /// 닫힌 뒤 썸네일을 메모리에서 비운다 (다음에 열 때 어차피 새로 캡처)
    func clear() {
        if UserDefaults.standard.bool(forKey: SettingsKey.thumbnailCache), case .ready(let items) = state {
            let shots = items.compactMap { i in i.image.map { (i.id, $0) } }
            thumbCache = [:]
            let side = Self.cacheSide
            Task.detached(priority: .utility) {
                var small: [CGWindowID: CGImage] = [:]
                for (id, img) in shots { if let s = Self.downscale(img, maxSide: side) { small[id] = s } }
                let done = small
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    // 그사이 다시 열어 새로 찍은 게 있으면 그걸 우선
                    for (id, s) in done where self.thumbCache[id] == nil { self.thumbCache[id] = s }
                }
            }
        } else {
            thumbCache = [:]
        }
        loadTask?.cancel()
        loadTask = nil
        sharpenTask?.cancel()
        captureSources = [:]
        generation += 1   // 진행 중이던 캡처 결과가 늦게 도착해도 무시
        pendingImages = [:]
        state = .loading
    }

    nonisolated private static func downscale(_ img: CGImage, maxSide: CGFloat) -> CGImage? {
        let w = CGFloat(img.width), h = CGFloat(img.height)
        let f = min(1, maxSide / max(w, h))
        if f >= 1 { return img }
        let W = max(1, Int(w * f)), H = max(1, Int(h * f))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        return ctx.makeImage()
    }

    func activate(_ item: WindowItem) {
        selectedID = item.id
        onClose()
        // 손쉬운 사용(AX) 호출은 상대 앱 응답을 기다리느라 수십 ms 걸릴 수 있다.
        // 메인 스레드에서 하면 닫기 애니메이션 시작이 그만큼 밀리고 중간에 끊긴다 → 백그라운드에서.
        WindowActivator.focusInBackground(item)
        if !WindowActivator.isTrusted { PermissionGuide.shared.showOnce() }
    }
}

// MARK: - Panel

/// 키 패널이 아닌 모니터에서도 첫 클릭이 바로 먹게 한다 (기본은 첫 클릭을 포커스 옮기는 데만 쓴다)
final class OverlayHostingView: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class OverlayPanel: NSPanel {
    let host: OverlayHostingView
    /// 키 입력이 들어오기 직전. 어느 모니터의 패널이든 글 상자가 받도록 옮겨 온다.
    var onNeedsInput: (OverlayPanel) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(frame: NSRect, root: OverlayView) {
        host = OverlayHostingView(rootView: root)
        super.init(contentRect: frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        // 글 상자를 함께 얹기 위해 한 겹 감싼다
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.sizingOptions = []
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        contentView = content
    }

    override func becomeKey() {
        super.becomeKey()
        onNeedsInput(self)
    }

    override func sendEvent(_ event: NSEvent) {
        // 타일을 클릭하면 SwiftUI 뷰가 포커스를 가져갈 수 있다
        if event.type == .keyDown { onNeedsInput(self) }
        super.sendEvent(event)
    }
}

/// 모니터마다 패널 하나씩. 각 패널은 그 모니터에 있는 창만 보여준다.
/// 패널과 SwiftUI 호스팅 뷰는 한 번 만들어 재사용한다 (열 때마다 새로 만들면 느림).
@MainActor
final class OverlayController {
    static let shared = OverlayController()

    private var panels: [CGDirectDisplayID: OverlayPanel] = [:]
    private let model = OverlayModel()
    /// 키보드 입력을 받는 글 상자. 하나만 만들어 키 패널로 옮겨 다닌다.
    private lazy var input: OverlayKeyInput = {
        let v = OverlayKeyInput.make()
        v.onInput = { [weak self] in self?.model.receive($0) }
        return v
    }()
    private var resignObserver: NSObjectProtocol?
    private var shown = false

    /// 열기·닫기마다 증가. 닫는 도중 다시 열면(또 닫으면) 이전 닫기의 늦은 콜백과 대비 타이머가 끼어들지 못하게 한다.
    private var session = 0

    var isVisible: Bool { shown }
    /// 닫히는 애니메이션이 끝나 패널이 완전히 치워질 때까지 true
    var isOnScreen: Bool { shown || panels.values.contains { $0.isVisible } }

    /// 지금 열려 있는 패널들
    private var activePanels: [OverlayPanel] = []

    init() {
        model.onClose = { [weak self] in self?.close() }
        model.onAddDesktop = { [weak self] display in self?.editDesktops { await Desktops.add(on: display) } }
        model.onRemoveDesktop = { [weak self] desktop, display in
            self?.editDesktops { await Desktops.remove(desktop.id, on: display) }
        }
        model.onReveal = { [weak self] in
            guard let self, self.shown else { return }
            let panels = self.activePanels
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = OverlayModel.handoff
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panels.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    func toggle() { isVisible ? close() : show() }

    /// 시작 시 패널을 미리 만들어 첫 표시를 빠르게
    func prepare() {
        for screen in NSScreen.screens { _ = panel(for: screen, isPrimary: false) }
        _ = input
    }

    func show() {
        guard !shown else { return }
        // 화면 기록 권한이 없으면 빈 화면 대신 안내 창
        guard WindowCatalog.hasScreenCapturePermission else {
            PermissionGuide.shared.show()
            return
        }
        shown = true
        session += 1
        DockPreviewController.shared.hide()
        model.reload()
        input.reset()
        input.accepting = true
        // 바탕화면을 아직 못 찍었으면 다시 시도 (다음에 열 때부터 보임)
        if NSScreen.screens.contains(where: { Wallpaper.images[$0.displayID] == nil }) { Wallpaper.refresh() }

        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let ids = Set(screens.map(\.displayID))
        // 분리된 모니터의 패널 정리
        for (id, p) in panels where !ids.contains(id) { p.orderOut(nil); panels[id] = nil }

        NSApp.activate(ignoringOtherApps: true)
        var active: [OverlayPanel] = []
        for screen in screens {
            let isPrimary = NSMouseInRect(mouse, screen.frame, false)
            let p = panel(for: screen, isPrimary: isPrimary)
            active.append(p)
            p.alphaValue = 0
            if isPrimary { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
        }
        if !active.contains(where: { $0.isKeyWindow }) { active.first?.makeKeyAndOrderFront(nil) }
        activePanels = active
        if OverlayModel.movesWindows {
            // 창 이동 애니메이션: 타일은 실제 창 자리에서 출발.
            // 패널을 투명한 채로 먼저 새 첫 프레임(실제 창 자리)을 그려 두고, 출발 신호(settleIfNeeded)와 함께
            // 패널 전체를 짧게 페이드 인한다. (먼저 보이게 하면 지난번 마지막 화면이 한 프레임 빤짝 보임)
            active.forEach { $0.contentView?.layoutSubtreeIfNeeded(); $0.displayIfNeeded() }
            // 실제 출발 신호는 ExposeView가 첫 프레임을 그린 뒤 보냄. 타일이 없는 화면용 대비책만 여기서.
            model.settleFallback(after: OverlayModel.flyWait)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
                active.forEach { $0.animator().alphaValue = 1 }
            }
        }

        // 다른 앱으로 포커스가 넘어가면 닫기
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        }
    }

    func close() {
        guard shown, !model.editingDesktops else { return }
        shown = false
        input.accepting = false
        input.reset()
        model.beginClosing()
        session += 1
        let current = session
        let closing = panels.values.filter { $0.isVisible }
        var finished = false
        let finish = { [weak self] in
            // 애니메이션 완료 / 대비 타이머 중 먼저 온 쪽만
            guard !finished else { return }
            finished = true
            // 닫히는 도중 다시 열렸으면(그 뒤 또 닫혔어도) 이 닫기는 무효
            guard let self, self.session == current else { return }
            // 숨기기 전에 완전히 투명하게 → 다음에 열 때 이번 마지막 화면이 남아 보이지 않게
            closing.forEach { $0.alphaValue = 0; $0.orderOut(nil) }
            self.model.clear()
            // 닫혀 있는 동안 바탕화면을 다시 찍어 둔다 (데스크탑을 옮기는 중이면 밀리는 화면이 찍히므로 옮긴 뒤에)
            if self.model.pickedDesktop == nil { Wallpaper.refresh() }
        }
        if let desktop = model.pickedDesktop {
            // 다른 데스크탑으로: 창이 제자리로 돌아가는 것을 기다리지 않고 바로 걷은 뒤, 시스템의 전환 움직임에 맡긴다
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                closing.forEach { $0.animator().alphaValue = 0 }
            }) {
                MainActor.assumeIsolated {
                    finish()
                    guard self.session == current else { return }
                    self.go(to: desktop.id, on: desktop.display)
                }
            }
            return
        }
        if OverlayModel.movesWindows {
            // 타일이 실제 창 자리로 돌아가 정확히 겹치면 페이드 없이 패널을 치운다 (밑에 진짜 창이 그대로 있음)
            // 타일이 실제 창 자리에 정확히 도착한 뒤, 패널 전체를 짧게 페이드 아웃 → 밑의 진짜 창으로 넘겨준다.
            // 패널 창 투명도로 페이드하면 화면 = a·(타일) + (1-a)·(진짜 창) 이라 배경이 창 위에 비치지 않는다.
            let selected = model.selectedID
            let fadeOut = { [weak self] in
                // 그사이 다시 열렸으면 새로 열린 패널을 투명하게 만들지 않는다
                guard let self, self.session == current else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = OverlayModel.handoff
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    closing.forEach { $0.animator().alphaValue = 0 }
                }) {
                    MainActor.assumeIsolated { finish() }
                }
            }
            model.unsettle {
                MainActor.assumeIsolated {
                    // 고른 창이 실제로 맨 앞에 올라온 뒤에 페이드한다.
                    // (앱 활성화·창 올리기는 비동기라 늦을 수 있음 → 그 전에 페이드하면 고른 창 자리에
                    //  뒤에 있던 다른 창이 잠깐 비쳐 보이며 깜빡였다. 녹화로 확인)
                    Self.waitUntilFront(selected, deadline: Date().addingTimeInterval(0.5), then: fadeOut)
                }
            }
            // 혹시 완료 콜백이 안 오는 경우 대비
            DispatchQueue.main.asyncAfter(deadline: .now() + OverlayModel.moveDuration + OverlayModel.handoff + 0.9) {
                MainActor.assumeIsolated { finish() }
            }
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = UserDefaults.standard.double(forKey: SettingsKey.fadeMs) / 1000
            closing.forEach { $0.animator().alphaValue = 0 }
        }) {
            MainActor.assumeIsolated { finish() }
        }
    }

    private func editDesktops(_ edit: @escaping @MainActor () async -> Bool) {
        guard WindowActivator.isTrusted else {
            close()
            PermissionGuide.shared.show()
            return
        }
        model.editingDesktops = true
        let key = activePanels.first { $0.isKeyWindow }
        Task {
            // 배경이 불투명한 바탕화면으로 바뀐 것이 화면에 나간 뒤에 (흐리게·어둡게면 뒤의 미션 컨트롤이 비친다)
            try? await Task.sleep(for: .milliseconds(50))
            if await !edit() { NSSound.beep() }   // 더 만들 수 없을 때 등
            // 지운 데스크탑의 창이 지금 데스크탑으로 넘어왔거나, 지금 데스크탑이 지워져 옆으로 옮겨 왔을 수 있다
            model.refreshWindows()
            model.loadStrip()
            // 미션 컨트롤이 가져간 키 입력을 되찾는다
            NSApp.activate(ignoringOtherApps: true)
            (key ?? activePanels.first)?.makeKeyAndOrderFront(nil)
            model.editingDesktops = false
        }
    }

    private func go(to desktop: Int, on display: CGDirectDisplayID) {
        // 단축키를 대신 누르는 데 필요
        guard WindowActivator.isTrusted else { PermissionGuide.shared.show(); return }
        Task {
            let result = await Desktops.go(to: desktop, on: display)
            guard result == .shortcutOff else {
                try? await Task.sleep(for: .seconds(1))   // 밀리는 움직임이 끝난 뒤
                if !shown { Wallpaper.refresh() }
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.icon = AppIcon.image
            alert.messageText = "데스크탑 전환 단축키가 꺼져 있습니다"
            alert.informativeText = "시스템 설정 ▸ 키보드 ▸ 키보드 단축키 ▸ Mission Control에서 '왼쪽 Space로 이동'과 '오른쪽 Space로 이동'을 켜 주세요."
            alert.addButton(withTitle: "키보드 설정 열기")
            alert.addButton(withTitle: "취소")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
            }
        }
    }

    /// `id` 창이 일반 창들 중 맨 앞이 될 때까지 한 프레임 간격으로 확인 (최대 deadline까지)
    private static func waitUntilFront(_ id: CGWindowID?, deadline: Date, then action: @escaping () -> Void) {
        guard let id, Date() < deadline else { action(); return }
        // 다른 앱 창을 골랐으면 우리 앱이 비활성으로 바뀐 것까지 확인
        // (아직 활성인 채로 패널을 치우면 AppKit이 우리 설정 창을 대신 앞으로 올린다)
        let ours = NSApp.windows.contains { $0.windowNumber == Int(id) }
        if frontmostNormalWindow() == id && (ours || !NSApp.isActive) { action(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
            MainActor.assumeIsolated { waitUntilFront(id, deadline: deadline, then: action) }
        }
    }

    /// 현재 화면에서 가장 앞에 있는 일반(레이어 0) 창 번호
    private static func frontmostNormalWindow() -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list where (info[kCGWindowLayer as String] as? Int) == 0 {
            if let bd = info[kCGWindowBounds as String] as? NSDictionary,
               let f = CGRect(dictionaryRepresentation: bd), f.width < 80 || f.height < 60 { continue }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
        return nil
    }

    private func panel(for screen: NSScreen, isPrimary: Bool) -> OverlayPanel {
        let root = OverlayView(model: model, displayID: screen.displayID, displayBounds: screen.cgBounds,
                               isPrimary: isPrimary)
        if let p = panels[screen.displayID] {
            if p.frame != screen.frame { p.setFrame(screen.frame, display: false) }
            p.host.rootView = root
            return p
        }
        let p = OverlayPanel(frame: screen.frame, root: root)
        p.setFrame(screen.frame, display: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        // NSPanel은 기본적으로 앱이 비활성화되는 순간 바로 숨는다 → 창을 고르면(다른 앱 활성화)
        // 돌아가는 애니메이션 없이 팍 사라졌다. 끝까지 애니메이션한 뒤 직접 치운다.
        p.hidesOnDeactivate = false
        p.alphaValue = 0
        p.onNeedsInput = { [weak self] in self?.attachInput(to: $0) }
        panels[screen.displayID] = p
        return p
    }

    private func attachInput(to panel: OverlayPanel) {
        guard let content = panel.contentView else { return }
        if input.superview !== content { content.addSubview(input) }
        // 입력기의 후보 창이 검색어 표시 바로 아래에 뜨도록
        let strip = model.displays.first { $0.id == panel.screen?.displayID }?.strip ?? 0
        let origin = NSPoint(x: content.bounds.midX - 100, y: content.bounds.maxY - SearchField.bottom(strip: strip) - 24)
        if input.frame.origin != origin { input.setFrameOrigin(origin) }
        if panel.firstResponder !== input { panel.makeFirstResponder(input) }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// 전역 CG 좌표(주 디스플레이 좌상단 원점) 기준 화면 영역 — SCWindow.frame과 같은 좌표계
    var cgBounds: CGRect {
        CGDisplayBounds(displayID)
    }
}

/// 창을 화면에 배정할 때 쓰는 디스플레이 영역 (전역 CG 좌표)
struct DisplayArea {
    let id: CGDirectDisplayID
    let bounds: CGRect
    var scale: CGFloat = 2   // 포인트당 픽셀 수
    var notch: CGFloat = 0   // 카메라 때문에 위쪽에 비워 둘 높이
    /// 위쪽 데스크탑 줄의 높이 (끄면 0)
    var strip: CGFloat = 0
    /// 데스크탑 줄을 뺀, 창을 늘어놓을 크기
    var gridSize: CGSize { CGSize(width: bounds.width, height: bounds.height - strip) }

    @MainActor static var current: [DisplayArea] {
        NSScreen.screens.map { DisplayArea(id: $0.displayID, bounds: $0.cgBounds, scale: $0.backingScaleFactor, notch: $0.safeAreaInsets.top) }
    }

    /// 창과 가장 많이 겹치는 화면. 중심점으로 정하면 중심이 모든 화면 밖인 창이 일부가 보여도 빠진다.
    /// 똑같이 겹치면 앞의 화면, 어디와도 겹치지 않으면 nil → 한 창은 많아야 한 화면에만 배정된다.
    static func best(for frame: CGRect, among displays: [DisplayArea]) -> CGDirectDisplayID? {
        var best: (id: CGDirectDisplayID, area: CGFloat)?
        for d in displays {
            let r = d.bounds.intersection(frame)
            let area = r.width * r.height   // 겹치지 않으면 크기 0
            if area > (best?.area ?? 0) { best = (d.id, area) }
        }
        return best?.id
    }
}

extension Array where Element == WindowItem {
    /// `id` 화면에 배정된 창만 (순서 유지)
    func onDisplay(_ id: CGDirectDisplayID, among displays: [DisplayArea]) -> [WindowItem] {
        filter { DisplayArea.best(for: $0.frame, among: displays) == id }
    }
}

// MARK: - Views

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    let displayID: CGDirectDisplayID
    let displayBounds: CGRect
    let isPrimary: Bool
    @AppStorage(SettingsKey.showWallpaper) private var showWallpaper = true
    @AppStorage(SettingsKey.markRecent) private var markRecent = true
    @AppStorage(SettingsKey.blurBackground) private var blur = true
    @AppStorage(SettingsKey.blurAmount) private var blurAmount = SettingsKey.defaultBlurAmount

    var body: some View {
        ZStack {
            Group {
                if showWallpaper || model.editingDesktops, let wp = Wallpaper.images[displayID] {
                    // 미션 컨트롤처럼 창 뒤에 바탕화면이 보이게 (살짝 어둡게)
                    ZStack {
                        Image(decorative: wp, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: displayBounds.width, height: displayBounds.height)
                            .clipped()
                        Color.black.opacity(0.2)
                    }
                } else if blur {
                    // 블러 레이어의 투명도로 강도 조절 (0 = 블러 없음, 1 = 최대)
                    ZStack {
                        Color.black.opacity(0.35 * (1 - blurAmount))
                        VisualEffectBackground().opacity(blurAmount)
                        Color.black.opacity(0.25)
                    }
                } else {
                    Color.black.opacity(0.55)
                }
            }
            // 배경은 타일과 같은 짧은 넘겨받기 타이밍으로만 나타나고 사라진다.
            // 이동 내내 서서히 바꾸면 밑에 있는 진짜 창이 비쳐서 창이 두 벌로 보이며 빤짝임.
            .contentShape(Rectangle())
            .onTapGesture { model.receive(.tap(CGPoint(x: -1, y: -1), displayID)) }   // 빈 곳

            switch model.state {
            case .loading:
                if isPrimary { ProgressView().controlSize(.large) }
            case .needsPermission:
                if isPrimary { PermissionPrompt() }
            case .failed(let msg):
                if isPrimary {
                    Text("창 목록을 가져오지 못했습니다\n\(msg)").multilineTextAlignment(.center).foregroundStyle(.white)
                }
            case .ready(let all):
                let display = model.displays.first { $0.id == displayID }
                if all.onDisplay(displayID, among: model.displays).isEmpty {
                    if isPrimary { Text("열린 창이 없습니다").font(.title2).foregroundStyle(.white.opacity(0.8)) }
                } else if let display {
                    let layout = model.layout(on: display)
                    ExposeView(layout: layout, bounds: display.bounds,
                               settled: model.settled, focusedID: model.focusedID, selectedID: model.selectedID,
                               recentTiles: markRecent ? layout.recentTiles(all: all, searching: model.matches != nil) : [],
                               onHover: { model.hover(at: $0, on: display) },
                               onTap: { model.receive(.tap($0, displayID)) },
                               drag: model.drag,
                               onDrag: { model.dragged(from: $0, to: $1, on: display) },
                               onDrop: { model.dropped(from: $0, at: $1, on: display) })
                        .id(model.generation)   // 새로 열 때 펼침/호버 상태 초기화
                        .onAppear {
                            // 이 시점엔 타일이 실제 창 자리로 렌더 트리에 들어가 있음 → 다음 런루프에서 출발하면 거기서부터 움직인다
                            DispatchQueue.main.async { model.settleIfNeeded() }
                        }
                }
            }

            if let display = model.displays.first(where: { $0.id == displayID }), display.strip > 0,
               case .ready(let all) = model.state {
                DesktopStrip(desktops: model.strip.desktops[displayID] ?? [], display: display,
                             currentItems: all.onDisplay(displayID, among: model.displays), model: model.strip,
                             onPick: { model.receive(.desktop($0, displayID)) },
                             onAdd: { model.receive(.addDesktop(displayID)) },
                             onRemove: { model.receive(.removeDesktop($0, displayID)) })
                    .frame(maxHeight: .infinity, alignment: .top)
                    // 창과 함께 나타나고 사라진다. 투명할 때 아래의 빈 곳 클릭을 막지 않게.
                    .opacity(model.settled ? 1 : 0)
                    .allowsHitTesting(model.settled)
            }

            if isPrimary, model.matches != nil {
                SearchField(query: model.query, empty: model.matches?.isEmpty == true,
                            strip: model.displays.first { $0.id == displayID }?.strip ?? 0)
                    .opacity(model.settled ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// 검색 중일 때 화면 위쪽에 보이는 검색어와, 결과가 없을 때의 안내 (글자는 OverlayKeyInput이 받는다)
struct SearchField: View {
    let query: String
    let empty: Bool
    /// 위쪽 데스크탑 줄의 높이
    var strip: CGFloat = 0

    /// 노치·메뉴 막대 아래. 데스크탑 줄이 있으면 그 아래.
    private static func top(strip: CGFloat) -> CGFloat { strip > 0 ? strip + 12 : 44 }
    private static let height: CGFloat = 36
    /// 화면 위에서 표시 아래쪽까지의 거리. 타일은 이보다 아래에서 시작한다.
    static func bottom(strip: CGFloat) -> CGFloat { top(strip: strip) + height }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.7))
                Text(query).lineLimit(1).truncationMode(.head)
            }
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minWidth: 160, maxWidth: 480)
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: Self.height)
            .background(Capsule().fill(.black.opacity(0.65)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
            .padding(.top, Self.top(strip: strip))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if empty {
                VStack(spacing: 6) {
                    Text("검색 결과가 없습니다").font(.title2)
                    Text("esc를 누르면 검색어를 지웁니다").font(.callout).foregroundStyle(.white.opacity(0.7))
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            }
        }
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
