import Cocoa
import Carbon.HIToolbox
import os.log

/// 左右⌘の「Modifier Tap」を検出する CGEventTap ベースの検出器。
///
/// Karabiner / ⌘英かな と同じセマンティクス:
/// - ⌘ 単独押下 → 押下時刻と「pollute」フラグ false を記録
/// - ⌘ 押下中に他のキー(修飾含む)が押されたら pollute = true
/// - ⌘ を離した瞬間、pollute = false かつ 押下→離鍵が threshold 秒以内なら **発火**
/// - ⌘ 自体のイベントは常に素通し(他アプリの ⌘ 検出を壊さない)
///
/// スレッドモデル: `start()` をメインスレッドから呼ぶ前提。
/// CGEventTap のコールバックは `start()` を呼んだスレッドのランループから
/// 同期的に発火するので、内部状態の排他は不要。
final class ModifierTapDetector {
    typealias Handler = () -> Void

    var onLeftCommandTap: Handler?
    var onRightCommandTap: Handler?
    /// 押下→離鍵が threshold 秒を超えたら発火しない。
    var tapThresholdSeconds: TimeInterval = 0.5

    private let log = Logger(subsystem: "com.appleple.myactionhub", category: "ModifierTapDetector")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private struct ModState {
        var pressedAt: CFAbsoluteTime?
        var polluted: Bool = false
    }

    private var leftCmd  = ModState()
    private var rightCmd = ModState()

    // ⌘以外で現在押されている修飾キー keyCode セット
    // (⌘押下中に別の修飾が押されたら pollute するため)
    private var otherModifierKeyCodes: Set<Int> = []

    // MARK: - Lifecycle

    func start() {
        guard eventTap == nil else { return }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: userInfo
        ) else {
            log.error("CGEvent.tapCreate に失敗(アクセシビリティ/入力監視 権限未付与の可能性)")
            return
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log.info("ModifierTapDetector 開始")
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        eventTap = nil
        runLoopSource = nil
        leftCmd = ModState()
        rightCmd = ModState()
        otherModifierKeyCodes.removeAll()
        log.info("ModifierTapDetector 停止")
    }

    // MARK: - Event handling

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .keyDown:
            // 自アプリが送出した「かな」キーで、次の ⌘ タップを無効化しない
            guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            handleKeyDown()
        case .flagsChanged:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            handleFlagsChanged(keyCode: keyCode, flags: event.flags)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // システムがタップを一時的に無効化することがある(高負荷時 / 長時間アイドル後など)。
            // ハンドラを軽量化してもゼロにはならないため、再有効化のみ静かに行う。
            // 無効化中のイベントは届かないので、判定途中の ⌘ タップは破棄する。
            leftCmd = ModState()
            rightCmd = ModState()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                log.debug("Tap re-enabled")
            }
        default:
            break
        }
    }

    private func handleKeyDown() {
        // ⌘押下中に通常キーが押されたら、両⌘の「単独タップ候補」は無効化
        leftCmd.polluted = true
        rightCmd.polluted = true
    }

    private func handleFlagsChanged(keyCode: Int, flags: CGEventFlags) {
        let now = CFAbsoluteTimeGetCurrent()

        switch keyCode {
        case kVK_Command:
            updateCommandState(now: now, isLeft: true, isDown: Self.isCommandDown(flags, isLeft: true))
        case kVK_RightCommand:
            updateCommandState(now: now, isLeft: false, isDown: Self.isCommandDown(flags, isLeft: false))
        case kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_Function, kVK_CapsLock:
            if otherModifierKeyCodes.contains(keyCode) {
                otherModifierKeyCodes.remove(keyCode)
            } else {
                otherModifierKeyCodes.insert(keyCode)
                if leftCmd.pressedAt  != nil { leftCmd.polluted  = true }
                if rightCmd.pressedAt != nil { rightCmd.polluted = true }
            }
        default:
            break
        }
    }

    /// flagsChanged イベントのフラグから、左/右 ⌘ が押されているかを返す。
    ///
    /// 押下/離鍵を前回状態の反転で推測すると、イベントを1つ取りこぼしただけで
    /// 以降の判定が逆転し、2回押さないと発火しなくなる。
    private static func isCommandDown(_ flags: CGEventFlags, isLeft: Bool) -> Bool {
        guard flags.contains(.maskCommand) else { return false }
        // IOLLEvent.h の NX_DEVICELCMDKEYMASK / NX_DEVICERCMDKEYMASK
        let leftMask: UInt64 = 0x08
        let rightMask: UInt64 = 0x10
        // 左右の情報を持たない合成イベントは、⌘ フラグだけで判断する
        guard flags.rawValue & (leftMask | rightMask) != 0 else { return true }
        return flags.rawValue & (isLeft ? leftMask : rightMask) != 0
    }

    private func updateCommandState(now: CFAbsoluteTime, isLeft: Bool, isDown: Bool) {
        if isLeft {
            updateOne(state: &leftCmd, isDown: isDown, now: now, fire: onLeftCommandTap, other: &rightCmd)
        } else {
            updateOne(state: &rightCmd, isDown: isDown, now: now, fire: onRightCommandTap, other: &leftCmd)
        }
    }

    private func updateOne(
        state: inout ModState,
        isDown: Bool,
        now: CFAbsoluteTime,
        fire: Handler?,
        other: inout ModState
    ) {
        if isDown {
            // 押下(前回の離鍵を取りこぼしていても、ここから数え直す)
            state.pressedAt = now
            state.polluted = false
            if other.pressedAt != nil {
                other.polluted = true
            }
        } else if let pressedAt = state.pressedAt {
            // 離鍵 → 単独タップ判定
            let elapsed = now - pressedAt
            state.pressedAt = nil
            if !state.polluted && elapsed <= tapThresholdSeconds {
                fire?()
            }
            state.polluted = false
        }
    }
}

// MARK: - C callback bridge

private let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let detector = Unmanaged<ModifierTapDetector>.fromOpaque(userInfo).takeUnretainedValue()
    detector.handle(type: type, event: event)
    return Unmanaged.passUnretained(event)
}
