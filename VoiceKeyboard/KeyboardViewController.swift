import UIKit
import AVFoundation
import WebKit

/// 一条 88pt 的窄条：左地球键、中间状态、右麦克风。
///
/// 录音有两条路，优先第一条：
///   1) 桥接容器 App（Shared/Bridge + Shared/VoiceEngine）
///      —— 录音发生在 App 进程，音频会话是纯 .record/.measurement，
///         不具备 VoIP 通话特征，不会被巨魔录音机误判成"正在通话"。
///   2) 键盘内隐藏 WKWebView 的 getUserMedia（Shared/WebMicRecorder）
///      —— App 没在后台时的兜底，功能能用，但会触发通话检测。
final class KeyboardViewController: UIInputViewController {

    private enum Source {
        case none, bridge, webkit
    }

    private var micButton: UIButton!
    private var statusLabel: UILabel!
    private var globeButton: UIButton!
    private let mic = WebMicRecorder()

    private var recording = false
    private var busy = false
    private var source: Source = .none
    private var bridgeReady = false

    private var pollTimer: Timer?
    private var pollDeadline = Date()
    private var pollCheck: (() -> Bool)?

    private let accent = UIColor(red: 0.20, green: 0.42, blue: 0.86, alpha: 1)
    private let accentHot = UIColor(red: 0.86, green: 0.24, blue: 0.24, alpha: 1)

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        mic.onState = { s in Log.add("onState: \(s)") }
        mic.attach(to: view)
        setStatus("\(versionTag) · 启动中")
        // 键盘起来就请 App 预热麦克风：这样按下即录，不会吞掉开头半个字
        armBridge()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !recording && !busy { armBridge() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPoll()
        Bridge.sendCommand("disarm")
        bridgeReady = false
    }

    // MARK: - UI

    private func buildUI() {
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)

        // 键盘高度由这条约束决定，改这里就能改键盘高度
        let h = view.heightAnchor.constraint(equalToConstant: 88)
        h.priority = UILayoutPriority(999)
        h.isActive = true

        statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = UIColor(white: 0.92, alpha: 1)
        statusLabel.numberOfLines = 3
        view.addSubview(statusLabel)

