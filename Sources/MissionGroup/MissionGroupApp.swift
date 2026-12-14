import ScreenCaptureKit
import SwiftUI
import ServiceManagement
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: HotKey?
    private var hotKeySpec: (code: Int, mods: Int)?
    private lazy var hotCorner = HotCornerMonitor { OverlayController.shared.toggle() }
    private lazy var swipe = ThreeFingerSwipeMonitor(
        onUp: { MainActor.assumeIsolated { OverlayController.shared.show() } },
        onDown: { MainActor.assumeIsolated { OverlayController.shared.close() } }
    )
    private var defaultsObserver: NSObjectProtocol?

    /// true면 확인 없이 종료 (재시작 등)
    static var skipQuitConfirm = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.skipQuitConfirm { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "MissionGroup을 종료할까요?"
        alert.informativeText = "종료하면 단축키, 핫코너, 트랙패드 제스처로 창 보기를 열 수 없습니다."
        alert.addButton(withTitle: "종료")
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// 이미 실행 중일 때 Finder/Spotlight/Launchpad에서 앱을 다시 열면 설정 창 표시
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.shared.show()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsKey.registerDefaults()
        // 특수키는 표시 문자열을 현재 규칙으로 다시 계산 (예전 버전의 "?"·"Page Up" 표시 정리)
        let d = UserDefaults.standard
        let code = d.integer(forKey: SettingsKey.hotkeyKeyCode)
        if let shown = d.string(forKey: SettingsKey.hotkeyDisplay) {
            d.set(KeyFormatter.addPlus(shown), forKey: SettingsKey.hotkeyDisplay)
        }
        if KeyFormatter.fnKeys[code] != nil || KeyFormatter.special[code] != nil {
            d.set(KeyFormatter.display(keyCode: d.integer(forKey: SettingsKey.hotkeyKeyCode),
                                       carbonModifiers: d.integer(forKey: SettingsKey.hotkeyModifiers),
                                       characters: nil), forKey: SettingsKey.hotkeyDisplay)
        }
        syncTriggers()
        // 첫 창 보기가 느리지 않도록 패널과 ScreenCaptureKit 연결을 미리 준비
        DispatchQueue.main.async {
            OverlayController.shared.prepare()
            Task.detached(priority: .utility) { await WindowCatalog.warmUp() }
            Wallpaper.start()
        }
        // 화면 기록 권한이 없으면 시작하자마자 요청 → 시스템 설정 '화면 및 시스템 오디오 녹음' 목록에 앱이 올라온다
        // (CGRequest만으로는 목록에 안 생기는 경우가 있어 ScreenCaptureKit 조회도 한 번 시도)
        if !WindowCatalog.hasScreenCapturePermission {
            WindowCatalog.requestScreenCapturePermission()
            Task.detached { _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        }
        if !PermissionGuide.allGranted { PermissionGuide.shared.show() }
        if CommandLine.arguments.contains("--settings") { SettingsWindow.shared.show() }
        Updater.checkInBackgroundIfDue()
        // SwiftUI가 시작 시 메뉴를 설치하므로 한 박자 뒤에 교체
        DispatchQueue.main.async { MainMenu.install() }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.syncTriggers() } }
    }

    /// 설정 값에 맞춰 단축키 / 핫코너 / 제스처를 켜고 끈다
    private func syncTriggers() {
        let d = UserDefaults.standard

        // 단축키
        let spec = (code: d.integer(forKey: SettingsKey.hotkeyKeyCode), mods: d.integer(forKey: SettingsKey.hotkeyModifiers))
        if d.bool(forKey: SettingsKey.hotkeyEnabled) {
            if hotKey == nil || hotKeySpec?.code != spec.code || hotKeySpec?.mods != spec.mods {
                hotKey = nil
                hotKey = HotKey(keyCode: UInt32(spec.code), modifiers: UInt32(spec.mods)) {
                    MainActor.assumeIsolated { OverlayController.shared.toggle() }
                }
                hotKeySpec = spec
            }
        } else {
            hotKey = nil
            hotKeySpec = nil
        }

        // 핫코너
        if d.bool(forKey: SettingsKey.hotCornerEnabled) {
            hotCorner.start(corner: HotCorner(rawValue: d.string(forKey: SettingsKey.hotCorner) ?? "") ?? .topLeft)
        } else {
            hotCorner.stop()
        }

        // 여러 손가락 쓸기
        ThreeFingerSwipeMonitor.fingers = Int32(d.integer(forKey: SettingsKey.gestureFingers) == 3 ? 3 : 4)
        if d.bool(forKey: SettingsKey.gestureEnabled) {
            if !swipe.isRunning { swipe.start() }
        } else if swipe.isRunning {
            swipe.stop()
        }
    }
}

