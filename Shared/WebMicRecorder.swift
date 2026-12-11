import Foundation
import WebKit

/// 用 WKWebView 的 getUserMedia 在键盘扩展里录音。
/// 原理：扩展自己拿不到麦克风（苹果明令禁止），但 WebKit 是系统进程，可以。
/// 所以塞一个 1×1pt、alpha 0.01 的 web view 进键盘——必须在 window 里、不能被 hidden，
/// 否则 WebKit 判定为不可见会限流。音频由 JS 降采样成 16kHz 单声道 PCM，base64 回传。
final class WebMicRecorder: NSObject, WKScriptMessageHandler, WKUIDelegate {

    private var webView: WKWebView?
    private var fileHandle: FileHandle?
    private var fileURL: URL?
    private var bytes = 0
    private var chunks = 0
    private var lastPeak: Double = 0

    var onState: ((String) -> Void)?

    // MARK: - 装配

    func attach(to host: UIView) {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(self, name: "vk")

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        wv.alpha = 0.01
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.isHidden = false          // 必须是可见状态，只有 alpha 压到 0.01
        wv.scrollView.isScrollEnabled = false
        wv.uiDelegate = self
        host.addSubview(wv)
        webView = wv

        wv.loadHTMLString(Self.page, baseURL: URL(string: "https://voicekey.local")!)
        Log.add("WebMicRecorder attached")
    }

    // MARK: - 开始 / 结束

    func begin() {
        bytes = 0
        chunks = 0
        lastPeak = 0

        let url = Self.tempFile()
        fileURL = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: url)

