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

    /// 계속 켜 두는 앱이라 시작할 때 한 번으로는 부족하다 → 한 시간마다, 그리고 잠자기에서 깨어날 때
    /// "하루가 지났는지"를 본다 (실제 요청은 하루 한 번, 실패하면 다음 차례에 다시).
    /// 메뉴 막대 앱의 Timer는 App Nap으로 한없이 밀릴 수 있어 시스템이 깨워 주는 스케줄러를 쓴다.
    static func startAutoCheck() {
        guard scheduler == nil else { return }
        checkInBackgroundIfDue()
        let s = NSBackgroundActivityScheduler(identifier: "io.github.taehee33.MissionGroup.updateCheck")
        s.repeats = true
        s.interval = 3600
        s.tolerance = 900
        s.qualityOfService = .utility
        s.schedule { done in
            DispatchQueue.main.async { MainActor.assumeIsolated { checkInBackgroundIfDue() } }
            done(.finished)
        }
        scheduler = s
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            // 깨어난 직후엔 네트워크가 아직 안 붙어 있을 수 있어 조금 기다린다
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { checkInBackgroundIfDue() } }
        }
    }
    private static var scheduler: NSBackgroundActivityScheduler?

    /// 자동 확인이 켜져 있고 마지막 확인 후 하루가 지났으면 조용히 확인 (새 버전일 때만 알림)
    static func checkInBackgroundIfDue() {
        let d = UserDefaults.standard
        guard d.bool(forKey: SettingsKey.autoCheckUpdates) else { return }
        if let last = d.object(forKey: SettingsKey.lastUpdateCheck) as? Date, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await check(userInitiated: false) }
    }

    /// 메뉴의 "업데이트 확인…": 결과를 항상 알려 준다
    static func checkNow() { Task { await check(userInitiated: true) } }

    /// 확인 중이거나 결과 알림이 떠 있는 동안 true → 주기·잠자기 해제·메뉴 확인이 겹쳐도 알림은 하나만
    private static var checking = false
    /// 자동 확인 도중 사용자가 메뉴로도 확인을 누름 → 진행 중인 확인의 결과를 항상 알려 준다
    private static var userWaiting = false

    private static func check(userInitiated: Bool) async {
        if userInitiated { userWaiting = true }
        guard !checking else { return }
        checking = true
        defer { checking = false; userWaiting = false }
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
                if userWaiting {
                    alert("최신 버전입니다", "MissionGroup \(currentVersion)이 가장 최신 버전입니다.")
                }
                return
            }
            // 창 보기나 다른 알림이 떠 있을 때 모달을 띄우면 서로 가리거나 멈추므로 끝날 때까지 기다린다
            while OverlayController.shared.isOnScreen || NSApp.modalWindow != nil {
                try await Task.sleep(for: .milliseconds(500))
            }
            if !userWaiting, UserDefaults.standard.string(forKey: SettingsKey.skippedVersion) == latest { return }
            showUpdate(latest: latest, page: URL(string: r.html_url) ?? releasesURL, notes: r.body)
            // 알림을 오래 띄워 뒀다 닫아도 곧바로 다시 뜨지 않게, 닫은 때부터 하루를 센다
            UserDefaults.standard.set(Date(), forKey: SettingsKey.lastUpdateCheck)
        } catch {
            if userWaiting {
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
        a.icon = AppIcon.image
        a.messageText = "새 버전 MissionGroup \(latest)이 나왔습니다"
        a.informativeText = "지금 쓰는 버전은 \(currentVersion)입니다."
        if let notes, let view = releaseNotesView(notes) { a.accessoryView = view }
        a.addButton(withTitle: "다운로드 페이지 열기")
        a.addButton(withTitle: "나중에")
        a.addButton(withTitle: "이 버전 건너뛰기")
        // 자리를 비운 사이 뜬 알림이 시스템 종료·재시동을 막지 않게
        a.window.preventsApplicationTerminationWhenModal = false
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(page)
        case .alertThirdButtonReturn: UserDefaults.standard.set(latest, forKey: SettingsKey.skippedVersion)
        default: break
        }
    }

    /// 릴리스 노트 마크다운에서 "새로운 점" 부분만 골라 서식 있는 글로 보여 주는 스크롤 영역
    private static func releaseNotesView(_ markdown: String) -> NSView? {
        let text = formattedNotes(markdown)
        guard text.length > 0 else { return nil }
        let width: CGFloat = 360
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.textContainer?.widthTracksTextView = true
        tv.textStorage?.setAttributedString(text)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let used = tv.layoutManager?.usedRect(for: tv.textContainer!).height ?? 100
        let height = min(used + 16, 240)
        tv.frame.size.height = max(used + 16, height)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = used + 16 > height
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = tv
        let box = NSBox(frame: scroll.frame)
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 0
        box.fillColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.15)
        box.contentViewMargins = .zero
        box.contentView = scroll
        return box
    }

    private static func formattedNotes(_ markdown: String) -> NSAttributedString {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // 첫 "## " 섹션(새로운 점)만. 섹션 제목이 없으면 전체에서 설치·해시·서명 줄만 뺀다.
        var picked: [String] = []
        if let start = lines.firstIndex(where: { $0.hasPrefix("## ") }) {
            for line in lines[(start + 1)...] {
                if line.hasPrefix("## ") { break }
                picked.append(line)
            }
        } else {
            picked = lines.filter { !$0.hasPrefix("SHA-256") && !$0.contains("Generated with") }
        }

        let body = NSFont.systemFont(ofSize: 12)
        let bold = NSFont.boldSystemFont(ofSize: 12)
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let out = NSMutableAttributedString()
        for raw in picked {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ")
            if isBullet { line.removeFirst(2) }
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = 6
            para.lineSpacing = 2
            para.lineBreakStrategy = [.standard, .hangulWordPriority]   // 한글을 단어 중간에서 자르지 않는다
            if isBullet {
                para.headIndent = 14
                para.firstLineHeadIndent = 0
                para.tabStops = [NSTextTab(textAlignment: .left, location: 14)]
            }
            let piece = NSMutableAttributedString(string: isBullet ? "•\t" : "",
                                                  attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor])
            piece.append(inlineMarkdown(line, body: body, bold: bold, mono: mono))
            piece.append(NSAttributedString(string: "\n"))
            piece.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: piece.length))
            out.append(piece)
        }
        if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    /// **굵게**와 `코드`만 처리. 표준 마크다운 파서는 `**확인…**으로`처럼 닫는 ** 뒤에 한글이 붙으면
    /// 굵게로 보지 않아서 직접 짝을 맞춘다.
    private static func inlineMarkdown(_ s: String, body: NSFont, bold: NSFont, mono: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
        var rest = Substring(s)
        while !rest.isEmpty {
            if rest.hasPrefix("`"), let end = rest.dropFirst().firstIndex(of: "`") {
                var attrs = base
                attrs[.font] = mono
                attrs[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.18)
                out.append(NSAttributedString(string: "\u{2009}" + rest[rest.index(after: rest.startIndex)..<end] + "\u{2009}", attributes: attrs))
                rest = rest[rest.index(after: end)...]
            } else if rest.hasPrefix("**"), let end = rest.dropFirst(2).range(of: "**") {
                out.append(inlineMarkdown(String(rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound]), body: bold, bold: bold, mono: mono))
                rest = rest[end.upperBound...]
            } else {
                let next = rest.dropFirst().firstIndex(where: { $0 == "`" || $0 == "*" }) ?? rest.endIndex
                out.append(NSAttributedString(string: String(rest[..<next]), attributes: base))
                rest = rest[next...]
            }
        }
        return out
    }

    private static func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = AppIcon.image
        a.messageText = title
        a.informativeText = text
        a.window.preventsApplicationTerminationWhenModal = false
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
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationIcon: AppIcon.image])
    }
}
