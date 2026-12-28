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
        // 로그아웃·재시동·시스템 종료 중에 확인 창을 띄우면 종료 전체가 막히므로 바로 끝낸다
        if Self.skipQuitConfirm || Self.isSystemQuit(NSAppleEventManager.shared().currentAppleEvent) { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.icon = AppIcon.image
        alert.messageText = "MissionGroup을 종료할까요?"
        alert.informativeText = "종료하면 단축키, 핫코너, 트랙패드 제스처로 창 보기를 열 수 없습니다."
        alert.addButton(withTitle: "종료")
        alert.addButton(withTitle: "취소")
        // 확인 창을 띄워 둔 채 시스템을 종료해도 막지 않게 (기본값은 모달 창이 떠 있으면 종료 거부)
        alert.window.preventsApplicationTerminationWhenModal = false
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// 시스템이 보낸 종료 요청인지. 로그아웃·재시동·종료 때의 quit 이벤트에는 이유(kAEQuitReason)가 붙는다.
    /// 메뉴·⌘Q는 이벤트가 없고, Dock의 "종료"는 이유가 없다.
    static func isSystemQuit(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
                ?? event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) else { return false }
        let system = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown]
        return system.contains { OSType($0) == reason.typeCodeValue || OSType($0) == reason.enumCodeValue }
    }

    func applicationWillTerminate(_ notification: Notification) { DockAutoHideHold.end() }

    /// 이미 실행 중일 때 Finder/Spotlight/Launchpad에서 앱을 다시 열면 설정 창 표시
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.shared.show()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsKey.registerDefaults()
        DockAutoHideHold.prepare()
        // 특수키는 표시 문자열을 현재 규칙으로 다시 계산 (예전 버전의 "?"·"Page Up" 표시 정리)
        let d = UserDefaults.standard
        // 예전 버전에서 저장된 ⇧ 단독 조합(⇧+A 등)은 모든 앱에서 그 글자 입력을 가로채므로 기본값으로 되돌린다
        if !KeyFormatter.isValidHotkey(keyCode: d.integer(forKey: SettingsKey.hotkeyKeyCode),
                                       carbonModifiers: d.integer(forKey: SettingsKey.hotkeyModifiers)) {
            d.removeObject(forKey: SettingsKey.hotkeyKeyCode)
            d.removeObject(forKey: SettingsKey.hotkeyModifiers)
            d.removeObject(forKey: SettingsKey.hotkeyDisplay)
        }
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
        applyDockIcon()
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
        Updater.startAutoCheck()
        // SwiftUI가 시작 시 메뉴를 설치하므로 한 박자 뒤에 교체
        DispatchQueue.main.async { MainMenu.install() }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.syncTriggers(); self?.applyDockIcon() } }
    }

    /// 설정에 맞춰 Dock 아이콘을 보이거나 숨긴다 (Info.plist의 LSUIElement로 기본은 숨김).
    private func applyDockIcon() {
        let policy: NSApplication.ActivationPolicy =
            UserDefaults.standard.bool(forKey: SettingsKey.showDockIcon) ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        // Dock 아이콘을 숨기면 시스템이 잠시 뒤 앱을 비활성으로 바꿔 열려 있던 설정 창이 다른 앱 뒤로 밀린다.
        // 뒤로 갔다가 다시 올라오면 깜빡이므로, 전환하는 1초 동안 창을 다른 앱 창보다 위(floating)에 고정해
        // 아예 뒤로 가지 않게 하고, 비활성으로 바뀌면 조용히 다시 활성화한다.
        let front = NSApp.windows.filter { $0.isVisible && $0.canBecomeKey && $0.level == .normal }
        guard policy == .accessory, !front.isEmpty else {
            NSApp.setActivationPolicy(policy)
            return
        }
        front.forEach { $0.level = .floating }
        NSApp.setActivationPolicy(policy)

        let reactivate = {
            NSApp.activate(ignoringOtherApps: true)
            front.forEach { $0.makeKeyAndOrderFront(nil) }
        }
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { reactivate() } } }
        // 비활성 알림이 오지 않는 경우 대비
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { reactivate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                NotificationCenter.default.removeObserver(observer)
                front.forEach { $0.level = .normal }
            }
        }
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
        HotKeyStatus.shared.update(failed: d.bool(forKey: SettingsKey.hotkeyEnabled) && hotKey == nil)

        // 핫코너
        if d.bool(forKey: SettingsKey.hotCornerEnabled) {
            hotCorner.start(corner: HotCorner(rawValue: d.string(forKey: SettingsKey.hotCorner) ?? "") ?? .topLeft)
        } else {
            hotCorner.stop()
        }

        // Dock 미리보기
        DockPreviewController.shared.setEnabled(d.bool(forKey: SettingsKey.dockPreviewEnabled))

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