        webView?.evaluateJavaScript("void vkStart()") { _, err in
            if let err = err { Log.add("vkStart error \(err.localizedDescription)") }
        }
        Log.add("begin -> \(url.lastPathComponent)")
    }

    /// 结束录音，返回 (秒数, 封好头的 WAV 路径)
    @discardableResult
    func end() -> (seconds: Double, wav: URL?) {
        webView?.evaluateJavaScript("void vkStop()")
        fileHandle?.closeFile()
        fileHandle = nil
        let secs = Double(bytes) / 32000.0
        Log.add(String(format: "END chunks=%d bytes=%d secs=%.1f peak=%.2f", chunks, bytes, secs, lastPeak))

        guard bytes > 0, let pcm = fileURL else { return (secs, nil) }
        let wav = Self.wrapPCM(asWAV: pcm)
        if wav == nil { Log.add("WAV 封装失败") }
        try? FileManager.default.removeItem(at: pcm)
        return (secs, wav)
    }

    /// 16kHz / 单声道 / 16bit 的裸 PCM 加 44 字节 RIFF 头
    private static func wrapPCM(asWAV pcmURL: URL) -> URL? {
        guard let data = try? Data(contentsOf: pcmURL), !data.isEmpty else { return nil }
        let sampleRate: UInt32 = 16000
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let blockAlign = channels * bits / 8
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataSize = UInt32(data.count)

        var header = Data()
        func str(_ s: String) { header.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }

        str("RIFF"); u32(36 + dataSize); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(channels); u32(sampleRate); u32(byteRate); u16(blockAlign); u16(bits)
        str("data"); u32(dataSize)

        var out = header
        out.append(data)
        let wavURL = pcmURL.deletingPathExtension().appendingPathExtension("wav")
        do {
            try out.write(to: wavURL)
            Log.add("WAV \(wavURL.lastPathComponent) \(out.count) bytes")
            return wavURL
        } catch {
            Log.add("WAV 写入失败 \(error.localizedDescription)")
            return nil
        }
    }

    private static func tempFile() -> URL {
        let dir: URL
        if let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Cfg.appGroupID) {
            dir = c.appendingPathComponent("VoiceKeyTmp", isDirectory: true)
        } else {
            dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("web-\(UUID().uuidString).pcm")
    }

    // MARK: - WKUIDelegate：自己放行麦克风

    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        Log.add("webkit 申请麦克风 origin=\(origin.host) type=\(type.rawValue) -> grant")
        decisionHandler(.grant)
    }

    // MARK: - JS 回调

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let t = body["t"] as? String else { return }

        switch t {
        case "state":
            let v = body["v"] as? String ?? ""
            Log.add("js state: \(v)")
            if v.hasPrefix("stream ok") || v.hasPrefix("ctx rate") { onState?(v) }

        case "error":
            let v = body["v"] as? String ?? "?"
            Log.add("js ERROR: \(v)")
            onState?("WebKit 录音失败")

        case "pcm":
            guard let b64 = body["b"] as? String, let data = Data(base64Encoded: b64) else { return }
            fileHandle?.write(data)
            bytes += data.count
            chunks += 1
            if let p = body["peak"] as? Double, p > lastPeak { lastPeak = p }
            if chunks % 5 == 0 {
                Log.add(String(format: "pcm #%d bytes=%d peak=%.2f", chunks, bytes, lastPeak))
            }

        default:
            Log.add("js unknown: \(t)")
        }
    }

    // MARK: - 页面

    private static let page = """
    <!doctype html>
    <html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    </head><body>
    <script>
    var ctx=null, stream=null, node=null, chunks=0;
    function post(o){ try{ window.webkit.messageHandlers.vk.postMessage(o); }catch(e){} }
    function b64(bytes){
      var s='', step=8192;
      for(var i=0;i<bytes.length;i+=step){
        s += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(i+step, bytes.length)));
      }
      return btoa(s);
    }
    async function vkStart(){
      try{
        if(!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia){
          post({t:'error', v:'no getUserMedia'}); return;
        }
        // 关键：关掉回声消除/降噪/自动增益。
        // echoCancellation 会强制走语音处理通道（VPIO），把音频会话切成 voiceChat 模式，
        // 巨魔录音机、系统通话检测都会把它当成一次 VoIP 通话，从而误触发通话录音。
        stream = await navigator.mediaDevices.getUserMedia({
          audio: {
            channelCount: 1,
            sampleRate: 16000,
            echoCancellation: false,
            noiseSuppression: false,
            autoGainControl: false
          }
        });
        var track = stream.getAudioTracks()[0];
        var s = track ? track.getSettings() : {};
        post({t:'state', v:'stream ok '+JSON.stringify(s)});

        var AC = window.AudioContext || window.webkitAudioContext;
        try { ctx = new AC({sampleRate:16000}); } catch(e) { ctx = new AC(); }
        post({t:'state', v:'ctx rate '+ctx.sampleRate});

        var src = ctx.createMediaStreamSource(stream);
        node = ctx.createScriptProcessor(4096, 1, 1);
        node.onaudioprocess = function(ev){
          var f = ev.inputBuffer.getChannelData(0), n = f.length;
          var buf = new ArrayBuffer(n*2), view = new DataView(buf), peak = 0;
          for(var i=0;i<n;i++){
            var v = f[i]; if(v>1) v=1; if(v<-1) v=-1;
            var a = Math.abs(v); if(a>peak) peak=a;
            view.setInt16(i*2, v<0 ? v*0x8000 : v*0x7FFF, true);
          }
          chunks++;
          post({t:'pcm', b:b64(new Uint8Array(buf)), peak:peak});
        };
        src.connect(node);
        node.connect(ctx.destination);
        post({t:'state', v:'recording'});
      }catch(err){
        post({t:'error', v:''+err});
      }
    }
    function vkStop(){
      try{
        if(node){ node.onaudioprocess=null; node.disconnect(); node=null; }
        if(stream){ stream.getTracks().forEach(function(t){ t.stop(); }); stream=null; }
        if(ctx){ ctx.close(); ctx=null; }
      }catch(e){}
      post({t:'state', v:'stopped chunks='+chunks});
    }
    </script>
    </body></html>
    """
}