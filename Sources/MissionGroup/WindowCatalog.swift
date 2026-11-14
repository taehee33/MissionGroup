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
        _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    }

    /// 현재 Space에 보이는 일반 창 목록 (썸네일 없음, 빠름). 캡처용 SCWindow도 함께 돌려준다.
    static func list() async throws -> [(item: WindowItem, window: SCWindow)] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        // 앞→뒤 순서는 CGWindowList 기준
        let order: [CGWindowID: Int] = {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
            var m: [CGWindowID: Int] = [:]
            for (i, info) in list.enumerated() {
                if let n = info[kCGWindowNumber as String] as? CGWindowID { m[n] = i }
            }
            return m
        }()

        var icons: [pid_t: NSImage?] = [:]
        return content.windows.compactMap { w -> (item: WindowItem, window: SCWindow)? in
            guard let app = w.owningApplication,
                  w.windowLayer == 0, w.isOnScreen,
                  w.frame.width >= 80, w.frame.height >= 60,
                  app.bundleIdentifier != "com.apple.dock",
                  app.bundleIdentifier != "com.apple.WindowManager"
            else { return nil }
            let pid = app.processID
            if icons[pid] == nil { icons[pid] = NSRunningApplication(processIdentifier: pid)?.icon }
            let item = WindowItem(
                id: w.windowID,
                title: w.title ?? "",
                appName: app.applicationName,
                bundleID: app.bundleIdentifier,
                pid: pid,
                frame: w.frame,
                zIndex: order[w.windowID] ?? Int.max,
                appIcon: icons[pid] ?? nil,
                image: nil
            )
            return (item, w)
        }
        .sorted { $0.item.zIndex < $1.item.zIndex }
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
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
