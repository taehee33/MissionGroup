import AppKit
import ScreenCaptureKit

struct WindowItem: Identifiable {
    let id: CGWindowID
    let title: String
    let appName: String
    let bundleID: String
    let pid: pid_t
    let frame: CGRect          // 전역 좌표 (주 디스플레이 좌상단 원점)
    let zIndex: Int            // 0 = 가장 앞
    let appIcon: NSImage?      // 렌더링마다 조회하지 않도록 목록 만들 때 한 번만
    var image: CGImage?
    var isMinimized = false
    /// 같은 앱의 창끼리 묶는 이름
    var groupKey: String { bundleID.isEmpty ? "pid:\(pid)" : bundleID }
}

extension Array where Element == WindowItem {
    /// 가장 최근에 쓴 창. macOS는 쓴 창을 맨 앞으로 올리므로 가장 앞에 있는 창이 곧 최근에 쓴 창이다.
    /// 최소화된 창은 언제 썼는지 알 수 없어 뺀다. 창이 하나뿐이면 가릴 것이 없으므로 nil.
    var mostRecentID: CGWindowID? {
        guard count > 1 else { return nil }
        return filter { !$0.isMinimized }.min { $0.zIndex < $1.zIndex }?.id
    }
}

enum WindowCatalog {
    static var hasScreenCapturePermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestScreenCapturePermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// 앱 시작 직후 ScreenCaptureKit 연결을 미리 맺어 둔다 (첫 창 보기 지연 감소)
    static func warmUp() async {
        guard hasScreenCapturePermission else { return }
        _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)  // 첫 호출만 ~70ms
        _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    }

    private static let excludedBundles: Set<String> = ["com.apple.dock", "com.apple.WindowManager"]

    /// 현재 Space에 보이는 일반 창 목록 (썸네일 없음). CGWindowList로 동기 조회라 수 ms 안에 끝난다.
    /// 결과는 앞 → 뒤 순서.
    @MainActor static func quickList() -> [WindowItem] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var apps: [pid_t: (name: String, bundle: String, icon: NSImage?)] = [:]
        var result: [WindowItem] = []
        let myPID = ProcessInfo.processInfo.processIdentifier
        for (i, info) in list.enumerated() {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bd = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bd),
                  frame.width >= 80, frame.height >= 60,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            if apps[pid] == nil {
                let ra = NSRunningApplication(processIdentifier: pid)
                apps[pid] = (ra?.localizedName ?? info[kCGWindowOwnerName as String] as? String ?? "",
                             ra?.bundleIdentifier ?? "", ra?.icon)
            }
            let app = apps[pid]!
            guard !excludedBundles.contains(app.bundle) else { continue }
            // 우리 앱 창(설정 등)은 ScreenCaptureKit이 찍지 못하므로 AppKit으로 바로 그린다
            var image: CGImage?
            if pid == myPID {
                guard let w = NSApp.windows.first(where: { $0.windowNumber == Int(id) }),
                      w.isVisible, w.level == .normal else { continue }
                image = snapshot(of: w)
            }
            result.append(WindowItem(
                id: id,
                title: info[kCGWindowName as String] as? String ?? "",
                appName: app.name, bundleID: app.bundle, pid: pid,
                frame: frame, zIndex: i, appIcon: app.icon, image: image))
        }
        return result.filter { !isPopup($0, among: result) }
    }

    /// 크롬 다운로드·번역·프로필 말풍선 같은 보조 창: 같은 앱의 큰 창 안에 완전히 들어가 있는 작은 창.
    /// 이런 창이 맨 앞에 있으면 묶음 대표가 되어 앱 전체가 작게 그려진다.
    /// 말풍선에도 제목이 붙는 경우가 있어, 제목이 있으면 아주 작을 때(넓이 1/6 미만)만 거른다.
    private static func isPopup(_ w: WindowItem, among all: [WindowItem]) -> Bool {
        let area = w.frame.width * w.frame.height
        let ratio: CGFloat = w.title.isEmpty ? 2 : 6
        return all.contains { o in
            o.id != w.id && o.pid == w.pid &&
            o.frame.width * o.frame.height > area * ratio &&
            o.frame.insetBy(dx: -1, dy: -1).contains(w.frame)
        }
    }

    /// 우리 앱 창을 제목 막대까지 포함해 그림으로
    @MainActor static func snapshot(of window: NSWindow) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    /// 앱의 창이 지금 보이지 않는 다른 데스크탑(전체 화면 포함)에 있는지.
    /// 비공개 함수를 쓰며, 찾지 못하면 false.
    static func hasWindowOnOtherSpace(pid: pid_t) -> Bool {
        guard let spaces = spaceFunctions,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bd = info[kCGWindowBounds as String] as? NSDictionary,
                  let f = CGRect(dictionaryRepresentation: bd), f.width >= 150, f.height >= 100 else { return false }
            let other = spaces.copy(spaces.connection(), 6, [id] as CFArray)?.takeRetainedValue() as? [Int]   // 6 = 현재가 아닌 데스크탑
            return other?.isEmpty == false
        }
    }

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let spaceFunctions: (connection: ConnectionFn, copy: CopySpacesFn)? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let c = dlsym(h, "CGSMainConnectionID"), let s = dlsym(h, "CGSCopySpacesForWindows") else { return nil }
        return (unsafeBitCast(c, to: ConnectionFn.self), unsafeBitCast(s, to: CopySpacesFn.self))
    }()

    /// 최소화된 창과 다른 데스크탑의 창까지, 지금 존재하는 모든 창 번호
    static func allWindowIDs() -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    /// 캡처에 쓸 SCWindow (창 번호 → SCWindow)
    /// includeOffscreen: 최소화된 창처럼 화면에 없는 창도 포함
    static func shareableWindows(includeOffscreen: Bool = false) async throws -> [CGWindowID: SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: !includeOffscreen)
        var m: [CGWindowID: SCWindow] = [:]
        for w in content.windows where (includeOffscreen || w.isOnScreen) && w.windowLayer == 0 { m[w.windowID] = w }
        return m
    }

    /// maxSide: 썸네일 긴 변의 최대 픽셀 수
    /// 완전히 투명하게 찍히면(최소화된 창에서 있을 수 있음) nil
    static func captureIfVisible(_ window: SCWindow, maxSide: CGFloat) async -> CGImage? {
        guard let img = try? await capture(window, maxSide: maxSide) else { return nil }
        return opaque(img) == nil ? nil : img
    }

    static func capture(_ window: SCWindow, maxSide: CGFloat = 900) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let fit = min(1, maxSide / max(window.frame.width * scale, window.frame.height * scale))
        config.width = max(1, Int(window.frame.width * scale * fit))
        config.height = max(1, Int(window.frame.height * scale * fit))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return opaque(img) ?? img
    }

    /// 반투명(비브런시) 배경 창은 캡처하면 그 부분이 투명하게 찍힌다. 실제 화면에선 WindowServer가 뒤를 흐려
    /// 불투명해 보이지만, 썸네일은 뒤에 깔린 다른 타일이 비쳐 보여 넘겨받기 순간 깜빡였다(녹화로 확인).
    /// → 창 평균색 위에 합성해 불투명하게 만든다. 둥근 모서리 바깥(거의 투명)은 그대로 둔다.
    nonisolated static func opaque(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w > 0, h > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let made: CGImage? = px.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space, bitmapInfo: info) else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let p = raw.bindMemory(to: UInt8.self)
            // 평균색 (premultiplied 합 / 알파 합)
            var sr = 0, sg = 0, sb = 0, sa = 0
            var i = 0
            let step = max(1, (w * h) / 40_000) * 4
            while i < p.count { sr += Int(p[i]); sg += Int(p[i+1]); sb += Int(p[i+2]); sa += Int(p[i+3]); i += step }
            guard sa > 0 else { return nil }
            let ar = sr * 255 / sa, ag = sg * 255 / sa, ab = sb * 255 / sa
            // 불투명도 a → 덮개 c = min(1, 4a). 결과 = 원본(premul) + 평균색 × (c − a)
            i = 0
            while i < p.count {
                let a = Int(p[i+3])
                if a < 255 && a > 0 {
                    let c = min(255, a * 4)
                    let k = c - a
                    p[i]   = UInt8(min(255, Int(p[i])   + ar * k / 255))
                    p[i+1] = UInt8(min(255, Int(p[i+1]) + ag * k / 255))
                    p[i+2] = UInt8(min(255, Int(p[i+2]) + ab * k / 255))
                    p[i+3] = UInt8(c)
                }
                i += 4
            }
            return ctx.makeImage()
        }
        return made
    }
}
