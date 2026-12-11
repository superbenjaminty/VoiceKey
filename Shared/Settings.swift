import Foundation

/// 编译期内置配置。
/// 如果不想依赖 App Group、也不想在设置里填，直接改这里的值，重新编译即可。
enum BuildConfig {
    static let baseURL = ""      // 例如 "http://192.168.1.253:8080"
    static let token = ""        // 没开鉴权留空
    static let language = "zh"    // 中文用 zh，自动识别留空
}

enum Cfg {
    static let appGroupID = "group.com.voicekey.app"

    static let kBaseURL = "baseURL"
    static let kToken = "token"
    static let kLanguage = "language"
    static let kHoldToTalk = "holdToTalk"
    static let kClipboardOnly = "clipboardOnly"
    static let kLastError = "lastError"

    private static var group: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// 同时写共享容器和自己的默认域，保证签名没给 App Group 时也不会丢配置。
    static func save(_ value: Any, for key: String) {
        group?.set(value, forKey: key)
        UserDefaults.standard.set(value, forKey: key)
    }

    static func string(_ key: String, fallback: String = "") -> String {
        if let g = group, let v = g.string(forKey: key), !v.isEmpty { return v }
        if let v = UserDefaults.standard.string(forKey: key), !v.isEmpty { return v }
        return fallback
    }

    static func bool(_ key: String, fallback: Bool) -> Bool {
        if let g = group, g.object(forKey: key) != nil { return g.bool(forKey: key) }
        if UserDefaults.standard.object(forKey: key) != nil { return UserDefaults.standard.bool(forKey: key) }
        return fallback
    }

    static var baseURL: String { string(kBaseURL, fallback: BuildConfig.baseURL) }
    static var token: String { string(kToken, fallback: BuildConfig.token) }
    static var language: String { string(kLanguage, fallback: BuildConfig.language) }
    static var holdToTalk: Bool { bool(kHoldToTalk, fallback: false) }
    static var clipboardOnly: Bool { bool(kClipboardOnly, fallback: false) }
    static var isConfigured: Bool { !baseURL.isEmpty }
    static var lastError: String { string(kLastError) }

    /// 版本号，用来确认手机上跑的到底是哪一版（巨魔覆盖安装后键盘进程可能还是旧的）
    static var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let ext = Bundle.main.bundlePath.hasSuffix(".appex") ? "扩展" : "App"
        return "\(ext) v\(v)(\(b))"
    }
}

/// 极简日志：写进 App Group 的 log.txt，容器 App 里直接看。
/// 键盘扩展里失败时，系统日志很难捞，这个文件是唯一可靠的取证手段。
enum Log {
    private static var fileURL: URL? {
        let dir: URL?
        if let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            dir = c
        } else {
            dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }
        guard let d = dir else { return nil }
        return d.appendingPathComponent("log.txt")
    }

    static func add(_ message: String) {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        let line = "\(df.string(from: Date())) \(message)"
        NSLog("[VoiceKey] %@", message)
        guard let url = fileURL else { return }
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        text += line + "\n"
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 300 {
            text = lines.suffix(300).joined(separator: "\n")
            if !text.hasSuffix("\n") { text += "\n" }
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func read() -> String {
        guard let url = fileURL, let t = try? String(contentsOf: url, encoding: .utf8), !t.isEmpty else {
            return "（暂无日志：键盘还没被点过，或 App Group 没生效）"
        }
        return t
    }

    static func clear() {
        if let url = fileURL { try? "".write(to: url, atomically: true, encoding: .utf8) }
    }
}
