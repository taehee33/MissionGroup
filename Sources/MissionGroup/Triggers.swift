import AppKit
import IOKit

// MARK: - Hot corner

/// macOS 핫코너처럼 마우스가 지정 모서리에 닿는 즉시 실행. 마우스 이동 이벤트로 감지해 권한이 필요 없다.
///
/// - 폴링 타이머를 쓰지 않는다: 메뉴바 전용 앱은 보이는 창이 없으면 App Nap에 들어가 타이머가 몇 초씩 밀린다.
/// - 마우스가 실제로 멈춰 서는 모서리만 인정한다. 여러 모니터에서 옆·위에 다른 화면이 붙은 모서리는
///   커서가 그대로 넘어가 버려 지나가는 순간에만 우연히 걸리거나 실수로 열리므로 제외한다 (macOS와 같은 동작).
@MainActor
final class HotCornerMonitor {
    private var monitors: [Any] = []
    private var corner: HotCorner = .topLeft
    private var armed = true
    private let onTrigger: () -> Void

    nonisolated private static let tolerance: CGFloat = 2
    private static let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

    init(onTrigger: @escaping () -> Void) { self.onTrigger = onTrigger }

    func start(corner: HotCorner) {
        self.corner = corner
        guard monitors.isEmpty else { return }
        // 다른 앱이 앞에 있을 때(global)와 우리 창이 앞에 있을 때(local) 모두 받아야 한다
        if let g = NSEvent.addGlobalMonitorForEvents(matching: Self.events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: Self.events, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.check() }
            return e
        }) { monitors.append(l) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        armed = true
    }

    private func check() {
        guard Self.isInCorner(corner, mouse: NSEvent.mouseLocation, screens: NSScreen.screens.map(\.frame)) else {
            armed = true
            return
        }
        guard armed else { return }
        armed = false   // 모서리를 벗어났다 다시 들어와야 재실행
        onTrigger()
    }

    /// 마우스가 어느 화면의 `corner` 모서리에 멈춰 있는지. 그 모서리 바깥 가로·세로 방향에
    /// 다른 화면이 있으면(커서가 넘어갈 수 있으면) 모서리로 치지 않는다.
    nonisolated static func isInCorner(_ corner: HotCorner, mouse p: CGPoint, screens: [CGRect]) -> Bool {
        screens.contains { f in
            let left = corner == .topLeft || corner == .bottomLeft
            let top = corner == .topLeft || corner == .topRight
            let c = CGPoint(x: left ? f.minX : f.maxX, y: top ? f.maxY : f.minY)
            guard abs(p.x - c.x) <= tolerance, abs(p.y - c.y) <= tolerance else { return false }
            // 모서리 바로 바깥(가로 방향, 세로 방향)에 다른 화면이 있는지
            let outX = CGPoint(x: left ? f.minX - 1 : f.maxX + 1, y: top ? f.maxY - 1 : f.minY + 1)
            let outY = CGPoint(x: left ? f.minX + 1 : f.maxX - 1, y: top ? f.maxY + 1 : f.minY - 1)
            return !screens.contains { $0 != f && ($0.contains(outX) || $0.contains(outY)) }
        }
    }
}

// MARK: - Multi-finger swipe (MultitouchSupport, 비공개 프레임워크)

/// 한 트랙패드에서 여러 손가락 위/아래 쓸기를 알아본다. 손을 모두 뗄 때까지 한 번만 인식한다.
struct SwipeRecognizer {
    enum Direction { case up, down }
    /// 이만큼 움직이면 쓸기로 본다. 트랙패드마다 크기가 달라(내장 약 77mm, 매직 약 110mm) 비율이 아닌 실제 거리로 잰다.
    static let threshold: Float = 9   // mm

    private var startY: Float?
    private var fired = false

