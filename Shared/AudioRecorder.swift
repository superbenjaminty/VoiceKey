import Foundation
import AVFoundation
import Combine

/// 录音落到 App Group 容器的临时文件里，不在内存里攒 PCM。
/// 键盘扩展的内存上限只有几十 MB，这一点是必须的。
final class AudioRecorder: ObservableObject {

    @Published var isRecording = false
    @Published var level: Float = 0

    var onLevel: ((Float) -> Void)?

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?

    private var tempDirectory: URL {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            return container.appendingPathComponent("VoiceKeyTmp", isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    private func newFileURL() -> URL {
        let dir = tempDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        return dir.appendingPathComponent("rec-\(UUID().uuidString).wav")
    }

    /// 只用 AVAudioSession 的老接口，保证 iOS 16 与旧 SDK 都能编过。
    static func micPermissionGranted() -> Bool {
        AVAudioSession.sharedInstance().recordPermission == .granted
    }

    static func permissionText() -> String {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return "已允许"
        case .denied: return "已拒绝"
        case .undetermined: return "还没问过"
        @unknown default: return "未知"
        }
    }

    static func requestMicPermission(_ completion: ((Bool) -> Void)? = nil) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async { completion?(granted) }
        }
    }

    /// 录音。
    /// 关键取舍：setCategory / setActive 失败不再直接抛错——在键盘扩展里这两个调用
    /// 经常因为宿主 App 正占着音频会话而返回 -50 或 561017449，但只要权限在，
    /// AVAudioRecorder 自己仍能开录音。所以这里把错误记进日志，继续往下走。
    func start() throws {
        let session = AVAudioSession.sharedInstance()
        Log.add("START \(Cfg.versionText) perm=\(Self.permissionText()) cat=\(session.category.rawValue)")

        // 先用 .record；不行再退到 .playAndRecord（扩展里后者往往更容易拿到麦克风）
        let candidates: [(AVAudioSession.Category, AVAudioSession.CategoryOptions)] = [
            (.record, [.allowBluetooth]),
            (.playAndRecord, [.mixWithOthers, .allowBluetooth, .defaultToSpeaker])
        ]
        for (cat, opts) in candidates {
            do {
                try session.setCategory(cat, mode: .default, options: opts)
                Log.add("setCategory \(cat.rawValue) ok")
                break
            } catch {
                let e = error as NSError
                Log.add("setCategory \(cat.rawValue) FAIL \(e.domain)#\(e.code)")
            }
        }

        do {
            try session.setActive(true, options: [])
            Log.add("setActive ok")
        } catch {
            let e = error as NSError
            Log.add("setActive FAIL \(e.domain)#\(e.code)")
        }

        let url = newFileURL()
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        let r: AVAudioRecorder
        do {
            r = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            let e = error as NSError
            let msg = "E2 建录音器失败 \(e.domain)#\(e.code)（详见 App 诊断日志）"
            Cfg.save(msg, for: Cfg.kLastError)
            Log.add("recorder init FAIL \(e.domain)#\(e.code)")
            throw SpeechError(message: msg)
        }

        r.isMeteringEnabled = true
        r.prepareToRecord()
        guard r.record() else {
            let msg = "E3 录音器拒绝启动（详见 App 诊断日志）"
            Cfg.save(msg, for: Cfg.kLastError)
            Log.add("record() returned false; prepared=\(r.isRecording)")
            throw SpeechError(message: msg)
        }

        Cfg.save("ok", for: Cfg.kLastError)
        Log.add("RECORDING")
        recorder = r
        isRecording = true
        startMetering()
    }

    @discardableResult
    func stop() -> URL? {
        meterTimer?.invalidate()
        meterTimer = nil
        level = 0
        onLevel?(0)

        guard let r = recorder else {
            isRecording = false
            return nil
        }
        let url = r.url
        r.stop()
        recorder = nil
        isRecording = false
        deactivateSession()
        return url
    }

    func cancel() {
        let url = stop()
        if let url = url { try? FileManager.default.removeItem(at: url) }
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startMetering() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self = self, let r = self.recorder, r.isRecording else { return }
            r.updateMeters()
            let power = r.averagePower(forChannel: 0)
            let normalized = max(0, min(1, (power + 50) / 50))
            self.level = normalized
            self.onLevel?(normalized)
        }
    }

    /// 清掉超过 1 天的录音残片。
    static func cleanOldFiles() {
        let dir: URL
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            dir = container.appendingPathComponent("VoiceKeyTmp", isDirectory: true)
        } else {
            dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-86400)
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if date < cutoff { try? FileManager.default.removeItem(at: item) }
        }
    }
}
