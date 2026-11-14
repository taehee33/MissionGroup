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
    var image: CGImage?
    var appIcon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

enum WindowCatalog {
    static var hasScreenCapturePermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestScreenCapturePermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// 현재 Space에 보이는 일반 창 목록 + 썸네일
    static func load(maxThumbSide: CGFloat = 900) async throws -> [WindowItem] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let myPID = ProcessInfo.processInfo.processIdentifier

        // 앞→뒤 순서는 CGWindowList 기준
        let order: [CGWindowID: Int] = {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
            var m: [CGWindowID: Int] = [:]
            for (i, info) in list.enumerated() {
                if let n = info[kCGWindowNumber as String] as? CGWindowID { m[n] = i }
            }
            return m
        }()

        let candidates = content.windows.filter { w in
            guard let app = w.owningApplication else { return false }
            return w.windowLayer == 0
                && w.isOnScreen
                && app.processID != myPID
                && w.frame.width >= 80 && w.frame.height >= 60
                && app.bundleIdentifier != "com.apple.dock"
                && app.bundleIdentifier != "com.apple.WindowManager"
        }

        return try await withThrowingTaskGroup(of: WindowItem.self) { group in
            for w in candidates {
                group.addTask {
                    let app = w.owningApplication!
                    var item = WindowItem(
                        id: w.windowID,
                        title: w.title ?? "",
                        appName: app.applicationName,
                        bundleID: app.bundleIdentifier,
                        pid: app.processID,
                        frame: w.frame,
                        zIndex: order[w.windowID] ?? Int.max,
                        image: nil
                    )
                    item.image = try? await capture(w, maxSide: maxThumbSide)
                    return item
                }
            }
            var result: [WindowItem] = []
            for try await item in group { result.append(item) }
            return result.sorted { $0.zIndex < $1.zIndex }
        }
    }

    private static func capture(_ window: SCWindow, maxSide: CGFloat) async throws -> CGImage {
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
