import SwiftUI
import UIKit
import AVFoundation

final class Store: ObservableObject {
    @Published var baseURL: String
    @Published var token: String
    @Published var language: String
    @Published var holdToTalk: Bool
    @Published var clipboardOnly: Bool

    init() {
        baseURL = Cfg.baseURL
        token = Cfg.token
        language = Cfg.language
        holdToTalk = Cfg.holdToTalk
        clipboardOnly = Cfg.clipboardOnly
    }

    func save() {
        Cfg.save(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kBaseURL)
        Cfg.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kToken)
        Cfg.save(language.trimmingCharacters(in: .whitespacesAndNewlines), for: Cfg.kLanguage)
        Cfg.save(holdToTalk, for: Cfg.kHoldToTalk)
        Cfg.save(clipboardOnly, for: Cfg.kClipboardOnly)
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var recorder = AudioRecorder()

    @State private var busy = false
    @State private var result = ""
    @State private var errorText = ""
    @State private var saved = false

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
                        Text("麦克风权限")
                        Spacer()
                        Text(AudioRecorder.permissionText())
                            .foregroundStyle(.secondary)
                    }
                    if !Cfg.lastError.isEmpty {
                        Text(Cfg.lastError)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Button("打开本 App 的系统设置") {
                        if let u = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(u)
                        }
                    }
                } header: {
                    Text("诊断")
                } footer: {
                    Text("键盘里录音失败时，这里能看到权限状态和最近一次录音的错误码。")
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
                AudioRecorder.requestMicPermission { _ in }
            }
        }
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
