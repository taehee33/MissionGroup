import AppKit
import SwiftUI

/// "최근" 표시의 색. 기본 색은 이름("orange")으로, 직접 고른 색은 "#RRGGBB"로 저장한다.
/// 창 보기와 Dock 미리보기가 따로 저장한다.
enum RecentColor {
    static let defaultValue = "orange"

    /// 파란색은 가리킨 창의 강조색 테두리와 헷갈려서 넣지 않았다 (팔레트에서는 고를 수 있다).
    static let presets: [(id: String, name: String, color: NSColor)] = [
        ("orange", "주황", .systemOrange), ("yellow", "노랑", .systemYellow), ("green", "초록", .systemGreen),
        ("mint", "민트", .systemMint), ("red", "빨강", .systemRed), ("purple", "보라", .systemPurple),
    ]

    static func isPreset(_ value: String) -> Bool { presets.contains { $0.id == value } }

    /// 알 수 없는 값이면 기본 색
    static func color(_ value: String) -> NSColor {
        presets.first { $0.id == value }?.color ?? parse(value) ?? presets[0].color
    }

    static func hex(_ color: NSColor) -> String? {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        let v = [c.redComponent, c.greenComponent, c.blueComponent].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", v[0], v[1], v[2])
    }

    private static func parse(_ s: String) -> NSColor? {
        guard s.count == 7, s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// 이 색 위에 쓸 글자색: 검정과 흰색 중 더 잘 읽히는 쪽 (WCAG 상대 휘도)
    static func textColor(on color: NSColor) -> Color {
        guard let c = color.usingColorSpace(.sRGB) else { return .black }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        return l > 0.179 ? .black : .white
    }
}

/// 설정의 "표시 색" 줄: 기본 색들 + 팔레트에서 직접 고르기
struct RecentColorRow: View {
    @AppStorage private var value: String

    /// key: 색을 저장할 설정 키 (창 보기용 또는 Dock 미리보기용)
    init(key: String) { _value = AppStorage(wrappedValue: RecentColor.defaultValue, key) }

    private var custom: Binding<Color> {
        Binding(
            get: { Color(nsColor: RecentColor.color(value)) },
            set: { if let hex = RecentColor.hex(NSColor($0)) { value = hex } })
    }

    var body: some View {
        LabeledContent("표시 색") {
            HStack(spacing: 8) {
                ForEach(RecentColor.presets, id: \.id) { p in
                    Button { value = p.id } label: { swatch(p.color, selected: value == p.id) }
                        .buttonStyle(.plain)
                        .help(p.name)
                        .accessibilityLabel(p.name)
                        .accessibilityAddTraits(value == p.id ? .isSelected : [])
                }
                Divider().frame(height: 18)
                if !RecentColor.isPreset(value) {
                    swatch(RecentColor.color(value), selected: true)
                        .help("직접 고른 색")
                        .accessibilityLabel("직접 고른 색")
                        .accessibilityAddTraits(.isSelected)
                }
                ColorPicker("직접 고르기", selection: custom, supportsOpacity: false)
                    .labelsHidden()
                    .help("팔레트에서 원하는 색을 고릅니다")
            }
        }
        .help("테두리와 '최근' 글자표의 색입니다. 창 보기와 Dock 미리보기의 색을 따로 정할 수 있습니다.")
    }

    private func swatch(_ color: NSColor, selected: Bool) -> some View {
        Circle().fill(Color(nsColor: color))
            .overlay(Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 1))
            .frame(width: 18, height: 18)
            .padding(3)
            .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0.8 : 0), lineWidth: 2))
            .contentShape(Circle())
    }
}
