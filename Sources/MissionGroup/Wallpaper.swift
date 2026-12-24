import AppKit
import ScreenCaptureKit

/// 미션 컨트롤처럼 창 뒤에 보여줄 바탕화면 그림. 화면마다 한 장씩 미리 찍어 둔다.
/// (다이내믹·에어리얼 배경화면도 지금 보이는 모습 그대로 나오도록 파일이 아니라 배경화면 창을 캡처)
@MainActor
enum Wallpaper {
    private(set) static var images: [CGDirectDisplayID: CGImage] = [:]
    private static var refreshing = false
    private static var screenObserver: NSObjectProtocol?

    /// 창 뒤 배경이나 데스크탑 줄에 쓸 때
    static var enabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.showWallpaper) || DesktopStripModel.enabled }

    /// 시작 시 한 번. 이후 모니터 구성이 바뀌면 다시 찍는다.
    static func start() {
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { refresh() } }
        }
        refresh()
    }

    /// 창 보기가 닫혀 있을 때 백그라운드에서 다시 찍는다 (열 때는 애니메이션을 방해하지 않도록 찍지 않음)
    static func refresh() {
        guard enabled, !refreshing else { return }
        refreshing = true
        // 전체 화면 앱의 데스크탑은 바탕화면이 검게 찍힌다 → 전에 찍은 것을 계속 쓴다
        let fullScreen = Set(Desktops.current().filter { $0.value.contains { $0.isCurrent && $0.isFullScreen } }.keys)
        let kept = images.filter { fullScreen.contains($0.key) }
        let canCapture = WindowCatalog.hasScreenCapturePermission
        // 캡처가 안 될 때(권한 없음·실패) 쓸 바탕화면 파일
        let files = NSScreen.screens.compactMap { s in
            NSWorkspace.shared.desktopImageURL(for: s).map { (s.displayID, $0, max(s.frame.width, s.frame.height) * s.backingScaleFactor) }
        }
        Task.detached(priority: .utility) {
            var shots = (canCapture ? await capture() : [:]).filter { !fullScreen.contains($0.key) }
            shots.merge(kept) { _, old in old }
            for (id, url, side) in files where shots[id] == nil {
                if let img = loadFile(url, maxSide: side) { shots[id] = img }
            }
            let done = shots
            await MainActor.run {
                // 분리된 모니터는 빼고 새로 찍은 것으로 교체
                images = done
                refreshing = false
            }
        }
    }

    nonisolated private static func loadFile(_ url: URL, maxSide: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
        ] as CFDictionary)
    }

    nonisolated private static func capture() async -> [CGDirectDisplayID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return [:] }
        // 바탕화면 그림 창은 바탕화면 아이콘보다 아래 층에 있다 (아이콘은 빼고 그림만)
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        var out: [CGDirectDisplayID: CGImage] = [:]
        for d in content.displays {
            let wins = content.windows.filter { $0.windowLayer < iconLevel && $0.frame.intersects(d.frame) }
            guard !wins.isEmpty else { continue }
            let config = SCStreamConfiguration()
            // 포인트 해상도로 (메모리 절약. 어둡게 깔리는 배경이라 충분)
            config.width = d.width
            config.height = d.height
            config.showsCursor = false
            if let img = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: d, including: wins), configuration: config) {
                out[d.displayID] = img
            }
        }
        return out
    }
}
