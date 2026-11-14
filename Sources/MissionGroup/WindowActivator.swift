import AppKit
import ApplicationServices

/// AXUIElement → CGWindowID (비공개지만 AltTab 등 널리 쓰이는 안정 API)
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// 썸네일 클릭 시 "정확히 그 창"을 앞으로 가져온다. 손쉬운 사용 권한 필요.
enum WindowActivator {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func focus(_ item: WindowItem) {
        // 우리 앱 창(설정 등)은 AppKit으로 직접
        if item.pid == ProcessInfo.processInfo.processIdentifier {
            if let w = NSApp.windows.first(where: { $0.windowNumber == Int(item.id) }) {
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil)
            }
            return
        }
        let app = NSRunningApplication(processIdentifier: item.pid)
        guard isTrusted else {
            // 권한이 없으면 앱 단위로만 이동
            app?.activate()
            return
        }

        let axApp = AXUIElementCreateApplication(item.pid)
        if let window = findWindow(in: axApp, matching: item) {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        app?.activate()
        // 일부 앱은 activate 후 다른 창이 다시 올라오므로 한 번 더 raise
        if let window = findWindow(in: axApp, matching: item) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
        }
    }

    private static func findWindow(in axApp: AXUIElement, matching item: WindowItem) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }

        // 1순위: 창 ID 일치
        for w in windows {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(w, &wid) == .success, wid == item.id { return w }
        }
        // 2순위: 제목 + 위치 일치
        return windows.first { w in
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return (t as? String) == item.title && frame(of: w).map { $0.origin == item.frame.origin } == true
        }
    }

    private static func frame(of w: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sizeRef) == .success
        else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &p)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
}