        micButton = UIButton(type: .custom)
        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.backgroundColor = accent
        micButton.layer.cornerRadius = 28
        micButton.tintColor = .white
        micButton.setImage(UIImage(systemName: "mic.fill",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)),
                           for: .normal)
        micButton.addTarget(self, action: #selector(tappedMic), for: .touchUpInside)
        view.addSubview(micButton)

        globeButton = UIButton(type: .system)
        globeButton.translatesAutoresizingMaskIntoConstraints = false
        globeButton.tintColor = UIColor(white: 0.8, alpha: 1)
        globeButton.setImage(UIImage(systemName: "globe",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 18)),
                             for: .normal)
        globeButton.addTarget(self, action: #selector(nextKeyboard), for: .touchUpInside)
        view.addSubview(globeButton)

        NSLayoutConstraint.activate([
            globeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            globeButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            globeButton.widthAnchor.constraint(equalToConstant: 36),
            globeButton.heightAnchor.constraint(equalToConstant: 36),

            micButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            micButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 56),
            micButton.heightAnchor.constraint(equalToConstant: 56),

            statusLabel.leadingAnchor.constraint(equalTo: globeButton.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    // MARK: - 桥接握手

    private func armBridge() {
        guard hasFullAccess else {
            setStatus("需要「允许完全访问」")
            return
        }
        Log.add("arm 请求 (fullAccess=\(hasFullAccess))")
        Bridge.sendCommand("arm")
        poll(timeout: 1.5) {
            let st = Bridge.readState()
            if st.state == "standby" || st.state == "recording" {
                self.bridgeReady = true
                self.setStatus("\(self.versionTag) · 就绪，点麦克风说话")
                return true
            }
            if st.state == "error" && !st.error.isEmpty {
                Log.add("arm 失败：\(st.error)")
                self.setStatus("App 录音不可用：\(st.error)")
                return true
            }
            return false
        } onTimeout: {
            Log.add("arm 超时，App 大概没在后台，本次走 WebView 兜底")
            self.bridgeReady = false
            self.setStatus("\(self.versionTag) · 兜底模式（先进一次 App）")
        }
    }

    // MARK: - 录音

    @objc private func tappedMic() {
        Log.add("tap mic fullAccess=\(hasFullAccess) bridge=\(bridgeReady)")
        guard hasFullAccess else {
            setStatus("先去 设置-通用-键盘 打开「允许完全访问」")
            return
        }
        guard !busy else { return }

        if recording {
            switch source {
            case .bridge: endBridge()
            case .webkit: endWebkit()
            case .none: break
            }
        } else {
            if bridgeReady {
                beginBridge()
            } else {
                beginWebkit()
            }
        }
    }

    private func beginBridge() {
        source = .bridge
        Bridge.sendCommand("start")
        poll(timeout: 2.0) {
            let st = Bridge.readState()
            if st.state == "recording" {
                self.recording = true
                self.micButton.backgroundColor = self.accentHot
                self.setStatus("录音中… 再点一次结束")
                return true
            }
            if st.state == "error" {
                Log.add("bridge start 失败：\(st.error)，转 WebView")
                self.bridgeReady = false
                self.source = .none
                self.beginWebkit()
                return true
            }
            return false
        } onTimeout: {
            Log.add("bridge start 超时，转 WebView")
            self.bridgeReady = false
            self.source = .none
            self.beginWebkit()
        }
    }

    private func endBridge() {
        recording = false
        micButton.backgroundColor = accent
        setStatus("识别中…")
        Bridge.sendCommand("stop")
        poll(timeout: 25) {
            let st = Bridge.readState()
            if st.state == "done" {
                self.deliver(st.text)
                return true
            }
            if st.state == "error" {
                self.setStatus(st.error.isEmpty ? "识别失败" : st.error)
                return true
            }
            return false
        } onTimeout: {
            self.setStatus("识别超时，看看 App 里的日志")
        }
        source = .none
    }

    // MARK: - WebView 兜底

    private func beginWebkit() {
        source = .webkit
        recording = true
        micButton.backgroundColor = accentHot
        mic.begin()
        setStatus("录音中…（兜底模式）")
    }

    private func endWebkit() {
        recording = false
        micButton.backgroundColor = accent
        source = .none
        let r = mic.end()
        if let wav = r.wav, r.seconds > 0.3 {
            transcribe(wav)
        } else {
            setStatus(String(format: "没录到数据（%.1f 秒）", r.seconds))
        }
    }

    // MARK: - 兜底路径的转写与上屏

    private func transcribe(_ wav: URL) {
        guard Cfg.isConfigured else {
            setStatus("先在「语音键」App 里填网关地址")
            try? FileManager.default.removeItem(at: wav)
            return
        }
        busy = true
        setStatus("识别中…")
        Task { @MainActor in
            defer { busy = false }
            do {
                let text = try await SpeechClient.transcribe(audioFile: wav)
                Log.add("stt ok: \(text.prefix(40))")
                deliver(text)
            } catch {
                Log.add("stt FAIL \(error.localizedDescription)")
                setStatus(error.localizedDescription)
            }
            try? FileManager.default.removeItem(at: wav)
        }
    }

    // MARK: - 上屏

    private func deliver(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            setStatus("没识别出文字")
            return
        }
        if Cfg.clipboardOnly {
            UIPasteboard.general.string = text
            setStatus("已复制到剪贴板，长按粘贴")
            return
        }
        textDocumentProxy.insertText(text)
        setStatus("已上屏 · 再说一句")
    }

    @objc private func nextKeyboard() {
        advanceToNextInputMode()
    }

    // MARK: - 定时轮询

    private func poll(timeout: TimeInterval, _ check: @escaping () -> Bool, onTimeout: @escaping () -> Void) {
        stopPoll()
        pollDeadline = Date().addingTimeInterval(timeout)
        pollCheck = check
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.pollCheck?() == true {
                self.stopPoll()
                return
            }
            if Date() > self.pollDeadline {
                self.stopPoll()
                onTimeout()
            }
        }
        if pollTimer != nil {
            // 立刻先跑一次，别等第一个 0.1s 间隔
            if pollCheck?() == true {
                stopPoll()
            } else if Date() > pollDeadline {
                stopPoll()
                onTimeout()
            }
        }
    }

    private func stopPoll() {
        pollTimer?.invalidate()
        pollTimer = nil
        pollCheck = nil
    }

    // MARK: - 杂项

    private var versionTag: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(v)(\(b))"
    }

    private func setStatus(_ text: String) {
        statusLabel.text = text
    }
}