import SwiftUI

@main
struct VoiceKeyApp: App {

    init() {
        // 尽早启动：保活会话 + 监听键盘指令。
        // 放这里而不是 ContentView.onAppear，是为了让冷启动后立刻就能被键盘唤起。
        VoiceEngine.shared.bootstrap()
        AudioRecorder.requestMicPermission { _ in }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}