    /// - Parameters:
    ///   - count: 지금 닿아 있는 손가락 수
    ///   - y: 손가락들의 평균 높이 (mm, 위가 +)
    mutating func update(count: Int, y: Float, fingers: Int) -> Direction? {
        guard count == fingers else {
            startY = nil   // 손가락 수가 바뀌면 기준점 리셋 (이미 실행됐으면 손 뗄 때까지 재실행 안 함)
            if count == 0 { fired = false }
            return nil
        }
        guard let s = startY else { startY = y; return nil }
        guard !fired, abs(y - s) > Self.threshold else { return nil }
        fired = true
        return y > s ? .up : .down
    }
}

/// 트랙패드 N손가락(기본 4) 위로 쓸기 → onUp, 아래로 쓸기 → onDown.
/// 시스템의 Mission Control 제스처를 꺼야 둘이 동시에 실행되지 않는다.
///
/// 매직 트랙패드는 앱을 켠 뒤에 연결되거나 끊겼다 다시 연결될 수 있어(그때마다 새 기기가 된다)
/// IOKit 알림으로 연결·해제를 지켜보다가 기기 목록을 다시 만든다.
final class ThreeFingerSwipeMonitor {
    private typealias MTCallback = @convention(c) (UnsafeRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (UnsafeRawPointer, MTCallback) -> Void
    private typealias StartFn = @convention(c) (UnsafeRawPointer, Int32) -> Int32
    private typealias StopFn = @convention(c) (UnsafeRawPointer) -> Int32
    private typealias SizeFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private struct API {
        let create: CreateListFn, register: RegisterFn, unregister: RegisterFn, start: StartFn, stop: StopFn
        let size: SizeFn?

        static let shared: API? = {
            guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
                  let create = dlsym(h, "MTDeviceCreateList"),
                  let reg = dlsym(h, "MTRegisterContactFrameCallback"),
                  let unreg = dlsym(h, "MTUnregisterContactFrameCallback"),
                  let start = dlsym(h, "MTDeviceStart"),
                  let stop = dlsym(h, "MTDeviceStop")
            else { return nil }
            return API(create: unsafeBitCast(create, to: CreateListFn.self),
                       register: unsafeBitCast(reg, to: RegisterFn.self),
                       unregister: unsafeBitCast(unreg, to: RegisterFn.self),
                       start: unsafeBitCast(start, to: StartFn.self),
                       stop: unsafeBitCast(stop, to: StopFn.self),
                       size: dlsym(h, "MTDeviceGetSensorSurfaceDimensions").map { unsafeBitCast($0, to: SizeFn.self) })
        }()
    }

    // MTTouch 구조체: stride 96바이트, normalized.y 오프셋 36
    private static let touchStride = 96
    private static let normYOffset = 36
    private static let fallbackHeight: Float = 77   // mm, 크기를 못 읽을 때 (내장 트랙패드 기준)

    /// 인식할 손가락 수 (3 또는 4)
    nonisolated(unsafe) static var fingers: Int32 = 4
    nonisolated(unsafe) private static var onUp: (() -> Void)?
    nonisolated(unsafe) private static var onDown: (() -> Void)?

    /// 기기별 인식 상태. 콜백은 기기마다 다른 스레드에서 올 수 있어 `lock`으로 지킨다.
    nonisolated(unsafe) private static var states: [UnsafeRawPointer: (height: Float, recognizer: SwipeRecognizer)] = [:]
    private static let lock = NSLock()

    private var devices: [UnsafeRawPointer] = []
    private var wakeObserver: NSObjectProtocol?
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pendingReload: DispatchWorkItem?

    /// 켜져 있는지. 연결된 트랙패드가 아직 없어도 켜져 있으면 true (연결되면 바로 붙는다).
    private(set) var isRunning = false

    init(onUp: @escaping () -> Void, onDown: @escaping () -> Void) {
        Self.onUp = onUp
        Self.onDown = onDown
    }

    func start() {
        guard !isRunning, API.shared != nil else { return }
        isRunning = true
        watchConnections()
        // 잠자기 후 콜백이 끊기는 경우가 있어 재등록
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleReload() }
        attach()
    }

    func stop() {
        isRunning = false
        pendingReload?.cancel()
        pendingReload = nil
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        detach()
    }

