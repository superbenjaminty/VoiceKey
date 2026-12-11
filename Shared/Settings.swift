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
}
