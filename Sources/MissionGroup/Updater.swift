import AppKit

/// GitHub 릴리스로 새 버전 확인. 새 버전이 있으면 알림 창에서 릴리스 페이지(DMG 다운로드)를 연다.
@MainActor
enum Updater {
    static let repo = "taehee33/MissionGroup"
    static let releasesURL = URL(string: "https://github.com/\(repo)/releases/latest")!
    static let repoURL = URL(string: "https://github.com/\(repo)")!

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "개발 빌드"
    }
    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }

    private struct Release: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
    }

    /// 시작할 때: 자동 확인이 켜져 있고 마지막 확인 후 하루가 지났으면 조용히 확인 (새 버전일 때만 알림)
    static func checkInBackgroundIfDue() {
        let d = UserDefaults.standard
        guard d.bool(forKey: SettingsKey.autoCheckUpdates) else { return }
        if let last = d.object(forKey: SettingsKey.lastUpdateCheck) as? Date, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await check(userInitiated: false) }
    }

    /// 메뉴의 "업데이트 확인…": 결과를 항상 알려 준다
    static func checkNow() { Task { await check(userInitiated: true) } }

    private static func check(userInitiated: Bool) async {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("MissionGroup/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let r = try JSONDecoder().decode(Release.self, from: data)
            UserDefaults.standard.set(Date(), forKey: SettingsKey.lastUpdateCheck)
            let latest = r.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard !r.draft, !r.prerelease, isNewer(latest, than: currentVersion) else {
                if userInitiated {
                    alert("최신 버전입니다", "MissionGroup \(currentVersion)이 가장 최신 버전입니다.")
                }
                return
            }
            if !userInitiated, UserDefaults.standard.string(forKey: SettingsKey.skippedVersion) == latest { return }
            showUpdate(latest: latest, page: URL(string: r.html_url) ?? releasesURL, notes: r.body)
        } catch {
            if userInitiated {
                alert("업데이트를 확인하지 못했습니다", "인터넷 연결을 확인한 뒤 다시 시도해 주세요.\n(\(error.localizedDescription))")
            }
        }
    }

    /// "0.10.0" > "0.9.1" 처럼 숫자 단위로 비교
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func showUpdate(latest: String, page: URL, notes: String?) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "새 버전 MissionGroup \(latest)이 나왔습니다"
        var info = "지금 쓰는 버전은 \(currentVersion)입니다. 릴리스 페이지에서 DMG를 받아 Applications 폴더의 앱을 바꿔 주세요."
        if let notes, !notes.isEmpty {
            let short = notes.split(separator: "\n").prefix(12).joined(separator: "\n")
            info += "\n\n" + short
        }
        a.informativeText = info
        a.addButton(withTitle: "다운로드 페이지 열기")
        a.addButton(withTitle: "나중에")
        a.addButton(withTitle: "이 버전 건너뛰기")
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(page)
        case .alertThirdButtonReturn: UserDefaults.standard.set(latest, forKey: SettingsKey.skippedVersion)
        default: break
        }
    }

    private static func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

@MainActor
enum About {
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSMutableAttributedString(
            string: "앱별로 창을 묶어 보여 주는 미션 컨트롤 대체 앱\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        credits.append(NSAttributedString(
            string: "github.com/\(Updater.repo)",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .link: Updater.repoURL]))
        let style = NSMutableParagraphStyle(); style.alignment = .center
        credits.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
