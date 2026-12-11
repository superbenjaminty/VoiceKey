import Foundation
import AVFoundation

/// 容器 App 侧的录音引擎：键盘点麦克风时，实际录音发生在这里。
///
/// 关键点（也是这一版存在的唯一理由）：
///   - 音频会话只用 .record + .measurement，这是"录音笔"语义，
///     既不是 playAndRecord，也不带 voiceChat 模式，系统层面不具备通话特征。
///   - 绝不碰 Voice Processing I/O、绝不开 setVoiceProcessingEnabled。
///     一旦碰到，模式会被隐式置成 voiceChat，巨魔录音机就会当成通话开始录。
///
/// 三种状态：
///   idle      —— 只有静音 playback 在跑，用来让 App 在后台不被挂起
///   standby   —— 麦克风已热（引擎在跑、数据丢弃），按下即录，不吞字
///   recording —— 数据写进 wav
final class VoiceEngine {

    static let shared = VoiceEngine()

    enum Phase: String {
        case idle, standby, recording, uploading
    }

    private(set) var phase: Phase = .idle
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var keepAlive: AVAudioPlayer?
    private var started = false
    private var lastActivity = Date()
    private var watchdog: Timer?
    private var lastHandledSeq = 0

    /// 键盘弹出后多久没动作就退掉预热（省电、也让麦克风指示灯灭掉）
    private let standbyIdleLimit: TimeInterval = 60

    var onPhaseChange: ((Phase) -> Void)?

    // MARK: - 生命周期

    func bootstrap() {
        guard !started else { return }
        started = true
        Log.add("engine boot \(Cfg.versionText)")

        Bridge.observe(Bridge.cmdNotification) { [weak self] in
            self?.handleCommand()
        }
        Bridge.observe("com.voicekey.wake") { [weak self] in
            self?.readCommand()
        }

        startKeepAlive()
        setPhase(.idle)
        Bridge.publish(state: "idle")

        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // 顺手清掉上次崩溃留下的残片
        AudioRecorder.cleanOldFiles()
    }

    private func tick() {
        guard phase == .standby else { return }
        if Date().timeIntervalSince(lastActivity) > standbyIdleLimit {
            Log.add("standby 超时，退出预热")
            teardownEngine()
            startKeepAlive()
            setPhase(.idle)
            Bridge.publish(state: "idle")
        }
    }

    private func setPhase(_ p: Phase) {
        phase = p
        // 上传回调里可能不在主线程，UI 订阅者要收到主线程的通知
        if Thread.isMainThread {
            onPhaseChange?(p)
        } else {
            DispatchQueue.main.async { [weak self] in self?.onPhaseChange?(p) }
        }
    }

    // MARK: - 指令

    private func handleCommand() {
        readCommand()
    }

    private func readCommand() {
        let cmd = Bridge.lastCommand()
        guard cmd.seq > lastHandledSeq, !cmd.action.isEmpty else { return }
        lastHandledSeq = cmd.seq
        lastActivity = Date()
        Log.add("engine 收到指令 \(cmd.action) #\(cmd.seq)")

        switch cmd.action {
        case "arm":
            enterStandby()
        case "start":
            beginRecording()
        case "stop":
            endRecording()
        case "cancel":
            cancelRecording()
        case "disarm":
            if phase == .standby {
                teardownEngine()
                startKeepAlive()
                setPhase(.idle)
            }
            Bridge.publish(state: "idle")
        case "ping":
            Bridge.publish(state: phase.rawValue)
        default:
            Log.add("engine 未知指令 \(cmd.action)")
        }
    }

    // MARK: - 预热

    private func enterStandby() {
        if phase == .standby {
            Bridge.publish(state: "standby")
            return
        }
        guard phase == .idle else {
            Bridge.publish(state: phase.rawValue)
            return
        }
        guard configureSession() else { return }
        stopKeepAlive()

        let input = engine.inputNode
        let fmt = input.inputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            Log.add("standby: 输入格式不可用 sr=\(fmt.sampleRate) ch=\(fmt.channelCount)")
            Bridge.publish(state: "error", error: "拿不到麦克风输入")
            startKeepAlive()
            return
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buffer, _ in
            guard let self = self, self.phase == .recording else { return }
            try? self.file?.write(from: buffer)
        }

