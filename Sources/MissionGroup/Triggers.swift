import AppKit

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

/// 트랙패드 N손가락(기본 4) 위로 쓸기 → onUp, 아래로 쓸기 → onDown.
/// 시스템의 Mission Control 제스처를 꺼야 둘이 동시에 실행되지 않는다.
final class ThreeFingerSwipeMonitor {
    private typealias MTCallback = @convention(c) (Int32, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (UnsafeRawPointer, MTCallback) -> Void
    private typealias StartFn = @convention(c) (UnsafeRawPointer, Int32) -> Void
    private typealias StopFn = @convention(c) (UnsafeRawPointer) -> Void

    // MTTouch 구조체: stride 96바이트, normalized.y 오프셋 36
    private static let touchStride = 96
    private static let normYOffset = 36
    private static let threshold: Float = 0.12

    /// 인식할 손가락 수 (3 또는 4)
    nonisolated(unsafe) static var fingers: Int32 = 4
    nonisolated(unsafe) private static var onUp: (() -> Void)?
    nonisolated(unsafe) private static var onDown: (() -> Void)?
    nonisolated(unsafe) private static var startY: Float?
    nonisolated(unsafe) private static var fired = false

    private var devices: [UnsafeRawPointer] = []
    private var register: RegisterFn?, unregister: RegisterFn?, startFn: StartFn?, stopFn: StopFn?
    private var wakeObserver: NSObjectProtocol?

    private(set) var isRunning = false

    init(onUp: @escaping () -> Void, onDown: @escaping () -> Void) {
        Self.onUp = onUp
        Self.onDown = onDown
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
              let pCreate = dlsym(h, "MTDeviceCreateList"),
              let pReg = dlsym(h, "MTRegisterContactFrameCallback"),
              let pUnreg = dlsym(h, "MTUnregisterContactFrameCallback"),
              let pStart = dlsym(h, "MTDeviceStart"),
              let pStop = dlsym(h, "MTDeviceStop")
        else { return false }

        let create = unsafeBitCast(pCreate, to: CreateListFn.self)
        register = unsafeBitCast(pReg, to: RegisterFn.self)
        unregister = unsafeBitCast(pUnreg, to: RegisterFn.self)
        startFn = unsafeBitCast(pStart, to: StartFn.self)
        stopFn = unsafeBitCast(pStop, to: StopFn.self)

        guard let list = create()?.takeUnretainedValue() else { return false }
        devices = (0..<CFArrayGetCount(list)).compactMap { CFArrayGetValueAtIndex(list, $0) }
        for d in devices {
            register?(d, Self.callback)
            startFn?(d, 0)
        }
        isRunning = !devices.isEmpty

        // 잠자기 후 콜백이 끊기는 경우가 있어 재등록
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.restart() }
        return isRunning
    }

    func stop() {
        for d in devices {
            unregister?(d, Self.callback)
            stopFn?(d)
        }
        devices = []
        isRunning = false
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    private func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }

    private static let callback: MTCallback = { _, data, count, _, _ in
        guard let data else { return 0 }
        if count == fingers {
            var sum: Float = 0
            for i in 0..<Int(count) {
                sum += data.load(fromByteOffset: i * touchStride + normYOffset, as: Float.self)
            }
            let y = sum / Float(count)
            if let s = startY {
                if !fired {
                    let dy = y - s
                    if dy > threshold { fired = true; DispatchQueue.main.async { onUp?() } }
                    else if dy < -threshold { fired = true; DispatchQueue.main.async { onDown?() } }
                }
            } else {
                startY = y
            }
        } else if count == 0 {
            startY = nil
            fired = false
        } else {
            startY = nil  // 손가락 수가 바뀌면 기준점 리셋 (이미 실행됐으면 손 뗄 때까지 재실행 안 함)
        }
        return 0
    }
}
