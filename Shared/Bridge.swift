import Foundation
import CoreFoundation

/// 键盘扩展 <-> 容器 App 的进程间通道。
///
/// 为什么需要它：iOS 不给键盘扩展麦克风权限（Apple QA1872），扩展里录音必然失败。
/// 借 WKWebView 的 getUserMedia 能录，但 WebKit 走的是 Voice Processing I/O，
/// 音频会话会被隐式置成 playAndRecord + voiceChat —— 和一次 VoIP 通话特征完全一致，
/// 巨魔录音机会把它当成"QQ/微信正在通话"而自动开录。
///
/// 所以改成：录音回到容器 App 进程，用纯 .record + .measurement（录音笔语义），
/// 键盘只负责发指令、收文字、上屏。依然不跳转。
///
/// 通道用两层：
///   1) App Group 的 UserDefaults 传数据（命令、状态、识别结果）
///   2) Darwin notify center 传"有变化了"的信号（跨进程、无需唤醒能力）
enum Bridge {

    static let cmdNotification = "com.voicekey.cmd"      // 扩展 -> App
    static let stateNotification = "com.voicekey.state"  // App -> 扩展

    private static let kCmdSeq = "vk.cmd.seq"
    private static let kCmdAction = "vk.cmd.action"
    private static let kCmdTs = "vk.cmd.ts"
    private static let kState = "vk.state"
    private static let kStateText = "vk.state.text"
    private static let kStateError = "vk.state.error"
    private static let kStateTs = "vk.state.ts"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: Cfg.appGroupID)
    }

    // MARK: - 扩展 -> App

    /// 指令值：arm / start / stop / cancel / disarm / ping
    static func sendCommand(_ action: String) {
        guard let d = defaults else {
            Log.add("bridge: 拿不到 App Group，通道不可用")
            return
        }
        let seq = d.integer(forKey: kCmdSeq) + 1
        d.set(seq, forKey: kCmdSeq)
        d.set(action, forKey: kCmdAction)
        d.set(Date().timeIntervalSince1970, forKey: kCmdTs)
        d.synchronize()
        post(cmdNotification)
        Log.add("cmd -> \(action) #\(seq)")
    }

    static func lastCommand() -> (action: String, seq: Int, ts: Double) {
        guard let d = defaults else { return ("", 0, 0) }
        return (d.string(forKey: kCmdAction) ?? "",
                d.integer(forKey: kCmdSeq),
                d.double(forKey: kCmdTs))
    }

    // MARK: - App -> 扩展

    /// 状态值：idle / standby / recording / uploading / done / error
    static func publish(state: String, text: String = "", error: String = "") {
        guard let d = defaults else { return }
        d.set(state, forKey: kState)
        d.set(text, forKey: kStateText)
        d.set(error, forKey: kStateError)
        d.set(Date().timeIntervalSince1970, forKey: kStateTs)
        d.synchronize()
        post(stateNotification)
        Log.add("state <- \(state) \(text.prefix(20)) \(error.prefix(30))")
    }

    static func readState() -> (state: String, text: String, error: String, ts: Double, ok: Bool) {
        guard let d = defaults else { return ("", "", "", 0, false) }
        return (d.string(forKey: kState) ?? "idle",
                d.string(forKey: kStateText) ?? "",
                d.string(forKey: kStateError) ?? "",
                d.double(forKey: kStateTs),
                true)
    }

    // MARK: - Darwin 通知

    private final class Token {
        let block: () -> Void
        init(_ block: @escaping () -> Void) { self.block = block }
    }

    /// 必须强引用住，否则 CFNotificationCenter 里的裸指针会悬空。
    private static var tokens: [String: [Token]] = [:]

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString),
                                             nil, nil, true)
    }

    static func observe(_ name: String, _ block: @escaping () -> Void) {
        let token = Token(block)
        tokens[name, default: []].append(token)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        Unmanaged.passUnretained(token).toOpaque(),
                                        { _, observer, _, _, _ in
                                            guard let observer = observer else { return }
                                            Unmanaged<Token>.fromOpaque(observer)
                                                .takeUnretainedValue()
                                                .block()
                                        },
                                        name as CFString,
                                        nil,
                                        .deliverImmediately)
    }
}