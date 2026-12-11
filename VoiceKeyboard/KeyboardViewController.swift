import UIKit
import AVFoundation
import WebKit

/// 试用版键盘：一条 88pt 的窄条，左边地球键，中间状态文字，右边麦克风。
/// 录音不再走 AVAudioRecorder（扩展被系统禁止），改用隐藏 WKWebView 的 getUserMedia。
/// 详见 Shared/WebMicRecorder.swift。
final class KeyboardViewController: UIInputViewController {

    private var micButton: UIButton!
    private var statusLabel: UILabel!
    private var globeButton: UIButton!
    private let mic = WebMicRecorder()
    private var recording = false
    private var busy = false

    private let accent = UIColor(red: 0.20, green: 0.42, blue: 0.86, alpha: 1)
    private let accentHot = UIColor(red: 0.86, green: 0.24, blue: 0.24, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        mic.onState = { s in
            Log.add("onState: \(s)")
        }
        mic.attach(to: view)
        setStatus("\(versionTag) · 点麦克风测试")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshStatus()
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

    // MARK: - 录音

    @objc private func tappedMic() {
        Log.add("tap mic fullAccess=\(hasFullAccess) configured=\(Cfg.isConfigured)")
        guard hasFullAccess else {
            setStatus("先去 设置-通用-键盘 打开「允许完全访问」")
            return
        }
        guard !busy else { return }
        if recording {
            recording = false
            micButton.backgroundColor = accent
            let r = mic.end()
            if let wav = r.wav, r.seconds > 0.3 {
                transcribe(wav)
            } else {
                setStatus(String(format: "没录到数据（%.1f 秒）", r.seconds))
            }
        } else {
            recording = true
            micButton.backgroundColor = accentHot
            mic.begin()
            setStatus("录音中… 再点一次结束")
        }
    }

    // MARK: - 转写与上屏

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

    // MARK: - 杂项

    private var versionTag: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(v)(\(b))"
    }

    private func setStatus(_ text: String) {
        statusLabel.text = text
    }

    private func refreshStatus() {
        if !hasFullAccess {
            setStatus("需要「允许完全访问」才能录音")
        } else if recording {
            setStatus("录音中… 再点一次结束")
        } else if busy {
            setStatus("识别中…")
        } else {
            setStatus("\(versionTag) · 点麦克风测试录音通路")
        }
    }
}