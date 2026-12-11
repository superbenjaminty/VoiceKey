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

    static func requestMicPermission(_ completion: ((Bool) -> Void)? = nil) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async { completion?(granted) }
        }
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [.allowBluetooth])
        try session.setActive(true, options: [])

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

        let r = try AVAudioRecorder(url: url, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else {
            throw SpeechError(message: "录音启动失败")
        }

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
