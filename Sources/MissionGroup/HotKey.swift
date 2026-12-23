import Carbon
import AppKit

/// 단축키 등록 결과. 실패하면 설정 화면의 키 조합 아래에 알려 준다.
@MainActor
final class HotKeyStatus: ObservableObject {
    static let shared = HotKeyStatus()
    @Published private(set) var failed = false

    /// 설정이 바뀔 때마다 불리므로 값이 달라졌을 때만 알린다
    func update(failed: Bool) {
        if self.failed != failed { self.failed = failed }
    }
}

/// Carbon RegisterEventHotKey 기반 전역 단축키. 별도 권한이 필요 없다.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    /// keyCode: kVK_* 값, modifiers: controlKey | optionKey 등 Carbon 수식키
    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hk.action() }
            return noErr
        }, 1, &spec, selfPtr, &handlerRef)
        guard status == noErr else { return nil }

        let id = EventHotKeyID(signature: OSType(0x4D47_5250), id: 1) // 'MGRP'
        let reg = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        // 실패해도 deinit이 불려 핸들러를 정리한다 (여기서 또 지우면 두 번 지우게 됨)
        guard reg == noErr else { return nil }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
