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

        webView?.evaluateJavaScript("vkStart()") { _, err in
            if let err = err { Log.add("vkStart error \(err.localizedDescription)") }
        }
        Log.add("begin -> \(url.lastPathComponent)")
    }

    /// 返回录到的秒数（按 16k 单声道 16bit 估算）
    @discardableResult
    func end() -> Double {
        webView?.evaluateJavaScript("vkStop()")
        fileHandle?.closeFile()
        fileHandle = nil
        let secs = Double(bytes) / 32000.0
        Log.add(String(format: "END chunks=%d bytes=%d secs=%.1f peak=%.2f", chunks, bytes, secs, lastPeak))
        return secs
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
        stream = await navigator.mediaDevices.getUserMedia({audio:true});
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