/// 알림창·정보 창에 쓸 앱 아이콘.
/// 메뉴바 전용 앱은 `NSApp.applicationIconImage`가 빈 기본 아이콘으로 잡히는 경우가 있어
/// Finder와 같은 방식(번들 경로)으로 읽은 아이콘을 직접 넣는다.
@MainActor
enum AppIcon {
    static let image: NSImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
}

/// 메뉴바 전용 앱에서는 SwiftUI Settings 창이 안 뜨거나 뒤에 숨는 경우가 있어 직접 띄운다.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            // macOS 기본 앱 설정창처럼 창 상단 툴바에 아이콘 탭을 둔다
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            // 탭 이름(없으면 "Untitled") 대신 고정 제목을 쓴다
            tabs.canPropagateSelectedChildViewControllerTitle = false
            tabs.addTabViewItem(Self.tab("일반", icon: "gearshape", GeneralSettingsTab()))
            tabs.addTabViewItem(Self.tab("창 보기", icon: "rectangle.3.group", OverlaySettingsTab()))
            tabs.addTabViewItem(Self.tab("Dock 미리보기", icon: "dock.rectangle", DockPreviewSettingsTab()))
            tabs.addTabViewItem(Self.tab("권한·시스템", icon: "lock.shield",
                                         SystemSettingsTab(mc: MissionControlSettings.shared)))
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.toolbarStyle = .preference
            w.title = "MissionGroup 설정"
            w.isReleasedWhenClosed = false
            w.setContentSize(Self.size)
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private static let size = NSSize(width: 500, height: 600)

    private static func tab(_ label: String, icon: String, _ view: some View) -> NSTabViewItem {
        let host = NSHostingController(rootView: view.frame(minWidth: 460, minHeight: 420))
        // 탭을 바꿀 때 창 크기가 내용 따라 출렁이지 않도록 모든 탭을 같은 크기로
        host.sizingOptions = []
        host.preferredContentSize = size
        let item = NSTabViewItem(viewController: host)
        item.label = label
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        return item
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

/// 설정 아래 회색 안내 문구
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

// MARK: - 일반

private struct GeneralSettingsTab: View {
    @AppStorage(SettingsKey.hotkeyEnabled) private var hotkeyEnabled = true
    @AppStorage(SettingsKey.hotCornerEnabled) private var hotCornerEnabled = false
    @AppStorage(SettingsKey.hotCorner) private var hotCorner = HotCorner.topLeft.rawValue
    @AppStorage(SettingsKey.gestureEnabled) private var gestureEnabled = false
    @AppStorage(SettingsKey.gestureFingers) private var gestureFingers = 4
    @AppStorage(SettingsKey.autoCheckUpdates) private var autoCheckUpdates = true
    @AppStorage(SettingsKey.showDockIcon) private var showDockIcon = false
    @AppStorage(SettingsKey.fixedOrder) private var fixedOrder = true
    @ObservedObject private var hotKeyStatus = HotKeyStatus.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// 켜 둔 쓸기와 겹치는 시스템 제스처 이름
    @State private var swipeConflicts: [String] = []

    private func refreshConflicts() { swipeConflicts = SystemSwipeConflict.names(fingers: gestureFingers == 3 ? 3 : 4) }

    var body: some View {
        Form {
            Section("여는 방법") {
                Toggle("단축키", isOn: $hotkeyEnabled)
                if hotkeyEnabled {
                    LabeledContent("키 조합") { HotkeyRecorder() }
                        .help("버튼을 클릭한 뒤 원하는 키를 누르세요. 예: ⌘+⇧+Space, ⌃+⌥+M, F5\nF키가 아니면 ⌘, ⌃, ⌥ 중 하나가 필요합니다.")
                    if hotKeyStatus.failed {
                        Label("이 키 조합을 등록하지 못해 단축키가 동작하지 않습니다. 다른 앱이 쓰고 있을 수 있으니 다른 조합으로 바꿔 보세요.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }

                Toggle("핫코너", isOn: $hotCornerEnabled)
                if hotCornerEnabled {
                    Picker("모서리", selection: $hotCorner) {
                        ForEach(HotCorner.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    ConflictNote("시스템 핫 코너에 같은 모서리가 지정돼 있으면 둘 다 실행됩니다.",
                                 button: "핫 코너 설정",
                                 url: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
                }

                Toggle("트랙패드 위로 쓸기 (아래로 쓸면 닫기)", isOn: $gestureEnabled)
                if gestureEnabled {
                    Picker("손가락 수", selection: $gestureFingers) {
                        Text("세 손가락").tag(3)
                        Text("네 손가락").tag(4)
                    }
                    .pickerStyle(.segmented)
                    if !swipeConflicts.isEmpty {
                        ConflictNote("시스템 제스처와 겹쳐 함께 실행됩니다: \(swipeConflicts.joined(separator: ", ")). 시스템 쪽을 끄거나 손가락 수를 바꿔 주세요.",
                                     button: "트랙패드 설정",
                                     url: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")
                    }
                }
            }

            Section("앱 안의 창 순서") {
                Picker("순서", selection: $fixedOrder) {
                    Text("고정").tag(true)
                    Text("최근에 쓴 순").tag(false)
                }
                .pickerStyle(.segmented)
                if fixedOrder {
                    HStack(alignment: .firstTextBaseline) {
                        Note("펼친 그룹과 Dock 미리보기에서 창을 끌어 자리를 바꿀 수 있습니다. 처음에는 만든 순서이고, 창을 닫거나 앱을 다시 켜면 그 창의 자리는 잊습니다.")
                        Spacer()
                        Button("순서 초기화") { UserDefaults.standard.removeObject(forKey: SettingsKey.savedOrder) }
                            .controlSize(.small)
                    }
                }
            }

            Section("앱") {
                Toggle("로그인 시 실행", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Dock에 아이콘 보이기", isOn: $showDockIcon)
                    .help("끄면 메뉴 막대에만 나타납니다")
                Toggle("자동으로 업데이트 확인", isOn: $autoCheckUpdates)
                    .help("하루 한 번 새 버전이 있는지 확인합니다")
                LabeledContent("버전 \(Updater.currentVersion) (\(Updater.buildNumber))") {
                    HStack {
                        Link("GitHub", destination: Updater.repoURL)
                        Button("업데이트 확인") { Updater.checkNow() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshConflicts)
        .onChange(of: gestureFingers) { refreshConflicts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshConflicts() }
    }
}

/// 시스템 기능과 겹칠 때의 한 줄 경고 + 해당 시스템 설정 열기
private struct ConflictNote: View {
    let text: String
    let button: String
    let url: String
    init(_ text: String, button: String, url: String) {
        self.text = text; self.button = button; self.url = url
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Note(text)
            Spacer()
            Button(button) { SystemSettingsOpener.open(url) }
                .controlSize(.small)
        }
    }
}

// MARK: - 창 보기

/// 창 뒤 배경. 저장은 기존 두 키(showWallpaper, blurBackground)를 그대로 쓴다.
private enum OverlayBackground: String, CaseIterable, Identifiable {
    case wallpaper, blur, dim
    var id: String { rawValue }
    var label: String {
        switch self {
        case .wallpaper: "바탕화면"
        case .blur: "흐리게"
        case .dim: "어둡게"
        }
    }
}

private struct OverlaySettingsTab: View {
    @AppStorage(SettingsKey.showWallpaper) private var showWallpaper = true
    @AppStorage(SettingsKey.blurBackground) private var blurBackground = true
    @AppStorage(SettingsKey.blurAmount) private var blurAmount = SettingsKey.defaultBlurAmount
    @AppStorage(SettingsKey.showDesktops) private var showDesktops = false
    @AppStorage(SettingsKey.markRecent) private var markRecent = true
    @AppStorage(SettingsKey.recentColor) private var recentColor = RecentColor.defaultValue
    @AppStorage(SettingsKey.hoverDelayMs) private var hoverDelayMs = SettingsKey.defaultHoverDelayMs
    @AppStorage(SettingsKey.expandedSize) private var expandedSize = SettingsKey.defaultExpandedSize
    @AppStorage(SettingsKey.windowMotion) private var windowMotion = true
    @AppStorage(SettingsKey.fadeMs) private var fadeMs = SettingsKey.defaultFadeMs
    @AppStorage(SettingsKey.thumbnailQuality) private var thumbnailQuality = ThumbnailQuality.high.rawValue
    @AppStorage(SettingsKey.thumbnailCache) private var thumbnailCache = true

    /// 이 탭이 바꾸는 키. "기본값으로 되돌리기"가 지운다 (registerDefaults 값으로 돌아감).
    private static let keys = [
        SettingsKey.showWallpaper, SettingsKey.blurBackground, SettingsKey.blurAmount, SettingsKey.showDesktops, SettingsKey.markRecent,
        SettingsKey.recentColor,
        SettingsKey.hoverDelayMs, SettingsKey.expandedSize, SettingsKey.windowMotion,
        SettingsKey.fadeMs, SettingsKey.thumbnailQuality, SettingsKey.thumbnailCache,
    ]

    private var background: Binding<OverlayBackground> {
        Binding(
            get: { showWallpaper ? .wallpaper : (blurBackground ? .blur : .dim) },
            set: { b in
                showWallpaper = b == .wallpaper
                if b != .wallpaper { blurBackground = b == .blur }
                if b == .wallpaper { Wallpaper.refresh() }
            })
    }

    private var isDefault: Bool {
        showWallpaper && blurBackground && !showDesktops && markRecent && recentColor == RecentColor.defaultValue
            && blurAmount == SettingsKey.defaultBlurAmount
            && hoverDelayMs == SettingsKey.defaultHoverDelayMs
            && expandedSize == SettingsKey.defaultExpandedSize
            && windowMotion
            && fadeMs == SettingsKey.defaultFadeMs
            && thumbnailQuality == ThumbnailQuality.high.rawValue
            && thumbnailCache
    }

    var body: some View {
        Form {
            Section("배경") {
                Picker("창 뒤 배경", selection: background) {
                    ForEach(OverlayBackground.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("바탕화면: 미션 컨트롤처럼 바탕화면을 보여 줍니다. 흐리게·어둡게: 지금 화면을 깔아 둡니다.")
                if background.wrappedValue == .blur {
                    SliderRow("흐림 정도", value: $blurAmount, in: 0.1...1, step: 0.05, scale: 100, unit: "%")
                }
            }

            Section("데스크탑") {
                Toggle("위쪽에 데스크탑 보기", isOn: $showDesktops)
                    .onChange(of: showDesktops) { _, on in if on { Wallpaper.refresh() } }
                    .help("미션 컨트롤처럼 화면 위쪽에 데스크탑을 보여 줍니다. 클릭하면 그 데스크탑으로 이동합니다.")
            }

            Section("표시") {
                Toggle("최근에 쓴 창 표시", isOn: $markRecent)
                    .help("그룹을 펼치면 그 앱에서 가장 최근에 쓴 창에 색 테두리와 '최근' 표시를 붙입니다. 검색 중에는 앱마다 하나씩 붙습니다. 창이 2개 이상인 앱에만 나옵니다.")
                if markRecent { RecentColorRow(key: SettingsKey.recentColor) }
            }

            Section("그룹") {
                SliderRow("펼침 대기 시간", value: $hoverDelayMs, in: 0...400, step: 10, unit: "ms")
                    .help("그룹 위에 마우스를 이만큼 올려 두면 펼쳐집니다. 0이면 즉시, 늘리면 지나가기만 할 때 실수로 펼쳐지지 않습니다.")
                SliderRow("펼친 그룹 크기 (화면 대비)", value: $expandedSize, in: 0.3...0.9, step: 0.05, scale: 100, unit: "%")
                    .help("그룹을 펼쳤을 때 창들이 차지하는 최대 영역입니다. 창이 실제 크기보다 커지지는 않습니다.")
            }

            Section("키보드") {
                Note("화살표·tab으로 고르고 return으로 전환합니다. 스페이스는 그룹 펼치기·접기입니다.\n글자를 치면 앱 이름과 창 제목으로 찾습니다. esc는 검색어 지우기, 그룹 접기, 닫기 순입니다.")
            }

            Section("애니메이션") {
                Toggle("창이 제자리에서 모이고 돌아가기", isOn: $windowMotion)
                    .help("열 때 창이 실제 위치에서 격자 자리로 이동하고, 닫을 때 원래 자리로 돌아갑니다.")
                if !windowMotion {
                    SliderRow("페이드 시간", value: $fadeMs, in: 0...300, step: 10, unit: "ms")
                        .help("0이면 페이드 없이 바로 나타나고 사라집니다.")
                }
            }

            Section("성능") {
                Picker("썸네일 화질", selection: $thumbnailQuality) {
                    ForEach(ThumbnailQuality.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .help("낮출수록 썸네일이 빨리 채워지는 대신 흐려집니다. 창이 많을 때 효과가 큽니다.")
                Toggle("이전 썸네일 먼저 보여주기", isOn: $thumbnailCache)
                    .help("새 캡처가 끝날 때까지 지난번 썸네일을 먼저 보여 줍니다. 그사이 창 내용이 바뀌었으면 잠깐 이전 화면이 보일 수 있습니다.")
            }

            Section {
                HStack {
                    Spacer()
                    Button("기본값으로 되돌리기") {
                        Self.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
                        Wallpaper.refresh()
                    }
                    .disabled(isDefault)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Dock 미리보기

private struct DockPreviewSettingsTab: View {
    @AppStorage(SettingsKey.dockPreviewEnabled) private var enabled = false
    @AppStorage(SettingsKey.dockPreviewKeepDock) private var keepDock = true
    @AppStorage(SettingsKey.dockPreviewMarkRecent) private var markRecent = true
    @AppStorage(SettingsKey.dockPreviewRecentColor) private var recentColor = RecentColor.defaultValue
    @AppStorage(SettingsKey.dockPreviewDelayMs) private var delayMs = SettingsKey.defaultDockPreviewDelayMs
    @AppStorage(SettingsKey.dockPreviewSize) private var size = SettingsKey.defaultDockPreviewSize

    @AppStorage(SettingsKey.dockPreviewWidth) private var width = SettingsKey.defaultDockPreviewWidth
    @AppStorage(SettingsKey.dockPreviewPanelWidth) private var panelWidth = SettingsKey.defaultDockPreviewPanelWidth
    @AppStorage(SettingsKey.dockPreviewPanelHeight) private var panelHeight = SettingsKey.defaultDockPreviewPanelHeight

    private var isDefault: Bool {
        keepDock && markRecent && recentColor == RecentColor.defaultValue && delayMs == SettingsKey.defaultDockPreviewDelayMs
            && size == SettingsKey.defaultDockPreviewSize && width == SettingsKey.defaultDockPreviewWidth
            && panelWidth == SettingsKey.defaultDockPreviewPanelWidth && panelHeight == SettingsKey.defaultDockPreviewPanelHeight
    }

    var body: some View {
        Form {
            Section {
                Toggle("Dock 아이콘에 마우스를 올리면 창 미리보기", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        if on, !PermissionGuide.allGranted { PermissionGuide.shared.show() }
                    }
                Note("지금 데스크탑의 창과 최소화된 창이 나옵니다. DockDoor 같은 앱을 함께 쓰면 미리보기가 둘 다 뜰 수 있습니다.")
            }
            if enabled {
                Section("표시") {
                    Toggle("최근에 쓴 창 표시", isOn: $markRecent)
                        .help("그 앱에서 가장 최근에 쓴 창에 색 테두리와 '최근' 표시를 붙입니다. 창이 2개 이상일 때만 나옵니다.")
                    if markRecent { RecentColorRow(key: SettingsKey.dockPreviewRecentColor) }
                    Toggle("미리보기에 마우스가 있는 동안 Dock 유지", isOn: $keepDock)
                        .help("Dock 자동 숨김을 쓸 때만 해당합니다. 그동안 시스템의 자동 숨김을 잠시 끄고, 마우스가 미리보기를 벗어나면 되돌립니다.")
                }
                Section("나타나는 속도") {
                    Picker("속도", selection: $delayMs) {
                        ForEach(SettingsKey.dockPreviewSpeeds, id: \.ms) { Text($0.name).tag($0.ms) }
                    }
                    .pickerStyle(.segmented)
                    SliderRow("대기 시간", value: $delayMs, in: 0...1000, step: 50, unit: "ms")
                        .help("아이콘 위에 마우스를 이만큼 올려 두면 나타납니다. 0~1000 사이의 값을 직접 입력할 수도 있습니다.")
                    Note("즉시는 기다리지 않고 바로 띄웁니다. 아이콘을 지나가기만 해도 뜨는 것이 거슬리면 늦춰 주세요.")
                }
                Section("크기") {
                    SliderRow("썸네일 높이", value: $size, in: 80...400, step: 10, unit: "pt")
                        .help("창 하나의 썸네일 높이입니다. 창이 많아 패널 최대 크기를 넘으면 자동으로 줄어듭니다.")
                    SliderRow("썸네일 최대 너비", value: $width, in: 100...600, step: 10, unit: "pt")
                        .help("가로로 긴 창이 이보다 넓어지지 않게 합니다. 창의 가로세로 비율은 유지됩니다.")
                    SliderRow("패널 최대 너비 (화면 대비)", value: $panelWidth, in: 0.3...0.95, step: 0.05, scale: 100, unit: "%")
                        .help("창이 많아 이 너비를 넘으면 다음 줄로 내려갑니다.")
                    SliderRow("패널 최대 높이 (화면 대비)", value: $panelHeight, in: 0.2...0.75, step: 0.05, scale: 100, unit: "%")
                        .help("이 높이를 넘으면 썸네일을 줄입니다.")
                }
                Section {
                    HStack {
                        Spacer()
                        Button("기본값으로 되돌리기") {
                            delayMs = SettingsKey.defaultDockPreviewDelayMs
                            size = SettingsKey.defaultDockPreviewSize
                            width = SettingsKey.defaultDockPreviewWidth
                            panelWidth = SettingsKey.defaultDockPreviewPanelWidth
                            panelHeight = SettingsKey.defaultDockPreviewPanelHeight
                            keepDock = true
                            markRecent = true
                            recentColor = RecentColor.defaultValue
                        }
                        .disabled(isDefault)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// 라벨 + 슬라이더 + 직접 입력 칸.
/// 저장 값에 `scale`을 곱해 보여 준다 (예: 0.55 → 55%). 입력한 값은 범위 안으로 맞춘다.
private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let scale: Double
    let unit: String

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
         scale: Double = 1, unit: String) {
        self.title = title; _value = value; self.range = range; self.step = step
        self.scale = scale; self.unit = unit
    }

    /// 입력 칸에 보이는 값 (정수)
    private var shown: Binding<Int> {
        Binding(
            get: { Int((value * scale).rounded()) },
            set: { value = min(max(Double($0) / scale, range.lowerBound), range.upperBound) })
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Slider(value: $value, in: range, step: step)
                // 그룹형 폼은 입력 칸 테두리를 지워 그냥 글자처럼 보이므로 상자를 직접 그린다
                TextField(title, value: shown, format: .number)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(width: 56)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
                    .help("\(Int((range.lowerBound * scale).rounded()))~\(Int((range.upperBound * scale).rounded()))\(unit) 사이로 입력하고 return을 누르세요")
                Text(unit)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .leading)
            }
        }
    }
}

// MARK: - 권한·시스템

private struct SystemSettingsTab: View {
    @ObservedObject var mc: MissionControlSettings
    @State private var screenPermission = WindowCatalog.hasScreenCapturePermission
    @State private var axPermission = WindowActivator.isTrusted

    var body: some View {
        Form {
            Section {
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
            } header: {
                HStack {
                    Text("권한")
                    Spacer()
                    Button("권한 설정 안내…") { PermissionGuide.shared.show() }
                        .controlSize(.small)
                }
            }

            Section {
                ForEach(MissionControlOption.allCases) { o in
                    LabeledContent {
                        Text(mc.isOn(o) ? "켬" : "끔")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(mc.isOn(o) ? Color.accentColor : .secondary)
                    } label: {
                        Text(o.title)
                        if let note = o.note { Text(note) }
                    }
                }
            } header: {
                HStack {
                    Text("Mission Control (시스템 설정, 읽기 전용)")
                    Spacer()
                    Button("시스템 설정에서 변경…") { SystemSettingsOpener.open(MissionControlSettings.settingsURL) }
                        .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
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