    /// 지금 연결된 모든 트랙패드에 콜백을 건다
    private func attach() {
        // 목록은 일부러 해제하지 않는다: 멈춘 직후에도 프레임워크 스레드가 기기를 잠깐 더 쓸 수 있다 (연결이 바뀔 때만 조금 남는다)
        guard let api = API.shared, let list = api.create()?.takeUnretainedValue() else { return }
        devices = (0..<CFArrayGetCount(list)).compactMap { CFArrayGetValueAtIndex(list, $0) }
        for d in devices {
            var w: Int32 = 0, h: Int32 = 0   // 1/100 mm
            let known = api.size?(d, &w, &h) == 0 && h > 0
            Self.lock.withLock { Self.states[d] = (known ? Float(h) / 100 : Self.fallbackHeight, SwipeRecognizer()) }
            api.register(d, Self.callback)
            _ = api.start(d, 0)
        }
    }

    private func detach() {
        guard let api = API.shared else { return }
        for d in devices {
            api.unregister(d, Self.callback)
            _ = api.stop(d)
        }
        devices = []
        Self.lock.withLock { Self.states = [:] }
    }

    /// 트랙패드가 연결되거나 끊기면 다시 붙는다
    private func watchConnections() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        notifyPort = port
        let changed: IOServiceMatchingCallback = { context, iterator in
            ThreeFingerSwipeMonitor.drain(iterator)
            guard let context else { return }
            Unmanaged<ThreeFingerSwipeMonitor>.fromOpaque(context).takeUnretainedValue().scheduleReload()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, type, IOServiceMatching("AppleMultitouchDevice"), changed,
                                                   Unmanaged.passUnretained(self).toOpaque(), &iterator) == KERN_SUCCESS
            else { continue }
            Self.drain(iterator)   // 비워야 다음 알림이 온다
            iterators.append(iterator)
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    /// 연결 직후에는 기기가 아직 준비 중일 수 있고 알림이 연달아 오기도 해서, 잠잠해진 뒤 한 번만 다시 붙는다
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.detach()
            self.attach()
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private static let callback: MTCallback = { device, data, count, _, _ in
        guard let device else { return 0 }
        var sum: Float = 0
        if let data {
            for i in 0..<Int(count) {
                sum += data.load(fromByteOffset: i * touchStride + normYOffset, as: Float.self)
            }
        } else if count > 0 { return 0 }
        let direction = lock.withLock { () -> SwipeRecognizer.Direction? in
            guard let height = states[device]?.height else { return nil }
            let y = count > 0 ? sum / Float(count) * height : 0
            return states[device]?.recognizer.update(count: Int(count), y: y, fingers: Int(fingers))
        }
        switch direction {
        case .up: DispatchQueue.main.async { onUp?() }
        case .down: DispatchQueue.main.async { onDown?() }
        case nil: break
        }
        return 0
    }
}

// MARK: - 시스템 제스처와 겹치는지

/// 시스템 설정 ▸ 트랙패드의 제스처 중 우리 쓸기와 겹치는 것 (읽기만 함)
enum SystemSwipeConflict {
    static func names(fingers: Int) -> [String] {
        // 내장 / 블루투스 트랙패드
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        let vertical = fingers == 3 ? "TrackpadThreeFingerVertSwipeGesture" : "TrackpadFourFingerVertSwipeGesture"
        var found: [String] = []
        if domains.contains(where: { value(vertical, $0, default: 2) != 0 }) {
            if value("showMissionControlGestureEnabled", "com.apple.dock", default: 1) != 0 { found.append("Mission Control") }
            if value("showAppExposeGestureEnabled", "com.apple.dock", default: 0) != 0 { found.append("앱 Exposé") }
        }
        if fingers == 3, domains.contains(where: { value("TrackpadThreeFingerDrag", $0, default: 0) != 0 }) {
            found.append("세 손가락으로 드래그하기")
        }
        return found
    }

    private static func value(_ key: String, _ domain: String, default fallback: Int) -> Int {
        CFPreferencesAppSynchronize(domain as CFString)
        return (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? NSNumber)?.intValue ?? fallback
    }
}
