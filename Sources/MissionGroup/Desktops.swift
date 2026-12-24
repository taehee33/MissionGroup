import AppKit

/// 데스크탑(Space) 하나
struct Desktop: Identifiable, Equatable {
    let id: Int
    let isCurrent: Bool
    /// 전체 화면 앱이 차지한 데스크탑
    let isFullScreen: Bool
    /// "데스크탑 1"처럼 붙일 번호. 전체 화면이면 nil
    let number: Int?
}

/// 모니터별 데스크탑 목록. 비공개 함수로 읽으며, 찾지 못하거나 형식이 바뀌었으면 빈 목록을 돌려준다.
enum Desktops {
    @MainActor static func current() -> [CGDirectDisplayID: [Desktop]] {
        guard let f = functions,
              let list = f.copy(f.connection())?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        return parse(list, displays: NSScreen.screens.map { ($0.displayID, uuid(of: $0.displayID)) })
    }

    /// '각각의 Spaces가 있는 디스플레이'가 꺼져 있으면 모니터 이름이 UUID 대신 "Main" 하나로 온다 → 첫 화면(주 모니터)에만.
    static func parse(_ list: [[String: Any]], displays: [(id: CGDirectDisplayID, uuid: String?)]) -> [CGDirectDisplayID: [Desktop]] {
        var out: [CGDirectDisplayID: [Desktop]] = [:]
        var number = 0   // 미션 컨트롤처럼 번호는 모니터를 넘어 이어진다
        for entry in list {
            guard let name = entry["Display Identifier"] as? String,
                  let spaces = entry["Spaces"] as? [[String: Any]] else { continue }
            let current = (entry["Current Space"] as? [String: Any])?["id64"] as? Int
            let desktops = spaces.compactMap { s -> Desktop? in
                guard let id = s["id64"] as? Int, let type = s["type"] as? Int, type == 0 || type == 4 else { return nil }
                if type == 0 { number += 1 }
                return Desktop(id: id, isCurrent: id == current, isFullScreen: type == 4, number: type == 0 ? number : nil)
            }
            let display = name == "Main" ? displays.first?.id : displays.first { $0.uuid == name }?.id
            if let display { out[display] = desktops }
        }
        return out
    }

