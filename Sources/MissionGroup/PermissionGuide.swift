import SwiftUI
import Combine

/// 권한이 빠져 있으면 실행 시 자동으로 뜨는 안내 창.
/// 1초마다 상태를 다시 확인해서, 허용하면 바로 체크 표시로 바뀐다.
@MainActor
final class PermissionGuide {
    static let shared = PermissionGuide()
    private var window: NSWindow?
    /// 이번 실행에서 한 번이라도 보여 줬는지
    private var shownThisRun = false

    static var allGranted: Bool { WindowCatalog.hasScreenCapturePermission && WindowActivator.isTrusted }

    /// 창을 고를 때처럼 하던 일 도중에 띄우는 안내. 매번 뜨면 고른 창을 가리므로 앱 실행당 한 번만.
    func showOnce() {
        if !shownThisRun { show() }
    }

    func show() {
        shownThisRun = true
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "MissionGroup 권한 설정"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: PermissionGuideView { [weak self] in self?.close() })
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    /// 화면 기록 권한은 앱을 다시 켜야 적용되는 경우가 있어 재시작 제공
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? p.run()
        AppDelegate.skipQuitConfirm = true
        NSApp.terminate(nil)
    }
}

struct PermissionGuideView: View {
    let onDone: () -> Void

    @State private var screen = WindowCatalog.hasScreenCapturePermission
    @State private var ax = WindowActivator.isTrusted
    @State private var screenWasMissing = !WindowCatalog.hasScreenCapturePermission
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("권한 두 개만 켜 주세요").font(.title2.bold())
                Text("각 항목의 버튼을 누르면 시스템 설정이 열립니다.\n목록에서 **MissionGroup** 스위치를 켜면 여기 체크 표시가 생깁니다.")
                    .foregroundStyle(.secondary)
            }

            StepRow(number: 1, title: "화면 및 시스템 오디오 녹음",
                    detail: "창 썸네일을 보여주는 데 필요합니다.",
                    granted: screen) {
                WindowCatalog.requestScreenCapturePermission()
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }

            StepRow(number: 2, title: "손쉬운 사용",
                    detail: "클릭한 창을 정확히 앞으로 가져오는 데 필요합니다.",
                    granted: ax) {
                WindowActivator.requestTrust()
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }

            Spacer(minLength: 0)

            HStack {
                if screen && ax && screenWasMissing {
                    Text("권한 적용을 위해 앱을 다시 시작해 주세요.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if screen && ax {
                    if screenWasMissing {
                        Button("다시 시작") { PermissionGuide.relaunch() }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("완료", action: onDone).keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button("나중에", action: onDone)
                }
            }
        }
        .padding(28)
        .frame(width: 460, height: 400)
        .onReceive(timer) { _ in
            screen = WindowCatalog.hasScreenCapturePermission
            ax = WindowActivator.isTrusted
        }
    }

    private func open(_ url: String) { SystemSettingsOpener.open(url) }
}

private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(granted ? Color.green : Color.accentColor).frame(width: 30, height: 30)
                if granted {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("허용됨").foregroundStyle(.green).font(.callout.weight(.semibold))
            } else {
                Button("설정 열기", action: action).controlSize(.large)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.5)))
    }
}
