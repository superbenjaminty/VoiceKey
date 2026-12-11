import UIKit
import AVFoundation

/// 只有一个麦克风键的键盘：点一下开始录音、再点一下结束并上屏（设置里可切成按住说）。
final class KeyboardViewController: UIInputViewController {

    private let recorder = AudioRecorder()
    private var micButton: UIButton!
    private var ringView: UIView!
    private var statusLabel: UILabel!
    private var globeButton: UIButton!
    private var spinner: UIActivityIndicatorView!
    private var busy = false

    private let accent = UIColor(red: 0.20, green: 0.42, blue: 0.86, alpha: 1)
    private let accentHot = UIColor(red: 0.86, green: 0.24, blue: 0.24, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        AudioRecorder.cleanOldFiles()

        recorder.onLevel = { [weak self] level in
            guard let self = self else { return }
            let scale = 1 + CGFloat(level) * 0.34
            self.ringView.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        wireMicButton()
        refreshStatus()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        recorder.cancel()
    }

    // MARK: - UI

    private func buildUI() {
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)

        let h = view.heightAnchor.constraint(equalToConstant: 236)
        h.priority = UILayoutPriority(999)
        h.isActive = true

        ringView = UIView()
        ringView.translatesAutoresizingMaskIntoConstraints = false
        ringView.backgroundColor = .clear
        ringView.layer.cornerRadius = 60
        ringView.layer.borderWidth = 2
        ringView.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
        view.addSubview(ringView)

        micButton = UIButton(type: .custom)
        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.backgroundColor = accent
        micButton.layer.cornerRadius = 48
        micButton.tintColor = .white
        micButton.setImage(UIImage(systemName: "mic.fill",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold)),
                           for: .normal)
        view.addSubview(micButton)

        statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = UIColor(white: 0.92, alpha: 1)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 4
        view.addSubview(statusLabel)

        globeButton = UIButton(type: .system)
        globeButton.translatesAutoresizingMaskIntoConstraints = false
        globeButton.tintColor = UIColor(white: 0.85, alpha: 1)
        globeButton.setImage(UIImage(systemName: "globe",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)),
                             for: .normal)
        globeButton.addTarget(self, action: #selector(nextKeyboard), for: .touchUpInside)
        view.addSubview(globeButton)

        spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            ringView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            ringView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -14),
            ringView.widthAnchor.constraint(equalToConstant: 120),
            ringView.heightAnchor.constraint(equalToConstant: 120),

            micButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            micButton.centerYAnchor.constraint(equalTo: ringView.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 96),
            micButton.heightAnchor.constraint(equalToConstant: 96),

            statusLabel.topAnchor.constraint(equalTo: micButton.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            globeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            globeButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            globeButton.widthAnchor.constraint(equalToConstant: 40),
            globeButton.heightAnchor.constraint(equalToConstant: 34),

            spinner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            spinner.centerYAnchor.constraint(equalTo: globeButton.centerYAnchor)
        ])
    }

    private func wireMicButton() {
        micButton.removeTarget(nil, action: nil, for: .allEvents)
        if Cfg.holdToTalk {
            micButton.addTarget(self, action: #selector(startRecording), for: .touchDown)
            micButton.addTarget(self, action: #selector(stopRecording),
                                for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        } else {
            micButton.addTarget(self, action: #selector(toggleRecording), for: .touchUpInside)
        }
    }

    // MARK: - 录音

    @objc private func toggleRecording() {
        if recorder.isRecording { stopRecording() } else { startRecording() }
    }

    @objc private func startRecording() {
        Log.add("tap mic fullAccess=\(hasFullAccess) configured=\(Cfg.isConfigured) perm=\(AudioRecorder.permissionText())")
        guard !busy else { return }
        guard hasFullAccess else {
            setStatus("需要到 设置-通用-键盘 里打开「允许完全访问」")
            return
        }
        guard Cfg.isConfigured else {
            setStatus("先在「语音键」App 里填服务端地址")
            return
        }

        // 键盘扩展弹不出系统授权框，但可以在“还没问过”时触发一次。
        // 若宿主 App 之前问过并拒了，这里只会拿到 denied，只能去设置里开。
        let perm = AVAudioSession.sharedInstance().recordPermission
        if perm == .undetermined {
            setStatus("正在请求麦克风权限，请点「允许」")
            AudioRecorder.requestMicPermission { [weak self] granted in
                guard let self = self else { return }
                if granted {
                    self.startRecording()
                } else {
                    self.setStatus("麦克风被拒绝：设置 → 语音键 → 打开「麦克风」")
                }
            }
            return
        }
        guard perm == .granted else {
            setStatus("麦克风被拒绝：设置 → 语音键 → 打开「麦克风」")
            return
        }

        do {
            try recorder.start()
            micButton.backgroundColor = accentHot
            setStatus(Cfg.holdToTalk ? "正在录音…松手上屏" : "正在录音…再点一次结束")
        } catch {
            micButton.backgroundColor = accent
            Log.add("start FAIL \(error.localizedDescription)")
            setStatus("\(error.localizedDescription) ｜ 详情见 App「诊断」")
        }
    }

    @objc private func stopRecording() {
        guard recorder.isRecording else { return }
        guard let url = recorder.stop() else {
            micButton.backgroundColor = accent
            setStatus("没录到内容")
            return
        }

        micButton.backgroundColor = accent
        busy = true
        spinner.startAnimating()
        setStatus("识别中…")

        Task { @MainActor in
            defer {
                busy = false
                spinner.stopAnimating()
            }
            do {
                let text = try await SpeechClient.transcribe(audioFile: url)
                deliver(text)
            } catch {
                setStatus(error.localizedDescription)
            }
            try? FileManager.default.removeItem(at: url)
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
            setStatus("已复制到剪贴板，长按输入框粘贴")
            return
        }
        textDocumentProxy.insertText(text)
        setStatus("已输入")
    }

    // MARK: - 杂项

    @objc private func nextKeyboard() {
        advanceToNextInputMode()
    }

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
            setStatus("允许完全访问后才能联网识别")
        } else if !Cfg.isConfigured {
            setStatus("先在「语音键」App 里填服务端地址")
        } else if !AudioRecorder.micPermissionGranted() {
            setStatus("先在「语音键」App 里允许麦克风")
        } else {
            setStatus("\(versionTag) · " + (Cfg.holdToTalk ? "按住说话，松手出字" : "点一下开始，再点结束"))
        }
    }
}