    private static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let id = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, id) as String?
    }

    // MARK: 창

    /// 데스크탑에 있는 창 번호 (최소화된 창은 빼고). 순서는 뜻이 없다.
    static func windowIDs(on desktop: Int) -> Set<CGWindowID> {
        guard let f = functions, let copy = windowsFunction else { return [] }
        var set: UInt64 = 0, clear: UInt64 = 0
        let ids = copy(f.connection(), 0, [desktop] as CFArray, 2, &set, &clear)?.takeRetainedValue() as? [Int] ?? []   // 2 = 최소화 제외
        return Set(ids.map { CGWindowID($0) })
    }

    // MARK: 전환

    enum SwitchResult { case arrived, shortcutOff, failed }

    /// 시스템의 '왼쪽/오른쪽 Spaces로 이동' 단축키(기본 ⌃←/⌃→)를 대신 눌러 한 칸씩 옮겨 간다.
    /// 시스템이 직접 전환하므로 Dock·미션 컨트롤과 상태가 어긋나지 않는다. 마우스가 있는 모니터에서 움직인다.
    @MainActor static func go(to id: Int, on display: CGDirectDisplayID) async -> SwitchResult {
        var presses = 0
        while let list = current()[display], let here = list.firstIndex(where: \.isCurrent),
              let there = list.firstIndex(where: { $0.id == id }) {
            if here == there { return .arrived }
            guard presses < 32 else { break }   // 사용자가 동시에 옮기는 경우 등에 끝없이 돌지 않게
            guard let key = shortcut(toRight: there > here) else { return .shortcutOff }
            presses += 1
            press(key)
            // 실제로 옮겨진 것을 보고 다음 칸으로
            let deadline = Date().addingTimeInterval(1.5)
            while current()[display]?.first(where: \.isCurrent)?.id == list[here].id {
                guard Date() < deadline else { return .failed }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return .failed
    }

    /// 사용자가 다른 키로 바꿔 두었어도 그 키를 쓴다. 꺼져 있으면 nil.
    private static func shortcut(toRight: Bool) -> (key: CGKeyCode, flags: CGEventFlags)? {
        guard let h = skyLight, let e = dlsym(h, "CGSIsSymbolicHotKeyEnabled"),
              let v = dlsym(h, "CGSGetSymbolicHotKeyValue") else { return nil }
        let id: Int32 = toRight ? 81 : 79
        var char: UInt16 = 0, key: UInt16 = 0, mods: UInt32 = 0
        guard unsafeBitCast(e, to: (@convention(c) (Int32) -> Bool).self)(id),
              unsafeBitCast(v, to: HotKeyValueFn.self)(id, &char, &key, &mods) == 0, key != 0xFFFF else { return nil }
        return (key, CGEventFlags(rawValue: UInt64(mods)))
    }

    private static func press(_ s: (key: CGKeyCode, flags: CGEventFlags)) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: s.key, keyDown: down)
            e?.flags = s.flags
            e?.post(tap: .cghidEventTap)
        }
    }

    // MARK: 추가·삭제

    /// 한 모니터에 새 데스크탑을 만든다. 손쉬운 사용 권한 필요.
    @MainActor static func add(on display: CGDirectDisplayID) async -> Bool {
        let before = current()[display]?.count ?? 0
        guard before > 0 else { return false }
        return await pressInMissionControl(kAXPressAction, on: { addButton(on: display) }) {
            (current()[display]?.count ?? 0) > before
        }
    }

    /// 데스크탑을 지운다. 그 안의 창은 시스템이 옆 데스크탑으로 옮긴다. 손쉬운 사용 권한 필요.
    @MainActor static func remove(_ id: Int, on display: CGDirectDisplayID) async -> Bool {
        await pressInMissionControl("AXRemoveDesktop", on: {
            // 미션 컨트롤의 버튼에는 번호표가 없어 순서로 찾는다. 개수가 다르면 엉뚱한 것을 지울 수 있으니 누르지 않는다.
            let list = current()[display] ?? [], buttons = desktopButtons(on: display)
            guard list.count == buttons.count, let i = list.firstIndex(where: { $0.id == id && $0.number != nil }) else { return nil }
            return buttons[i]
        }) {
            current()[display]?.contains { $0.id == id } == false
        }
    }

    /// 데스크탑을 만들고 지우는 일은 시스템만 할 수 있어, 미션 컨트롤을 잠깐 열고 진짜 버튼을 대신 누른다.
    /// 창 보기 패널이 화면을 덮고 있을 때 부르면 미션 컨트롤은 그 뒤에 가려진다.
    @MainActor private static func pressInMissionControl(_ action: String, on find: () -> AXUIElement?,
                                                         until done: () -> Bool) async -> Bool {
        guard missionControlScreens().isEmpty, toggleMissionControl() else { return false }
        var ok = false
        let button = await poll(2, find)
        if let button, AXUIElementPerformAction(button, action as CFString) == .success {
            ok = await poll(1.5) { done() ? true : nil } ?? false
        }
        // 실패했어도 우리가 연 미션 컨트롤은 닫는다. 버튼을 못 찾았으면 열렸는지 알 수 없으니 연 만큼 되돌린다.
        if button == nil || !missionControlScreens().isEmpty { _ = toggleMissionControl() }
        _ = await poll(1.5) { missionControlScreens().isEmpty ? true : nil }
        return ok
    }

    @MainActor private static func poll<T>(_ seconds: TimeInterval, _ check: () -> T?) async -> T? {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if let v = check() { return v }
            guard Date() < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func toggleMissionControl() -> Bool {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else { return false }   // -2 = RTLD_DEFAULT
        unsafeBitCast(f, to: (@convention(c) (CFString, Int32) -> Void).self)("com.apple.expose.awake" as CFString, 0)
        return true
    }

    /// 열려 있는 미션 컨트롤의 모니터별 화면. 닫혀 있으면 비어 있다.
    /// macOS 27은 WindowManager 바로 아래, 그 전에는 Dock의 "mc" 아래에 있다.
    private static func missionControlScreens() -> [AXUIElement] {
        ["com.apple.WindowManager", "com.apple.dock"].flatMap { bundle -> [AXUIElement] in
            guard let p = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return [] }
            let app = AXUIElementCreateApplication(p.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 1)
            return children(of: bundle == "com.apple.dock" ? child(of: app, "mc") ?? app : app)
                .filter { attribute($0, kAXIdentifierAttribute) as? String == "mc.display" }
        }
    }

    private static func spacesBar(on display: CGDirectDisplayID) -> AXUIElement? {
        missionControlScreens().first { attribute($0, "AXDisplayID") as? CGDirectDisplayID == display }
            .flatMap { child(of: $0, "mc.spaces") }
    }
    private static func addButton(on display: CGDirectDisplayID) -> AXUIElement? {
        spacesBar(on: display).flatMap { child(of: $0, "mc.spaces.add") }
    }
    private static func desktopButtons(on display: CGDirectDisplayID) -> [AXUIElement] {
        spacesBar(on: display).flatMap { child(of: $0, "mc.spaces.list") }.map(children) ?? []
    }

    private static func child(of e: AXUIElement, _ id: String) -> AXUIElement? {
        children(of: e).first { attribute($0, kAXIdentifierAttribute) as? String == id }
    }
    private static func children(of e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    // MARK: 비공개 함수

    private typealias HotKeyValueFn = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias WindowsFn = @convention(c) (Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>) -> Unmanaged<CFArray>?
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias CopyFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let windowsFunction = skyLight.flatMap { dlsym($0, "CGSCopyWindowsWithOptionsAndTags") }.map { unsafeBitCast($0, to: WindowsFn.self) }
    private static let functions: (connection: ConnectionFn, copy: CopyFn)? = {
        guard let h = skyLight,
              let c = dlsym(h, "CGSMainConnectionID"), let s = dlsym(h, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(c, to: ConnectionFn.self), unsafeBitCast(s, to: CopyFn.self))
    }()
}
