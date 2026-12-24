import AppKit

/// 창 보기에 들어오는 조작. 여는 중에는 온 순서대로 쌓아 두었다가 도착한 뒤 처리한다.
enum OverlayInput {
    case query(String)
    case move(OverlayNavigation.Direction)
    case step(Int)
    case activate
    case toggleGroup
    case escape
    case tap(CGPoint, CGDirectDisplayID)
    case desktop(Desktop, CGDirectDisplayID)
    case addDesktop(CGDirectDisplayID)
    case removeDesktop(Desktop, CGDirectDisplayID)
}

/// 키보드 입력을 받는 보이지 않는 글 상자.
/// 키의 글자를 직접 모으면 한글 조합이 깨지므로, 진짜 글 상자에 치게 하고 (조합 중인 글자를 포함한) 내용만 읽는다.
/// 화살표·return 등은 입력기가 쓰고 남긴 것만 doCommand로 온다.
final class OverlayKeyInput: NSTextView {
    var onInput: (OverlayInput) -> Void = { _ in }
    /// false면 (닫는 중) 키를 모두 버린다
    var accepting = false
    private var sent = ""

    static func make() -> OverlayKeyInput {
        let v = OverlayKeyInput(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        v.isRichText = false
        v.allowsUndo = false
        v.drawsBackground = false
        v.textColor = .clear
        v.insertionPointColor = .clear
        v.alphaValue = 0   // isHidden이면 키 입력을 받지 못한다
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isAutomaticTextCompletionEnabled = false
        v.inlinePredictionType = .no
        v.isContinuousSpellCheckingEnabled = false
        v.unregisterDraggedTypes()
        return v
    }

    /// 조합 중이던 글자까지 비운다 (검색어가 바뀌었다고 알리지 않음)
    func reset() {
        let was = accepting
        accepting = false
        defer { accepting = was }
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        string = ""
        sent = ""
    }

    // 마우스는 뒤의 타일이 받는다
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {}
    override func resetCursorRects() {}

    override func keyDown(with event: NSEvent) {
        guard accepting else { return }
        // 검색어가 비었을 때의 스페이스는 글자가 아니라 그룹 펼치기/접기
        if event.keyCode == 49, string.isEmpty,
           event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            if !event.isARepeat { onInput(.toggleGroup) }
            return
        }
        super.keyDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        report()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        report()
    }

    private func report() {
        guard accepting, string != sent else { return }
        sent = string
        onInput(.query(string))
    }

    override func doCommand(by selector: Selector) {
        guard accepting else { return }
        switch selector {
        case #selector(moveUp(_:)): onInput(.move(.up))
        case #selector(moveDown(_:)): onInput(.move(.down))
        case #selector(moveLeft(_:)): onInput(.move(.left))
        case #selector(moveRight(_:)): onInput(.move(.right))
        case #selector(insertTab(_:)): onInput(.step(1))
        case #selector(insertBacktab(_:)): onInput(.step(-1))
        case #selector(insertNewline(_:)): onInput(.activate)
        case #selector(cancelOperation(_:)): cancelOperation(nil)
        default:
            // 지우기만 글 상자에 맡긴다. 커서 이동 등은 보이지 않으므로 무시.
            if NSStringFromSelector(selector).hasPrefix("delete") { super.doCommand(by: selector) }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard accepting else { return }
        if string.isEmpty {
            onInput(.escape)
        } else {
            reset()
            onInput(.query(""))
        }
    }

    /// 붙여 넣은 글의 줄바꿈은 검색에 쓸모없으므로 빈칸으로
    override func paste(_ sender: Any?) {
        guard accepting, let s = NSPasteboard.general.string(forType: .string) else { return }
        insertText(s.split(whereSeparator: \.isNewline).joined(separator: " "), replacementRange: selectedRange())
    }
}