@main
struct MissionGroupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var mc = MissionControlSettings.shared

    var body: some Scene {
        MenuBarExtra("MissionGroup", systemImage: "rectangle.3.group") {
            MenuContent(mc: mc)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// 메뉴바 전용 앱에서는 SwiftUI Settings 창이 안 뜨거나 뒤에 숨는 경우가 있어 직접 띄운다.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false)
            w.title = "MissionGroup 설정"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(mc: MissionControlSettings.shared))
            w.setContentSize(NSSize(width: 480, height: 640))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MenuContent: View {
    @ObservedObject var mc: MissionControlSettings
    @AppStorage(SettingsKey.hotkeyDisplay) private var hotkeyDisplay = SettingsKey.defaultHotkeyDisplay

    var body: some View {
        Menu("Mission Control (시스템)") {
            ForEach(MissionControlOption.allCases) { o in
                Text("\(mc.isOn(o) ? "켬" : "끔") · \(o.title)")
            }
            Divider()
            Button("시스템 설정에서 변경…") { SystemSettingsOpener.open(MissionControlSettings.settingsURL) }
        }
        .onAppear { mc.refresh() }

        Divider()

        Button("창 보기 (\(hotkeyDisplay))") { OverlayController.shared.show() }

        Divider()

        Button("설정…") { SettingsWindow.shared.show() }

        Button("권한 설정 안내…") { PermissionGuide.shared.show() }

        Divider()

        Button("업데이트 확인…") { Updater.checkNow() }
        Button("MissionGroup 정보 (\(Updater.currentVersion))") { About.show() }

        Divider()

        Button("종료") { NSApp.terminate(nil) }
    }
}

struct SettingsView: View {
    @ObservedObject var mc: MissionControlSettings

    @AppStorage(SettingsKey.hotkeyEnabled) private var hotkeyEnabled = true
    @AppStorage(SettingsKey.hotCornerEnabled) private var hotCornerEnabled = false
    @AppStorage(SettingsKey.hotCorner) private var hotCorner = HotCorner.topLeft.rawValue
    @AppStorage(SettingsKey.gestureEnabled) private var gestureEnabled = false
    @AppStorage(SettingsKey.gestureFingers) private var gestureFingers = 4
    @AppStorage(SettingsKey.hoverDelayMs) private var hoverDelayMs = SettingsKey.defaultHoverDelayMs
    @AppStorage(SettingsKey.blurBackground) private var blurBackground = true
    @AppStorage(SettingsKey.blurAmount) private var blurAmount = SettingsKey.defaultBlurAmount
    @AppStorage(SettingsKey.expandedSize) private var expandedSize = SettingsKey.defaultExpandedSize
    @AppStorage(SettingsKey.thumbnailQuality) private var thumbnailQuality = ThumbnailQuality.high.rawValue
    @AppStorage(SettingsKey.thumbnailCache) private var thumbnailCache = true
    @AppStorage(SettingsKey.fadeMs) private var fadeMs = SettingsKey.defaultFadeMs
    @AppStorage(SettingsKey.windowMotion) private var windowMotion = true
    @AppStorage(SettingsKey.showWallpaper) private var showWallpaper = true
    @AppStorage(SettingsKey.autoCheckUpdates) private var autoCheckUpdates = true

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var screenPermission = WindowCatalog.hasScreenCapturePermission
    @State private var axPermission = WindowActivator.isTrusted

    var body: some View {
        Form {
            Section {
                ForEach(MissionControlOption.allCases) { o in
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(o.title) {
                            Text(mc.isOn(o) ? "켬" : "끔")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(mc.isOn(o) ? Color.accentColor : .secondary)
                        }
                        if let note = o.note {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("시스템 설정 > 데스크탑 및 Dock > Mission Control의 현재 값입니다. 변경은 시스템 설정에서 해 주세요. 이 창으로 돌아오면 다시 읽어옵니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("시스템 설정에서 변경…") { SystemSettingsOpener.open(MissionControlSettings.settingsURL) }
            } header: {
                Label("Mission Control (시스템)", systemImage: "rectangle.3.group")
            }

            Section {
                Toggle("단축키로 열기", isOn: $hotkeyEnabled)
                if hotkeyEnabled {
                    LabeledContent("키 조합") { HotkeyRecorder() }
                    Text("키 조합 버튼을 클릭한 뒤 원하는 키를 누르세요. 예: ⌘+⇧+Space, ⌃+⌥+M, F5")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Label("단축키", systemImage: "keyboard")
            }

            Section {
                Toggle("핫코너로 열기", isOn: $hotCornerEnabled)
                if hotCornerEnabled {
                    Picker("모서리", selection: $hotCorner) {
                        ForEach(HotCorner.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Text("시스템 설정 > 데스크탑 및 Dock > 핫 코너…에 같은 모서리가 지정돼 있으면 둘 다 실행됩니다. 그 모서리를 '-'로 바꿔 주세요.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("핫코너 설정 열기") {
                        SystemSettingsOpener.open("x-apple.systempreferences:com.apple.Desktop-Settings.extension")
                    }
                }
            } header: {
                Label("핫코너", systemImage: "rectangle.inset.topleft.filled")
            }

            Section {
                Toggle("위로 쓸어 열기 (아래로 쓸면 닫기)", isOn: $gestureEnabled)
                if gestureEnabled {
                    Picker("손가락 수", selection: $gestureFingers) {
                        Text("세 손가락").tag(3)
                        Text("네 손가락").tag(4)
                    }
                    .pickerStyle(.segmented)
                    Text("시스템 설정 > 트랙패드 > 추가 제스처 > Mission Control이 같은 손가락 수로 켜져 있으면 둘 다 실행됩니다. 끄거나 다른 손가락 수로 바꿔 주세요.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("트랙패드 설정 열기") {
                        SystemSettingsOpener.open("x-apple.systempreferences:com.apple.Trackpad-Settings.extension")
                    }
                }
            } header: {
                Label("트랙패드 제스처", systemImage: "hand.draw")
            }

            Section("창 보기 화면") {
                Toggle("창 뒤에 바탕화면 보이기", isOn: $showWallpaper)
                    .onChange(of: showWallpaper) { _, on in if on { Wallpaper.refresh() } }
                Text("미션 컨트롤처럼 창들이 모이면 뒤에 바탕화면이 보입니다. 끄면 지금 화면을 흐리게 깝니다.")
                    .font(.caption).foregroundStyle(.secondary)
                if !showWallpaper {
                    Toggle("뒷배경 블러", isOn: $blurBackground)
                }
                if !showWallpaper && blurBackground {
                    LabeledContent("블러 강도: \(Int(blurAmount * 100))%") {
                        HStack {
                            Slider(value: $blurAmount, in: 0.1...1, step: 0.05)
                            Button("기본값") { blurAmount = SettingsKey.defaultBlurAmount }
                                .disabled(blurAmount == SettingsKey.defaultBlurAmount)
                        }
                    }
                }
                LabeledContent("그룹 펼침 대기 시간: \(Int(hoverDelayMs))ms") {
                    HStack {
                        Slider(value: $hoverDelayMs, in: 0...400, step: 10)
                        Button("기본값") { hoverDelayMs = SettingsKey.defaultHoverDelayMs }
                            .disabled(hoverDelayMs == SettingsKey.defaultHoverDelayMs)
                    }
                }
                Text("묶인 그룹 위에 마우스를 이만큼 올려두면 펼쳐집니다. 0이면 즉시 펼쳐지고, 늘리면 마우스로 지나가기만 할 때 실수로 펼쳐지는 걸 막아줍니다.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("펼친 그룹 크기: 화면의 \(Int((expandedSize * 100).rounded()))%") {
                    HStack {
                        Slider(value: $expandedSize, in: 0.3...0.9, step: 0.05)
                        Button("기본값") { expandedSize = SettingsKey.defaultExpandedSize }
                            .disabled(expandedSize == SettingsKey.defaultExpandedSize)
                    }
                }
                Text("그룹을 펼쳤을 때 창들이 차지하는 최대 영역입니다. 창이 실제 크기보다 커지지는 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("썸네일 화질", selection: $thumbnailQuality) {
                    ForEach(ThumbnailQuality.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                Text("낮출수록 썸네일이 빨리 채워지는 대신 흐려집니다. 창이 많을 때 효과가 큽니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("창이 제자리에서 움직이는 애니메이션", isOn: $windowMotion)
                Text("열 때 창이 실제 위치에서 격자 자리로 스르르 이동하고, 닫을 때 원래 자리로 돌아갑니다.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("열고 닫는 페이드: \(Int(fadeMs))ms") {
                    HStack {
                        Slider(value: $fadeMs, in: 0...300, step: 10)
                        Button("기본값") { fadeMs = SettingsKey.defaultFadeMs }
                            .disabled(fadeMs == SettingsKey.defaultFadeMs)
                    }
                }
                Text("0이면 페이드 없이 바로 나타나고 사라집니다. 창 이동 애니메이션이 켜져 있으면 쓰이지 않습니다 (미션 컨트롤처럼 배경만 어두워짐).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("이전 썸네일 먼저 보여주기", isOn: $thumbnailCache)
                Text("닫을 때 썸네일을 작게 남겨 두었다가, 다음에 열 때 새 캡처가 끝날 때까지 먼저 보여줍니다. 그사이 창 내용이 바뀌었으면 잠깐 이전 화면이 보일 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Button("권한 설정 안내 열기") { PermissionGuide.shared.show() }
            }
            Section("권한") {
                PermissionRow(
                    title: "화면 기록", detail: "창 썸네일 표시에 필요",
                    granted: screenPermission,
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                ) { WindowCatalog.requestScreenCapturePermission() }
                PermissionRow(
                    title: "손쉬운 사용", detail: "클릭한 창을 정확히 앞으로 가져오는 데 필요",
                    granted: axPermission,
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                ) { WindowActivator.requestTrust() }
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
                Toggle("자동으로 업데이트 확인 (하루 한 번)", isOn: $autoCheckUpdates)
                LabeledContent("버전") {
                    HStack {
                        Text("\(Updater.currentVersion) (\(Updater.buildNumber))").foregroundStyle(.secondary)
                        Button("업데이트 확인") { Updater.checkNow() }
                    }
                }
                Link("GitHub에서 보기", destination: Updater.repoURL)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 500)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        mc.refresh()
        screenPermission = WindowCatalog.hasScreenCapturePermission
        axPermission = WindowActivator.isTrusted
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let url: String
    let request: () -> Void

    var body: some View {
        LabeledContent {
            if granted {
                Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("허용하기") {
                    request()
                    SystemSettingsOpener.open(url)
                }
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

/// 메뉴바 전용 앱이라 화면 위쪽 메뉴는 안 보이지만, 우리 창(설정/권한 안내)이 앞에 있을 때
/// ⌘, / ⌘W / ⌘Q 단축키가 동작하도록 숨은 메인 메뉴를 둔다.
@MainActor
enum MainMenu {
    private final class Actions: NSObject {
        @objc func openSettings() { MainActor.assumeIsolated { SettingsWindow.shared.show() } }
        @objc func openAbout() { MainActor.assumeIsolated { About.show() } }
    }
    private static let actions = Actions()

    static func install() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "MissionGroup")
        let about = NSMenuItem(title: "MissionGroup 정보", action: #selector(Actions.openAbout), keyEquivalent: "")
        about.target = actions
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "설정…", action: #selector(Actions.openSettings), keyEquivalent: ",")
        settings.target = actions
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "MissionGroup 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "윈도우")
        windowMenu.addItem(NSMenuItem(title: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        // 설정 창 텍스트 입력용 기본 편집 단축키
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "편집")
        editMenu.addItem(NSMenuItem(title: "실행 취소", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "잘라내기", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "붙여넣기", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)

        NSApp.mainMenu = main
    }
}
