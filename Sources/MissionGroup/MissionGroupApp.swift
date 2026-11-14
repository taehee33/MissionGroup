import SwiftUI
import ServiceManagement

@main
struct MissionGroupApp: App {
    @StateObject private var dock = DockGrouping()

    var body: some Scene {
        MenuBarExtra("MissionGroup", systemImage: "rectangle.3.group") {
            MenuContent(dock: dock)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(dock: dock)
        }
    }
}

struct MenuContent: View {
    @ObservedObject var dock: DockGrouping

    var body: some View {
        Toggle("응용 프로그램별로 윈도우 그룹 생성", isOn: Binding(
            get: { dock.isEnabled },
            set: { dock.set($0) }
        ))
        .keyboardShortcut("g")

        if let err = dock.lastError {
            Text(err)
        }

        Divider()

        SettingsLink { Text("설정…") }
            .keyboardShortcut(",")
            .simultaneousGesture(TapGesture().onEnded {
                NSApp.activate(ignoringOtherApps: true)
            })

        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @ObservedObject var dock: DockGrouping

    @AppStorage(SettingsKey.hotkeyEnabled) private var hotkeyEnabled = true
    @AppStorage(SettingsKey.hotkeyDisplay) private var hotkeyDisplay = "⌃⌥↑"
    @AppStorage(SettingsKey.hotCornerEnabled) private var hotCornerEnabled = false
    @AppStorage(SettingsKey.hotCorner) private var hotCorner = HotCorner.topLeft.rawValue
    @AppStorage(SettingsKey.gestureEnabled) private var gestureEnabled = false
    @AppStorage(SettingsKey.hoverDelayMs) private var hoverDelayMs = 120.0

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Mission Control (시스템)") {
                Toggle("응용 프로그램별로 윈도우 그룹 생성", isOn: Binding(
                    get: { dock.isEnabled },
                    set: { dock.set($0) }
                ))
                Text("변경 시 Dock이 잠깐 재시작됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("오버레이 실행 방법 (M4에서 동작 예정)") {
                Toggle("단축키", isOn: $hotkeyEnabled)
                if hotkeyEnabled {
                    LabeledContent("키 조합", value: hotkeyDisplay)
                }
                Toggle("핫코너", isOn: $hotCornerEnabled)
                if hotCornerEnabled {
                    Picker("모서리", selection: $hotCorner) {
                        ForEach(HotCorner.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }
                Toggle("세 손가락 쓸어올리기 대체", isOn: $gestureEnabled)
                if gestureEnabled {
                    Text("시스템 제스처(트랙패드 > 추가 제스처 > Mission Control)를 꺼야 충돌하지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("그룹 펼치기") {
                LabeledContent("호버 지연: \(Int(hoverDelayMs))ms") {
                    Slider(value: $hoverDelayMs, in: 0...400, step: 10)
                }
            }

            Section("일반") {
                Toggle("로그인 시 실행", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear { dock.refresh() }
    }
}
