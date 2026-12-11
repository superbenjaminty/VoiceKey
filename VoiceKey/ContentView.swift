import SwiftUI
import UIKit
import AVFoundation

final class Store: ObservableObject {
    @Published var baseURL: String
    @Published var token: String
    @Published var language: String
    @Published var holdToTalk: Bool
    @Published var clipboardOnly: Bool
    @Published var keepAlive: Bool

    init() {
        baseURL = Cfg.baseURL
        token = Cfg.token
        language = Cfg.language
        holdToTalk = Cfg.holdToTalk
        clipboardOnly = Cfg.clipboardOnly
        keepAlive = Cfg.bool("keepAlive", fallback: true)
    }

    func save() {
        Cfg.save(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kBaseURL)
        Cfg.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kToken)
        Cfg.save(language.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kLanguage)
        Cfg.save(holdToTalk, for: Cfg.kHoldToTalk)
        Cfg.save(clipboardOnly, for: Cfg.kClipboardOnly)
        Cfg.save(keepAlive, for: "keepAlive")
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var recorder = AudioRecorder()

    @State private var busy = false
    @State private var result = ""
    @State private var errorText = ""
    @State private var saved = false
    @State private var logText = ""
    @State private var copyHint = ""
    @State private var engineText = "—"
    @State private var bridgeHint = ""
    @State private var ticker: Timer? 

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.1.253:8080", text: $store.baseURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Token（没开鉴权留空）", text: $store.token)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("网关地址")
                } footer: {
                    Text("只填主机和端口就行，路径会自动补成 /v1/audio/transcriptions。")
                }

                Section {
                    Toggle("按住说话，松手上屏", isOn: $store.holdToTalk)
                    Toggle("只复制到剪贴板", isOn: $store.clipboardOnly)
                } header: {
                    Text("交互")
                } footer: {
                    Text("默认关闭第一个开关：点一下开始录音，再点一下结束。个别 App 不吃插入文字，就开剪贴板模式手动粘贴。")
                }

                Section {
                    HStack {
                        Text("引擎状态")
                        Spacer()
                        Text(engineText)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("后台常驻（免跳转的关键）", isOn: $store.keepAlive)
                        .onChange(of: store.keepAlive) { _ in store.save() }
                    HStack(spacing: 14) {
                        Button("引擎自测开始") { Bridge.sendCommand("start") }
                        Button("结束并识别") { Bridge.sendCommand("stop") }
                    }
                    if !bridgeHint.isEmpty {
                        Text(bridgeHint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("后台录音引擎")
                } footer: {
                    Text("录音实际发生在这个 App 里（键盘只是发指令），音频会话用「录音笔」语义，不会触发通话检测。后台常驻靠一条静音播放维持进程，关掉它就只能退回键盘内 WebView 录音。")
                }

                Section {
                    HStack(spacing: 14) {
                        Button(recorder.isRecording ? "停止并上屏" : "录一段试试") {
                            toggleTest()
                        }
                        .disabled(busy || store.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if busy || recorder.isRecording {
                            ProgressView()
                        }
                    }
                    if !result.isEmpty {
                        Text(result)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("自测")
                } footer: {
                    Text("在 App 里录一段，走同一个接口转写，用来确认地址和网关没问题。")
                }

                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(Cfg.versionText)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("麦克风权限")
                        Spacer()
                        Text(AudioRecorder.permissionText())
                            .foregroundStyle(.secondary)
                    }
                    ScrollView {
                        Text(logText)
                            .font(.system(size: 10, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 170)
                    HStack {
                        Button("刷新") { logText = Log.read() }
                        Button("复制日志") {
                            UIPasteboard.general.string = logText
                            copyHint = "已复制"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copyHint = "" }
                        }
                        Button("清空") { Log.clear(); logText = Log.read() }
                        if !copyHint.isEmpty {
                            Text(copyHint).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("打开本 App 的系统设置") {
                        if let u = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(u)
                        }
                    }
                } header: {
                    Text("诊断日志")
                } footer: {
                    Text("键盘里点麦克风失败时，把下面这段日志复制发我，能直接看出卡在哪一步。")
                }

                Section {
                    Button("允许麦克风") {
                        AudioRecorder.requestMicPermission { _ in }
                    }
                    Text("1. 点上面按钮，允许麦克风。")
                    Text("2. 设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 语音键。")
                    Text("3. 点进「语音键」，打开「允许完全访问」，否则键盘不能联网。")
                    Text("4. 任意输入框点地球键切过去，点麦克风说话，再点一下结束。")
                } header: {
                    Text("开起来")
                } footer: {
                    Text("键盘里没有字母键。要打字就用地球键切回元书。")
                }
            }
            .navigationTitle("语音键")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(saved ? "已保存" : "保存") {
                        store.save()
                        saved = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { saved = false }
                    }
                }
            }
            .onAppear {
                store.save()
                VoiceEngine.shared.bootstrap()
                AudioRecorder.requestMicPermission { _ in }
                logText = Log.read()
                refreshEngine()
                ticker?.invalidate()
                ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                    refreshEngine()
                }
            }
            .onDisappear {
                ticker?.invalidate()
                ticker = nil
            }
        }
    }

    private func refreshEngine() {
        let phase = VoiceEngine.shared.phase.rawValue
        let st = Bridge.readState()
        engineText = "\(phase) / \(st.state)"
        var parts: [String] = []
        if !st.text.isEmpty { parts.append("结果：\(st.text)") }
        if !st.error.isEmpty { parts.append("错误：\(st.error)") }
        bridgeHint = parts.joined(separator: "\n")
    }

    private func toggleTest() {
        if recorder.isRecording {
            guard let url = recorder.stop() else { return }
            busy = true
            errorText = ""
            result = ""
            Task { @MainActor in
                do {
                    result = try await SpeechClient.transcribe(audioFile: url)
                } catch {
                    errorText = error.localizedDescription
                }
                try? FileManager.default.removeItem(at: url)
                busy = false
            }
        } else {
            store.save()
            errorText = ""
            do {
                try recorder.start()
            } catch {
                errorText = "录音启动失败：\(error.localizedDescription)"
            }
        }
    }
}
