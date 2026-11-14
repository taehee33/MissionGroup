import AppKit

// MARK: - Hot corner

/// 마우스가 지정 모서리에 잠깐 머물면 실행. 30Hz 폴링이라 권한이 필요 없다.
@MainActor
final class HotCornerMonitor {
    private var timer: Timer?
    private var corner: HotCorner = .topLeft
    private var armed = true
    private var enteredAt: Date?
    private let onTrigger: () -> Void

    private static let tolerance: CGFloat = 3
    private static let dwell: TimeInterval = 0.15

    init(onTrigger: @escaping () -> Void) { self.onTrigger = onTrigger }

    func start(corner: HotCorner) {
        self.corner = corner
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        enteredAt = nil
        armed = true
    }

    private func tick() {
        let p = NSEvent.mouseLocation
        let inCorner = NSScreen.screens.contains { s in
            let f = s.frame
            let c: CGPoint
            switch corner {
            case .topLeft: c = CGPoint(x: f.minX, y: f.maxY)
            case .topRight: c = CGPoint(x: f.maxX, y: f.maxY)
            case .bottomLeft: c = CGPoint(x: f.minX, y: f.minY)
            case .bottomRight: c = CGPoint(x: f.maxX, y: f.minY)
            }
            return abs(p.x - c.x) <= Self.tolerance && abs(p.y - c.y) <= Self.tolerance
        }

        guard inCorner else { armed = true; enteredAt = nil; return }
        guard armed else { return }
        if let t = enteredAt {
            if Date().timeIntervalSince(t) >= Self.dwell {
                armed = false   // 모서리를 벗어났다 다시 들어와야 재실행
                onTrigger()
            }
        } else {
            enteredAt = Date()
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
