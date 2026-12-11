import Foundation
import AVFoundation
import Combine

/// 录音落到 App Group 容器的临时文件里，不在内存里攒 PCM。
/// 键盘扩展的内存上限只有几十 MB，这一点是必须的。
///
/// v1.3 起改成三级降级：
///   1) AVAudioRecorder + .record
///   2) AVAudioRecorder + .playAndRecord（.mixWithOthers）
///   3) AVAudioEngine 直接抓 inputNode（前两条在扩展里都可能被拒）
/// 每一步都写日志，失败能看到卡在哪层。
final class AudioRecorder: ObservableObject {

    @Published var isRecording = false
    @Published var level: Float = 0

    var onLevel: ((Float) -> Void)?

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?

    private var engine: AVAudioEngine?
    private var engineURL: URL?

    private var tempDirectory: URL {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            return container.appendingPathComponent("VoiceKeyTmp", isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    private func newFileURL() -> URL {
        let dir = tempDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        } catch {
            Log.add("mkdir FAIL \(error.localizedDescription)")
        }
        return dir.appendingPathComponent("rec-\(UUID().uuidString).wav")
    }

    private var recorderSettings: [String: Any] {
        [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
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

    // MARK: - 启动

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        Log.add("START \(Cfg.versionText) perm=\(Self.permissionText()) cat=\(session.category.rawValue) input=\(session.isInputAvailable)")

        let candidates: [(AVAudioSession.Category, AVAudioSession.CategoryOptions)] = [
            (.record, [.allowBluetooth]),
            (.playAndRecord, [.mixWithOthers, .allowBluetooth, .defaultToSpeaker]),
            (.playAndRecord, [.mixWithOthers])
        ]

        for (cat, opts) in candidates {
            do {
                try session.setCategory(cat, mode: .default, options: opts)
            } catch {
                let e = error as NSError
                Log.add("setCategory \(cat.rawValue) FAIL \(e.domain)#\(e.code)")
                continue
            }
            do {
                try session.setActive(true, options: [])
            } catch {
                let e = error as NSError
                Log.add("setActive FAIL \(e.domain)#\(e.code)")
            }

            if let r = tryRecorder(tag: cat.rawValue) {
                recorder = r
                isRecording = true
                Cfg.save("ok", for: Cfg.kLastError)
                Log.add("RECORDING recorder cat=\(cat.rawValue)")
                startMetering()
                return
            }
        }

        // 录音器两条路都不行，换 AVAudioEngine
        if tryEngine() {
            isRecording = true
            Cfg.save("ok-engine", for: Cfg.kLastError)
            Log.add("RECORDING engine")
            return
        }

        let msg = "E3 录音启动失败：录音器与引擎都被拒（详见 App 诊断日志）"
        Cfg.save(msg, for: Cfg.kLastError)
        throw SpeechError(message: msg)
    }

    private func tryRecorder(tag: String) -> AVAudioRecorder? {
        let url = newFileURL()
        do {
            let r = try AVAudioRecorder(url: url, settings: recorderSettings)
            r.isMeteringEnabled = true
            let prepared = r.prepareToRecord()
            let started = r.record()
            Log.add("rec[\(tag)] prepared=\(prepared) start=\(started)")
            if started { return r }
            r.stop()
            try? FileManager.default.removeItem(at: url)
            return nil
        } catch {
            let e = error as NSError
            Log.add("rec[\(tag)] init FAIL \(e.domain)#\(e.code)")
            return nil
        }
    }

    private func tryEngine() -> Bool {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default,
                                 options: [.mixWithOthers, .allowBluetooth, .defaultToSpeaker])
        try? session.setActive(true, options: [])

        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.inputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            Log.add("engine: 拿不到输入格式 sr=\(fmt.sampleRate) ch=\(fmt.channelCount)")
            return false
        }

        let url = newFileURL()
        do {
            let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
            input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { buffer, _ in
                try? file.write(from: buffer)
            }
            e.prepare()
            try e.start()
            engine = e
            engineURL = url
            Log.add("engine started sr=\(Int(fmt.sampleRate)) ch=\(fmt.channelCount)")
            return true
        } catch {
            let err = error as NSError
            Log.add("engine FAIL \(err.domain)#\(err.code)")
            input.removeTap(onBus: 0)
            e.stop()
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    // MARK: - 停止

    @discardableResult
    func stop() -> URL? {
        meterTimer?.invalidate()
        meterTimer = nil
        level = 0
        onLevel?(0)

        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
            engine = nil
            let url = engineURL
            engineURL = nil
            isRecording = false
            deactivateSession()
            Log.add("engine stopped")
            return url
        }

        guard let r = recorder else {
            isRecording = false
            return nil
        }
        let url = r.url
        r.stop()
        recorder = nil
        isRecording = false
        deactivateSession()
        Log.add("recorder stopped")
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