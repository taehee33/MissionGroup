import SwiftUI
import Carbon

/// 오버레이(창 보기)를 띄우는 방법. 여러 개를 동시에 켤 수 있다.
enum HotCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var label: String {
        switch self {
        case .topLeft: "왼쪽 위"
        case .topRight: "오른쪽 위"
        case .bottomLeft: "왼쪽 아래"
        case .bottomRight: "오른쪽 아래"
        }
    }
}

/// 썸네일 캡처 화질. 낮출수록 캡처가 빨라지는 대신 썸네일이 흐려진다.
enum ThumbnailQuality: String, CaseIterable, Identifiable {
    case high, medium, low
    var id: String { rawValue }
    var label: String {
        switch self {
        case .high: "높음 (기본값)"
        case .medium: "보통"
        case .low: "낮음"
        }
    }
    /// 타일 크기 대비 캡처 해상도 배율
    var scale: CGFloat {
        switch self {
        case .high: 1.0
        case .medium: 0.6
        case .low: 0.35
        }
    }
    static var current: ThumbnailQuality {
        ThumbnailQuality(rawValue: UserDefaults.standard.string(forKey: SettingsKey.thumbnailQuality) ?? "") ?? .high
    }
}

enum SettingsKey {
    static let hotkeyEnabled = "trigger.hotkey.enabled"
    static let hotkeyKeyCode = "trigger.hotkey.keyCode"
    static let hotkeyModifiers = "trigger.hotkey.modifiers"   // Carbon 수식키
    static let hotkeyDisplay = "trigger.hotkey.display"
    static let hotCornerEnabled = "trigger.hotCorner.enabled"
    static let hotCorner = "trigger.hotCorner.corner"
    static let gestureEnabled = "trigger.gesture.enabled"
    static let gestureFingers = "trigger.gesture.fingers"
    static let hoverDelayMs = "overlay.hoverDelayMs"
    static let blurBackground = "overlay.blurBackground"
    static let blurAmount = "overlay.blurAmount"          // 0.0 ~ 1.0
    static let thumbnailQuality = "overlay.thumbnailQuality"
    static let thumbnailCache = "overlay.thumbnailCache"
    static let fadeMs = "overlay.fadeMs"
    static let windowMotion = "overlay.windowMotion"
    static let showWallpaper = "overlay.showWallpaper"
    static let showDesktops = "overlay.showDesktops"
    static let markRecent = "overlay.markRecent"
    static let recentColor = "overlay.recentColor"        // "최근" 표시 색: 기본 색 이름 또는 "#RRGGBB"
    static let expandedSize = "overlay.expandedSize"      // 펼친 그룹이 쓰는 화면 비율 0.3 ~ 0.9
    static let dockPreviewEnabled = "dockPreview.enabled"
    static let dockPreviewDelayMs = "dockPreview.delayMs"
    static let dockPreviewSize = "dockPreview.size"         // 썸네일 높이 (pt)
    static let dockPreviewWidth = "dockPreview.width"       // 썸네일 최대 너비 (pt)
    static let dockPreviewPanelWidth = "dockPreview.panelWidth"    // 화면 대비 0.3 ~ 0.95
    static let dockPreviewPanelHeight = "dockPreview.panelHeight"  // 화면 대비 0.2 ~ 0.75
    static let dockPreviewKeepDock = "dockPreview.keepDock"
    static let dockPreviewMarkRecent = "dockPreview.markRecent"
    static let dockPreviewRecentColor = "dockPreview.recentColor"
    static let dockPreviewRestoreAutoHide = "dockPreview.restoreAutoHide"  // 내부용: 자동 숨김을 되돌려야 함
    static let fixedOrder = "windows.fixedOrder"            // 앱 안의 창 순서 고정
    static let savedOrder = "windows.savedOrder"            // 내부용: 끌어서 정한 순서
    static let showDockIcon = "app.showDockIcon"
    static let autoCheckUpdates = "update.autoCheck"
    static let lastUpdateCheck = "update.lastCheck"         // Date
    static let skippedVersion = "update.skippedVersion"

    /// 추천 기본값
    static let defaultHoverDelayMs = 150.0   // 일반적인 "멈춤 의도" 감지 기준(100~200ms)의 중간
    static let defaultFadeMs = 100.0         // 열고 닫을 때 페이드 시간
    static let defaultBlurAmount = 0.8       // 뒤 화면 윤곽은 남기고 썸네일은 또렷하게
    static let defaultExpandedSize = 0.55    // 펼친 그룹: 화면 절반 남짓 (너무 크지도 작지도 않게)
    static let defaultDockPreviewDelayMs = 150.0
    static let dockPreviewSpeeds: [(name: String, ms: Double)] = [
        ("즉시", 0), ("빠르게", 50), ("보통", defaultDockPreviewDelayMs), ("느리게", 400),
    ]
    static let defaultDockPreviewSize = 130.0
    static let defaultDockPreviewWidth = 260.0
    static let defaultDockPreviewPanelWidth = 0.9
    static let defaultDockPreviewPanelHeight = 0.75
    static let defaultHotkeyKeyCode = kVK_UpArrow
    static let defaultHotkeyModifiers = optionKey | cmdKey
    static let defaultHotkeyDisplay = "⌥+⌘+↑"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            dockPreviewEnabled: false,
            dockPreviewKeepDock: true,
            dockPreviewMarkRecent: true,
            dockPreviewRecentColor: RecentColor.defaultValue,
            dockPreviewDelayMs: defaultDockPreviewDelayMs,
            dockPreviewSize: defaultDockPreviewSize,
            dockPreviewWidth: defaultDockPreviewWidth,
            dockPreviewPanelWidth: defaultDockPreviewPanelWidth,
            dockPreviewPanelHeight: defaultDockPreviewPanelHeight,
            fixedOrder: true,
            showDockIcon: false,
            autoCheckUpdates: true,
            hotkeyEnabled: true,
            hotkeyKeyCode: defaultHotkeyKeyCode,
            hotkeyModifiers: defaultHotkeyModifiers,
            hotkeyDisplay: defaultHotkeyDisplay,
            hotCornerEnabled: false,
            hotCorner: HotCorner.topLeft.rawValue,
            gestureEnabled: false,
            gestureFingers: 4,
            hoverDelayMs: defaultHoverDelayMs,
            blurBackground: true,
            blurAmount: defaultBlurAmount,
            thumbnailQuality: ThumbnailQuality.high.rawValue,
            thumbnailCache: true,
            fadeMs: defaultFadeMs,
            windowMotion: true,
            showWallpaper: true,
            showDesktops: false,
            markRecent: true,
            recentColor: RecentColor.defaultValue,
            expandedSize: defaultExpandedSize,
        ])
    }
}

