import SwiftUI

/// 오버레이(직접 만드는 Mission Control)를 띄우는 방법. 여러 개를 동시에 켤 수 있다.
/// 실제 트리거 동작은 M4에서 구현하고, 지금은 설정 값만 저장한다.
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

enum SettingsKey {
    static let hotkeyEnabled = "trigger.hotkey.enabled"
    static let hotkeyDisplay = "trigger.hotkey.display"
    static let hotCornerEnabled = "trigger.hotCorner.enabled"
    static let hotCorner = "trigger.hotCorner.corner"
    static let gestureEnabled = "trigger.gesture.enabled"
    static let hoverDelayMs = "overlay.hoverDelayMs"
}
