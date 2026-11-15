import Foundation

/// macOS 시스템 설정 > 데스크탑 및 Dock > Mission Control 섹션의 옵션들.
/// 각 옵션은 `defaults` 키 하나에 대응하며 (읽기만 함), `inverted`면 키 값과 화면 표시가 반대다.
enum MissionControlOption: String, CaseIterable, Identifiable {
    case autoRearrangeSpaces
    case switchToSpaceOnActivate
    case groupWindowsByApp
    case separateSpacesPerDisplay
    case dragWindowToTopOpensMC

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoRearrangeSpaces: "Spaces를 최근 사용 내역에 따라 자동으로 재정렬"
        case .switchToSpaceOnActivate: "응용 프로그램으로 전환할 때, 윈도우가 열려 있는 Space로 전환"
        case .groupWindowsByApp: "응용 프로그램별로 윈도우 그룹 생성"
        case .separateSpacesPerDisplay: "각각의 Spaces가 있는 디스플레이"
        case .dragWindowToTopOpensMC: "화면 상단으로 윈도우를 드래그하여 Mission Control 실행"
        }
    }

    /// 이 앱과 관련해 알아두면 좋은 점
    var note: String? {
        switch self {
        case .autoRearrangeSpaces:
            "끄면 Space 순서가 고정됩니다. 켜두면 최근에 쓴 Space가 앞으로 옮겨집니다."
        case .switchToSpaceOnActivate:
            "켜두면 창을 고를 때 그 앱의 다른 창이 있는 Space로 화면이 넘어갈 수 있습니다."
        case .groupWindowsByApp:
            "기본 Mission Control 화면에만 적용됩니다. 이 앱의 창 보기 화면은 항상 앱별로 묶습니다."
        case .separateSpacesPerDisplay:
            "끄면 모든 디스플레이가 하나의 Space를 함께 씁니다. 바꾸면 로그아웃 후 적용됩니다."
        case .dragWindowToTopOpensMC:
            "켜두면 창을 화면 위로 끌었을 때 이 앱 대신 기본 Mission Control이 열립니다."
        }
    }

    /// nil이면 NSGlobalDomain (`defaults -g`)
    fileprivate var domain: String? {
        switch self {
        case .switchToSpaceOnActivate: nil
        case .separateSpacesPerDisplay: "com.apple.spaces"
        default: "com.apple.dock"
        }
    }

    fileprivate var key: String {
        switch self {
        case .autoRearrangeSpaces: "mru-spaces"
        case .switchToSpaceOnActivate: "AppleSpacesSwitchOnActivate"
        case .groupWindowsByApp: "expose-group-apps"
        case .separateSpacesPerDisplay: "spans-displays"
        case .dragWindowToTopOpensMC: "enterMissionControlByTopWindowDrag"
        }
    }

    /// 화면상 "켬"이 키 값 false에 해당하는지
    fileprivate var inverted: Bool { self == .separateSpacesPerDisplay }

    /// 키가 없을 때 macOS 기본 키 값
    fileprivate var defaultKeyValue: Bool {
        switch self {
        case .autoRearrangeSpaces, .switchToSpaceOnActivate, .dragWindowToTopOpensMC: true
        case .groupWindowsByApp, .separateSpacesPerDisplay: false
        }
    }
}

/// Mission Control 시스템 옵션 읽기 전용. 변경은 시스템 설정에서 하도록 안내만 한다
/// (앱에서 쓰면 열려 있는 시스템 설정 화면과 어긋날 수 있어서).
@MainActor
final class MissionControlSettings: ObservableObject {
    static let shared = MissionControlSettings()

    @Published private(set) var values: [MissionControlOption: Bool] = [:]

    static let settingsURL = "x-apple.systempreferences:com.apple.Desktop-Settings.extension"

    init() { refresh() }

    func isOn(_ option: MissionControlOption) -> Bool { values[option] ?? false }

    func refresh() {
        var v: [MissionControlOption: Bool] = [:]
        for o in MissionControlOption.allCases {
            let out = Self.run("/usr/bin/defaults", ["read"] + Self.domainArgs(o) + [o.key])
            let raw = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let keyValue = out.status == 0 ? (raw == "1" || raw == "true" || raw == "yes") : o.defaultKeyValue
            v[o] = o.inverted ? !keyValue : keyValue
        }
        values = v
    }

    private static func domainArgs(_ o: MissionControlOption) -> [String] {
        if let d = o.domain { [d] } else { ["-g"] }
    }

    private static func run(_ path: String, _ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        p.waitUntilExit()
        let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (p.terminationStatus, o, e)
    }
}