        engine.prepare()
        do {
            try engine.start()
            Log.add("standby 就绪 sr=\(Int(fmt.sampleRate)) ch=\(fmt.channelCount)")
            setPhase(.standby)
            Bridge.publish(state: "standby")
        } catch {
            let e = error as NSError
            Log.add("standby engine.start FAIL \(e.domain)#\(e.code)")
            input.removeTap(onBus: 0)
            Bridge.publish(state: "error", error: "麦克风打不开 \(e.code)")
            startKeepAlive()
        }
    }

    // MARK: - 录音

    private func beginRecording() {
        if phase == .idle {
            // 键盘没预热就直接按了：先热再录，会丢开头约 100ms
            enterStandby()
        }
        guard phase == .standby else {
            Bridge.publish(state: phase.rawValue)
            return
        }

        let url = newFileURL()
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        do {
            // AVAudioFile 写入时会把引擎的 48k 浮点自动转成 16k/16bit 单声道
            file = try AVAudioFile(forWriting: url, settings: settings)
        } catch {
            let e = error as NSError
            Log.add("录音文件创建失败 \(e.domain)#\(e.code)")
            Bridge.publish(state: "error", error: "建不了录音文件 \(e.code)")
            return
        }
        fileURL = url
        lastActivity = Date()
        setPhase(.recording)
        Bridge.publish(state: "recording")
        Log.add("RECORDING 开始")
    }

    private func endRecording() {
        guard phase == .recording, let url = fileURL else {
            Bridge.publish(state: "idle")
            return
        }
        file = nil
        fileURL = nil
        teardownEngine()
        setPhase(.uploading)
        Bridge.publish(state: "uploading")

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        Log.add("RECORDING 结束 bytes=\(size)")
        // 16k/16bit 单声道 ≈ 32KB/s，少于 1KB 基本是空录
        if size < 1024 {
            Bridge.publish(state: "error", error: "没录到声音")
            try? FileManager.default.removeItem(at: url)
            setPhase(.idle)
            startKeepAlive()
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let text = try await SpeechClient.transcribe(audioFile: url)
                Log.add("stt ok: \(text.prefix(30))")
                Bridge.publish(state: "done", text: text)
            } catch {
                Log.add("stt FAIL \(error.localizedDescription)")
                Bridge.publish(state: "error", error: error.localizedDescription)
            }
            try? FileManager.default.removeItem(at: url)
            self.setPhase(.idle)
            self.startKeepAlive()
        }
    }

    private func cancelRecording() {
        if phase == .recording, let url = fileURL {
            file = nil
            fileURL = nil
            try? FileManager.default.removeItem(at: url)
        }
        teardownEngine()
        startKeepAlive()
        setPhase(.idle)
        Bridge.publish(state: "idle")
    }

    // MARK: - 会话与设备

    /// 只选"录音笔"语义，三条都刻意避开 playAndRecord + voiceChat。
    private func configureSession() -> Bool {
        let s = AVAudioSession.sharedInstance()
        let candidates: [(AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)] = [
            (.record, .measurement, []),
            (.record, .default, []),
            (.playAndRecord, .default, [.mixWithOthers, .defaultToSpeaker])
        ]
        for (cat, mode, opts) in candidates {
            do {
                try s.setCategory(cat, mode: mode, options: opts)
                try s.setActive(true, options: [])
                Log.add("session ok \(cat.rawValue)/\(mode.rawValue)")
                return true
            } catch {
                let e = error as NSError
                Log.add("session FAIL \(cat.rawValue)/\(mode.rawValue) \(e.domain)#\(e.code)")
            }
        }
        Bridge.publish(state: "error", error: "音频会话激活失败")
        return false
    }

    private func teardownEngine() {
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 保活

    /// 后台常驻靠一条静音 playback，category 是 playback（不是通话语义），
    /// 目的是让 App 在别的应用前台时仍能收到键盘的指令。
    private func startKeepAlive() {
        guard Cfg.bool("keepAlive", fallback: true) else {
            Log.add("保活已关闭")
            return
        }
        if let p = keepAlive, p.isPlaying { return }

        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true, options: [])

        guard let url = silentFileURL() else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1
            p.volume = 0
            p.play()
            keepAlive = p
            Log.add("保活开始")
        } catch {
            Log.add("保活失败 \(error.localizedDescription)")
        }
    }

    private func stopKeepAlive() {
        keepAlive?.stop()
        keepAlive = nil
    }

    /// 生成 0.2 秒静音 wav，当保活素材。
    private func silentFileURL() -> URL? {
        let dir = tmpDirectory
        let url = dir.appendingPathComponent("silence.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let frames = 3200                     // 16k * 0.2s
        let dataBytes = frames * 2
        var data = Data()
        func le32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func le16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); le32(36 + dataBytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); le32(16); le16(1); le16(1)
        le32(16000); le32(16000 * 2); le16(2); le16(16)
        data.append(contentsOf: Array("data".utf8)); le32(dataBytes)
        data.append(Data(count: dataBytes))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do { try data.write(to: url); return url } catch { return nil }
    }

    // MARK: - 路径

    private var tmpDirectory: URL {
        if let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            return c.appendingPathComponent("VoiceKeyTmp", isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    private func newFileURL() -> URL {
        let dir = tmpDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("rec-\(UUID().uuidString).wav")
    }
}