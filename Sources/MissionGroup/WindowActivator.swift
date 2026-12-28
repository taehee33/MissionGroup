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

    /// 우리 앱 창은 AppKit이라 메인에서, 다른 앱 창의 AX 올리기는 느릴 수 있어 백그라운드에서.
    /// 앱 활성화는 메인에서 우리 활성 상태를 명시적으로 넘겨준 뒤(yieldActivation) 요청한다.
    /// (그냥 activate만 하면 macOS 14+ 협조적 활성화에서 전환이 늦거나 애매하게 끝나,
    ///  오버레이를 치울 때 우리 앱이 아직 활성 상태라 설정 창이 대신 맨 앞으로 튀어나왔다)
    /// fromInactiveApp: 우리 앱이 비활성일 때(Dock 미리보기). 넘겨줄 활성 상태가 없어 activate 요청이
    /// 무시될 수 있으므로, 손쉬운 사용으로 상대 앱을 직접 맨 앞으로 만든다.
    static func focusInBackground(_ item: WindowItem, fromInactiveApp: Bool = false) {
        if item.pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.async { focus(item) }
            return
        }
        guard let app = NSRunningApplication(processIdentifier: item.pid) else { return }
        guard isTrusted else {
            DispatchQueue.main.async { NSApp.yieldActivation(to: app); app.activate() }
            return
        }
        DispatchQueue.global(qos: .userInteractive).async {
            let axApp = AXUIElementCreateApplication(item.pid)
            let window = findWindow(in: axApp, matching: item)
            // 최소화된 창을 펼치는 호출은 애니메이션이 끝날 때까지 늦어질 수 있다 → 앱부터 앞으로 가져온다
            if fromInactiveApp, item.isMinimized {
                AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            if let window {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
            if fromInactiveApp { AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            DispatchQueue.main.async {
                NSApp.yieldActivation(to: app)
                app.activate()
                // 일부 앱은 활성화 후 다른 창이 다시 올라오므로 한 번 더 raise
                if let window {
                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.05) {
                        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                    }
                }
            }
        }
    }

    static func focus(_ item: WindowItem) {
        // 우리 앱 창(설정 등)은 AppKit으로 직접
        if item.pid == ProcessInfo.processInfo.processIdentifier {
            if let w = NSApp.windows.first(where: { $0.windowNumber == Int(item.id) }) {
                NSApp.activate(ignoringOtherApps: true)
                if w.isMiniaturized { w.deminiaturize(nil) }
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

    /// Dock 자동 숨김을 되돌린 직후 가져온 창이 Dock 높이만큼 줄었으면 클릭 전 크기로 되돌린다.
    /// 위치와 너비는 그대로이고 높이만 줄었을 때만 손댄다 (사용자가 옮기거나 다른 앱이 배치한 창은 건드리지 않게).
    static func restoreHeightIfShrunk(_ item: WindowItem) {
        guard isTrusted, !item.isMinimized, item.pid != ProcessInfo.processInfo.processIdentifier else { return }
        for wait in [0.3, 1.0] {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + wait) {
                let axApp = AXUIElementCreateApplication(item.pid)
                AXUIElementSetMessagingTimeout(axApp, 1)
                guard let window = findWindow(in: axApp, matching: item), let now = frame(of: window),
                      now.origin == item.frame.origin, now.width == item.frame.width,
                      now.height < item.frame.height else { return }
                var size = item.frame.size
                guard let value = AXValueCreate(.cgSize, &size) else { return }
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            }
        }
    }

    /// 앱의 최소화된 창 (번호, 제목, 원래 크기). 상대 앱의 응답을 기다리므로 메인 스레드에서 부르지 않는다.
    static func minimizedWindows(pid: pid_t) -> [(id: CGWindowID, title: String, frame: CGRect)] {
        guard isTrusted else { return [] }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)   // 응답 없는 앱 때문에 미리보기가 늦어지지 않게
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows.compactMap { w in
            var min: CFTypeRef?, title: CFTypeRef?
            var id: CGWindowID = 0
            guard AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &min) == .success,
                  (min as? Bool) == true,
                  _AXUIElementGetWindow(w, &id) == .success, id != 0,
                  let f = frame(of: w), f.width > 0, f.height > 0 else { return nil }
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title)
            return (id, title as? String ?? "", f)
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