// MARK: - Hotkey recorder

enum KeyFormatter {
    static func carbonModifiers(_ f: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        if f.contains(.shift) { m |= shiftKey }
        return m
    }

    static let fKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]

    /// 전역 단축키로 써도 되는 조합인지. ⇧만으로는 일반 글자 입력(⇧+A = "A")과 구분되지 않아 받지 않는다.
    static func isValidHotkey(keyCode: Int, carbonModifiers m: Int) -> Bool {
        fKeys.contains(keyCode) || m & (cmdKey | controlKey | optionKey) != 0
    }

    /// 맥북에서 fn + 키로 입력되는 키들 → fn을 붙여 원래 키 모양으로 표시
    static let fnKeys: [Int: String] = [
        kVK_PageUp: "↑", kVK_PageDown: "↓", kVK_Home: "←", kVK_End: "→", kVK_ForwardDelete: "⌫",
    ]

    static func display(keyCode: Int, carbonModifiers m: Int, characters: String?) -> String {
        var parts: [String] = fnKeys[keyCode] != nil ? ["fn"] : []
        if m & controlKey != 0 { parts.append("⌃") }
        if m & optionKey != 0 { parts.append("⌥") }
        if m & shiftKey != 0 { parts.append("⇧") }
        if m & cmdKey != 0 { parts.append("⌘") }
        parts.append(keyName(keyCode: keyCode, characters: characters))
        return parts.joined(separator: "+")
    }

    /// 예전 형식("⌃⌥M", "fn⌃↑")을 "+" 구분 형식으로 변환
    static func addPlus(_ s: String) -> String {
        guard !s.contains("+") else { return s }
        var rest = Substring(s)
        var parts: [String] = []
        if rest.hasPrefix("fn") { parts.append("fn"); rest = rest.dropFirst(2) }
        while let c = rest.first, "⌃⌥⇧⌘".contains(c) { parts.append(String(c)); rest = rest.dropFirst() }
        if !rest.isEmpty { parts.append(String(rest)) }
        return parts.joined(separator: "+")
    }

    static func keyName(keyCode: Int, characters: String?) -> String {
        if let name = fnKeys[keyCode] ?? special[keyCode] { return name }
        // 화살표·기능키 등은 비공개 영역 문자(U+F700~)로 와서 "?"로 보이므로 걸러냄
        if let c = characters, let u = c.unicodeScalars.first,
           !(0xE000...0xF8FF).contains(u.value), !CharacterSet.controlCharacters.contains(u),
           !c.trimmingCharacters(in: .whitespaces).isEmpty {
            return c.uppercased()
        }
        return "Key\(keyCode)"
    }

    static let special: [Int: String] = [
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_Space: "Space", kVK_Tab: "⇥", kVK_Return: "↩", kVK_Escape: "⎋",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_Delete: "⌫",
        ]
}

/// 클릭 후 원하는 키 조합을 누르면 저장. ESC = 취소. ⌘·⌃·⌥ 중 하나 이상이 있어야 한다(F키 제외).
struct HotkeyRecorder: View {
    @AppStorage(SettingsKey.hotkeyKeyCode) private var keyCode = SettingsKey.defaultHotkeyKeyCode
    @AppStorage(SettingsKey.hotkeyModifiers) private var modifiers = SettingsKey.defaultHotkeyModifiers
    @AppStorage(SettingsKey.hotkeyDisplay) private var display = SettingsKey.defaultHotkeyDisplay
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Button(recording ? "키 조합을 누르세요… (ESC 취소)" : display) {
                recording ? stop() : start()
            }
            .frame(minWidth: 140)
            .help("클릭한 뒤 원하는 키 조합을 누르면 바뀝니다")

            Button("기본값") {
                keyCode = SettingsKey.defaultHotkeyKeyCode
                modifiers = SettingsKey.defaultHotkeyModifiers
                display = SettingsKey.defaultHotkeyDisplay
            }
            .disabled(recording || (keyCode == SettingsKey.defaultHotkeyKeyCode && modifiers == SettingsKey.defaultHotkeyModifiers))
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let code = Int(e.keyCode)
            if code == kVK_Escape { stop(); return nil }
            let mods = KeyFormatter.carbonModifiers(e.modifierFlags)
            guard KeyFormatter.isValidHotkey(keyCode: code, carbonModifiers: mods) else { NSSound.beep(); return nil }
            keyCode = code
            modifiers = mods
            display = KeyFormatter.display(keyCode: code, carbonModifiers: mods, characters: e.charactersIgnoringModifiers)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
