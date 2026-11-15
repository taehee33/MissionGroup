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
    static func quickList() -> [WindowItem] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var apps: [pid_t: (name: String, bundle: String, icon: NSImage?)] = [:]
        var result: [WindowItem] = []
        // 우리 앱 창(설정 등)은 ScreenCaptureKit이 찍지 못해 나중에 목록에서 빠지며 배치가 바뀌므로 처음부터 제외
        let myPID = ProcessInfo.processInfo.processIdentifier
        for (i, info) in list.enumerated() {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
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
            result.append(WindowItem(
                id: id,
                title: info[kCGWindowName as String] as? String ?? "",
                appName: app.name, bundleID: app.bundle, pid: pid,
                frame: frame, zIndex: i, appIcon: app.icon, image: nil))
        }
        return result
    }

    /// 캡처에 쓸 SCWindow (창 번호 → SCWindow)
    static func shareableWindows() async throws -> [CGWindowID: SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        var m: [CGWindowID: SCWindow] = [:]
        for w in content.windows where w.isOnScreen && w.windowLayer == 0 { m[w.windowID] = w }
        return m
    }

    /// maxSide: 썸네일 긴 변의 최대 픽셀 수
    static func capture(_ window: SCWindow, maxSide: CGFloat = 900) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let fit = min(1, maxSide / max(window.frame.width * scale, window.frame.height * scale))
        config.width = max(1, Int(window.frame.width * scale * fit))
        config.height = max(1, Int(window.frame.height * scale * fit))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
