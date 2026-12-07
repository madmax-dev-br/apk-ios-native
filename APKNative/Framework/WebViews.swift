import UIKit
import WebKit
import UniformTypeIdentifiers

/// android.webkit.WebView on WKWebView: loading (URL, data, POST), history, JavaScript (evaluateJavascript and
/// @JavascriptInterface objects), and the app's WebViewClient / WebChromeClient callbacks.
final class AWeb: AView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let web: WKWebView
    var client: JObject?
    var chrome: JObject?
    var interfaces: [String: JObject] = [:]
    var auth: [String: [String]] = [:]
    var programmatic = 0          // loads the app asked for: they are not offered to shouldOverrideUrlLoading
    var settings: JObject?

    init() {
        let conf = WKWebViewConfiguration()
        let assets = AssetSchemeHandler()
        conf.setURLSchemeHandler(assets, forURLScheme: AWeb.assetScheme)
        web = WKWebView(frame: .zero, configuration: conf)
        super.init(kind: .view)
        assets.owner = self
        web.navigationDelegate = self
        web.uiDelegate = self
        ui.addSubview(web)
        ui.isUserInteractionEnabled = true
        // console.* and the JavaScript interfaces reach the app through these
        conf.userContentController.add(WeakHandler(self), name: "apkConsole")
        conf.userContentController.addUserScript(WKUserScript(source: """
            (function(){ ['log','info','warn','error','debug'].forEach(function(l){ var o = console[l];
              console[l] = function(){ try { window.webkit.messageHandlers.apkConsole.postMessage({level:l, message:Array.prototype.map.call(arguments, String).join(' ')}); } catch(e){}
                return o && o.apply(console, arguments); }; }); })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize { CGSize(width: 300, height: 300) }

    // file:///android_asset/ and file:///android_res/ are the APK's own files: served from the archive through a
    // scheme of our own, and named to the app by their Android URLs.
    static let assetScheme = "apk-asset"
    static func toWeb(_ s: String) -> String {
        if s.hasPrefix("file:///android_asset/") { return "\(assetScheme)://asset/" + s.dropFirst("file:///android_asset/".count) }
        if s.hasPrefix("file:///android_res/") { return "\(assetScheme)://res/" + s.dropFirst("file:///android_res/".count) }
        return s
    }
    static func toAndroid(_ s: String) -> String {
        if s.hasPrefix("\(assetScheme)://asset/") { return "file:///android_asset/" + s.dropFirst("\(assetScheme)://asset/".count) }
        if s.hasPrefix("\(assetScheme)://res/") { return "file:///android_res/" + s.dropFirst("\(assetScheme)://res/".count) }
        return s
    }
    override func layoutContent(_ rect: CGRect) { web.frame = rect }

    func dispatch(_ what: String, _ body: @escaping (VM, JObject) throws -> Void) {
        guard let o = obj else { return }
        host?.dispatch(what) { vm in try body(vm, o) }
    }

    // MARK: JavaScript interfaces
    func installInterfaces(_ vm: VM) {
        let ucc = web.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: """
            (function(){ ['log','info','warn','error','debug'].forEach(function(l){ var o = console[l];
              console[l] = function(){ try { window.webkit.messageHandlers.apkConsole.postMessage({level:l, message:Array.prototype.map.call(arguments, String).join(' ')}); } catch(e){}
                return o && o.apply(console, arguments); }; }); })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        var js = "window.__apkCall = function(o, m, a){ var r = prompt('apkbridge:' + JSON.stringify({o:o, m:m, a:a})); return r === null ? undefined : r; };\n"
        for (name, obj) in interfaces {
            // only methods annotated @JavascriptInterface are exposed, as on Android 4.2+
            var names = Set<String>()
            var c: JClass? = obj.cls
            while let k = c, !k.isFramework {
                for m in k.methods.values where m.cls === k && !m.isStatic && m.name != "<init>"
                    && Annotations.ofMethod(m).contains(where: { $0.type == "Landroid/webkit/JavascriptInterface;" }) { names.insert(m.name) }
                c = k.superclass
            }
            let methods = names.map { "\"\($0)\": function(){ return window.__apkCall(\"\(name)\", \"\($0)\", Array.prototype.map.call(arguments, function(x){ return x === undefined || x === null ? null : String(x); })); }" }
            js += "window[\"\(name)\"] = {\(methods.joined(separator: ", "))};\n"
        }
        ucc.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard prompt.hasPrefix("apkbridge:"), let data = prompt.dropFirst(10).data(using: .utf8),
              let call = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = call["o"] as? String, let method = call["m"] as? String, let target = interfaces[name],
              let host, let vm = host.vm else { completionHandler(nil); return }
        let args = (call["a"] as? [Any]) ?? []
        var result: String?
        vm.threads.locked {
            do {
                var found: JMethod?
                var k: JClass? = target.cls
                while let c = k, found == nil {
                    found = c.methods.values.first { $0.name == method && JMethod.split($0.desc).0.count == args.count && !$0.isStatic }
                    k = c.superclass
                }
                guard let m = found else { return }
                let params = JMethod.split(m.desc).0
                var values: [Value] = [.ref(target)]
                for (p, a) in zip(params, args) {
                    let s = a as? String
                    switch p {
                    case "I", "S", "B", "C": values.append(.i(Int32(s ?? "") ?? 0))
                    case "J": values.append(.j(Int64(s ?? "") ?? 0))
                    case "Z": values.append(.z(s == "true"))
                    case "F": values.append(.f(Float(s ?? "") ?? 0))
                    case "D": values.append(.d(Double(s ?? "") ?? 0))
                    default: values.append(s.map { .ref(vm.string($0)) } ?? .null)
                    }
                }
                let r = try vm.invoke(m, values)
                switch JMethod.split(m.desc).1 {
                case "V": result = nil
                case "Z": result = r.bool ? "true" : "false"
                case "I", "S", "B", "C": result = String(r.int)
                case "J": result = String(r.long)
                case "F", "D": result = String(r.float)
                default: result = try r.obj.map { try vm.toJavaString($0) }
                }
            } catch { host.crash(error, during: "JavascriptInterface.\(method)") }
        }
        completionHandler(result)
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "apkConsole", let body = message.body as? [String: Any], let chrome else { return }
        let text = body["message"] as? String ?? "", level = body["level"] as? String ?? "log"
        dispatch("onConsoleMessage") { vm, _ in
            let cm = try vm.new("Landroid/webkit/ConsoleMessage;")
            if let p = cm.peer as? WebViews.Bag {
                p.props["message"] = .ref(vm.string(text)); p.props["level"] = .i(["log": 0, "info": 0, "debug": 4, "warn": 1, "error": 3][level] ?? 0)
            }
            _ = try vm.callVirtual(chrome, "onConsoleMessage", "(Landroid/webkit/ConsoleMessage;)Z", [.ref(cm)])
        }
    }

    // MARK: navigation callbacks
    func request(_ vm: VM, _ url: String, method: String = "GET", main: Bool = true, gesture: Bool = false) throws -> JObject {
        let r = try vm.new("Lapknative/WebResourceRequest;")
        if let p = r.peer as? WebViews.Bag {
            p.props["url"] = try vm.callStatic(try vm.cls("Landroid/net/Uri;"), "parse", "(Ljava/lang/String;)Landroid/net/Uri;", [vm.jstr(url)])
            p.props["method"] = .ref(vm.string(method)); p.props["main"] = .z(main); p.props["gesture"] = .z(gesture)
        }
        return r
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = AWeb.toAndroid(action.request.url?.absoluteString ?? "")
        let main = action.targetFrame?.isMainFrame ?? true
        if programmatic > 0 && main { programmatic -= 1; decisionHandler(.allow); return }
        guard let client, main, !url.hasPrefix("about:"), let host, let vm = host.vm, let o = obj else { decisionHandler(.allow); return }
        var take = false
        vm.threads.locked {
            do {
                let req = try request(vm, url, method: action.request.httpMethod ?? "GET", main: true, gesture: action.navigationType == .linkActivated)
                take = try vm.callVirtual(client, "shouldOverrideUrlLoading", "(Landroid/webkit/WebView;Landroid/webkit/WebResourceRequest;)Z", [.ref(o), .ref(req)]).bool
            } catch { host.crash(error, during: "shouldOverrideUrlLoading") }
        }
        decisionHandler(take ? .cancel : .allow)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        let url = AWeb.toAndroid(webView.url?.absoluteString ?? "")
        guard let client else { return }
        dispatch("onPageStarted") { vm, o in
            _ = try vm.callVirtual(client, "onPageStarted", "(Landroid/webkit/WebView;Ljava/lang/String;Landroid/graphics/Bitmap;)V", [.ref(o), vm.jstr(url), .null])
        }
        if let chrome { dispatch("onProgressChanged") { vm, o in _ = try vm.callVirtual(chrome, "onProgressChanged", "(Landroid/webkit/WebView;I)V", [.ref(o), .i(10)]) } }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let url = AWeb.toAndroid(webView.url?.absoluteString ?? ""), title = webView.title ?? ""
        if let chrome {
            dispatch("onProgressChanged") { vm, o in _ = try vm.callVirtual(chrome, "onProgressChanged", "(Landroid/webkit/WebView;I)V", [.ref(o), .i(100)]) }
            dispatch("onReceivedTitle") { vm, o in _ = try vm.callVirtual(chrome, "onReceivedTitle", "(Landroid/webkit/WebView;Ljava/lang/String;)V", [.ref(o), vm.jstr(title)]) }
        }
        guard let client else { return }
        dispatch("onPageFinished") { vm, o in
            _ = try vm.callVirtual(client, "onPageFinished", "(Landroid/webkit/WebView;Ljava/lang/String;)V", [.ref(o), vm.jstr(url)])
        }
    }
    func failed(_ webView: WKWebView, _ error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled || e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        let url = AWeb.toAndroid((e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? webView.url?.absoluteString ?? "")
        let code: Int32 = [NSURLErrorCannotFindHost: -2, NSURLErrorTimedOut: -8, NSURLErrorCannotConnectToHost: -6,
                           NSURLErrorNotConnectedToInternet: -2, NSURLErrorSecureConnectionFailed: -11, NSURLErrorBadURL: -12][e.code] ?? -1
        guard let client else { return }
        dispatch("onReceivedError") { vm, o in
            let req = try self.request(vm, url)
            let err = try vm.new("Lapknative/WebResourceError;")
            if let p = err.peer as? WebViews.Bag { p.props["code"] = .i(code); p.props["description"] = .ref(vm.string(e.localizedDescription)) }
            _ = try vm.callVirtual(client, "onReceivedError", "(Landroid/webkit/WebView;Landroid/webkit/WebResourceRequest;Landroid/webkit/WebResourceError;)V", [.ref(o), .ref(req), .ref(err)])
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(webView, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(webView, error) }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

/// WKUserContentController keeps its handlers strongly: this breaks the cycle with the view.
/// Serves apk-asset://asset/<path> (assets/) and apk-asset://res/<path> (res/) from the running APK.
final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var owner: AWeb?
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let vm = owner?.host?.vm else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        let path = (url.host == "res" ? "res" : "assets") + (url.path.removingPercentEncoding ?? url.path)
        guard let bytes = (try? vm.apk.archive.read(path)) ?? nil else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist,
                                          userInfo: [NSURLErrorFailingURLStringErrorKey: url.absoluteString]))
            return
        }
        let ext = (path as NSString).pathExtension
        let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": mime, "Content-Length": String(bytes.count), "Access-Control-Allow-Origin": "*"])!
        task.didReceive(resp)
        task.didReceive(Data(bytes))
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) { target?.userContentController(ucc, didReceive: message) }
}

enum WebViews {
    static let W = "Landroid/webkit/WebView;", S = "Ljava/lang/String;", VC = "Landroid/webkit/ValueCallback;"
    final class Bag: PropBag { var props: [String: Value] = [:] }

    static func register(_ fw: Framework) {
        WebViews.mimeTypes(fw)
        func web(_ v: Value) -> AWeb? { v.obj?.peer as? AWeb }
        fw.interface(VC, "onReceiveValue(Ljava/lang/Object;)V")
        fw.define(W, "Landroid/view/ViewGroup;") { d in
            d.peer = { AWeb() }
            d.statics = [("SCHEME_TEL", S), ("SCHEME_MAILTO", S), ("SCHEME_GEO", S)]
            d.staticInit = { vm, c in c.staticRefs[0] = vm.string("tel:"); c.staticRefs[1] = vm.string("mailto:"); c.staticRefs[2] = vm.string("geo:0,0?q=") }
            d.s("setWebContentsDebuggingEnabled(Z)V") { _, _ in .void }
            d.s("getCurrentWebViewPackage()Landroid/content/pm/PackageInfo;") { _, _ in .null }
            d.s("setDataDirectorySuffix(\(S))V") { _, _ in .void }
            d.m("getSettings()Landroid/webkit/WebSettings;") { vm, a in
                guard let w = web(a[0]) else { return .null }
                if let s = w.settings { return .ref(s) }
                let s = try vm.new("Landroid/webkit/WebSettings;"); w.settings = s
                (s.peer as? Bag)?.props["javaScriptEnabled"] = .z(false)
                (s.peer as? Bag)?.props["owner"] = a[0]
                return .ref(s)
            }
            d.m("setWebViewClient(Landroid/webkit/WebViewClient;)V") { _, a in web(a[0])?.client = a[1].obj; return .void }
            d.m("getWebViewClient()Landroid/webkit/WebViewClient;") { _, a in .ref(web(a[0])?.client) }
            d.m("setWebChromeClient(Landroid/webkit/WebChromeClient;)V") { _, a in web(a[0])?.chrome = a[1].obj; return .void }
            d.m("getWebChromeClient()Landroid/webkit/WebChromeClient;") { _, a in .ref(web(a[0])?.chrome) }
            func load(_ w: AWeb?, _ body: (WKWebView) -> Void) { guard let w else { return }; w.programmatic += 1; body(w.web) }
            d.m("loadUrl(\(S))V") { vm, a in
                let s = vm.str(a[1]) ?? ""
                if s.hasPrefix("javascript:") { web(a[0])?.web.evaluateJavaScript(String(s.dropFirst(11).removingPercentEncoding ?? "")); return .void }
                if let u = URL(string: AWeb.toWeb(s)) { load(web(a[0])) { $0.load(URLRequest(url: u)) } }
                return .void
            }
            d.m("loadUrl(\(S)Ljava/util/Map;)V") { vm, a in
                guard let u = URL(string: AWeb.toWeb(vm.str(a[1]) ?? "")) else { return .void }
                var r = URLRequest(url: u)
                if let map = a[2].obj, let keys = try vm.callVirtual(map, "keySet", "()Ljava/util/Set;").obj,
                   let arr = try vm.callVirtual(keys, "toArray", "()[Ljava/lang/Object;").obj as? JArray {
                    for k in arr.refs.compactMap({ $0 }) {
                        let v = try vm.callVirtual(map, "get", "(Ljava/lang/Object;)Ljava/lang/Object;", [.ref(k)])
                        if let ks = try? vm.toJavaString(k), let vs = try v.obj.map({ try vm.toJavaString($0) }) { r.setValue(vs, forHTTPHeaderField: ks) }
                    }
                }
                load(web(a[0])) { $0.load(r) }
                return .void
            }
            d.m("postUrl(\(S)[B)V") { vm, a in
                guard let u = URL(string: vm.str(a[1]) ?? "") else { return .void }
                var r = URLRequest(url: u); r.httpMethod = "POST"
                r.httpBody = Data(((a[2].obj as? JArray)?.prims ?? []).map { UInt8(truncatingIfNeeded: $0) })
                r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                load(web(a[0])) { $0.load(r) }
                return .void
            }
            func html(_ data: String, _ mime: String?, _ enc: String?) -> String {
                enc?.lowercased() == "base64" ? String(data: Data(base64Encoded: data) ?? Data(), encoding: .utf8) ?? "" : (data.removingPercentEncoding ?? data)
            }
            d.m("loadData(\(S)\(S)\(S))V") { vm, a in
                let h = html(vm.str(a[1]) ?? "", vm.str(a[2]), vm.str(a[3]))
                load(web(a[0])) { $0.loadHTMLString(h, baseURL: URL(string: "about:blank")) }
                return .void
            }
            d.m("loadDataWithBaseURL(\(S)\(S)\(S)\(S)\(S))V") { vm, a in
                let base = vm.str(a[1]).flatMap { URL(string: AWeb.toWeb($0)) }, data = vm.str(a[2]) ?? ""
                let h = vm.str(a[4])?.lowercased() == "base64" ? html(data, nil, "base64") : data
                load(web(a[0])) { $0.loadHTMLString(h, baseURL: base) }
                return .void
            }
            d.m("reload()V") { _, a in load(web(a[0])) { $0.reload() }; return .void }
            d.m("stopLoading()V") { _, a in web(a[0])?.web.stopLoading(); return .void }
            d.m("canGoBack()Z") { _, a in .z(web(a[0])?.web.canGoBack ?? false) }
            d.m("canGoForward()Z") { _, a in .z(web(a[0])?.web.canGoForward ?? false) }
            d.m("goBack()V") { _, a in load(web(a[0])) { $0.goBack() }; return .void }
            d.m("goForward()V") { _, a in load(web(a[0])) { $0.goForward() }; return .void }
            d.m("canGoBackOrForward(I)Z") { _, a in
                guard let w = web(a[0])?.web else { return .z(false) }
                let n = Int(a[1].int); return .z(n < 0 ? w.backForwardList.backList.count >= -n : w.backForwardList.forwardList.count >= n)
            }
            d.m("goBackOrForward(I)V") { _, a in
                guard let w = web(a[0]) else { return .void }
                let n = Int(a[1].int)
                if let item = n < 0 ? w.web.backForwardList.item(at: n) : w.web.backForwardList.item(at: n) { load(w) { $0.go(to: item) } }
                return .void
            }
            d.m("getUrl()\(S)") { vm, a in web(a[0])?.web.url.map { vm.jstr(AWeb.toAndroid($0.absoluteString)) } ?? .null }
            d.m("getOriginalUrl()\(S)") { vm, a in web(a[0])?.web.url.map { vm.jstr(AWeb.toAndroid($0.absoluteString)) } ?? .null }
            d.m("getTitle()\(S)") { vm, a in web(a[0])?.web.title.map { vm.jstr($0) } ?? .null }
            d.m("getProgress()I") { _, a in .i(Int32((web(a[0])?.web.estimatedProgress ?? 0) * 100)) }
            d.m("evaluateJavascript(\(S)\(VC))V") { vm, a in
                guard let w = web(a[0]) else { return .void }
                let cb = a[2].obj, script = vm.str(a[1]) ?? ""
                w.web.evaluateJavaScript(script) { result, _ in
                    guard let cb else { return }
                    // the callback gets the result as JSON, as Chromium gives it
                    let json: String
                    if let r = result, JSONSerialization.isValidJSONObject([r]), let d = try? JSONSerialization.data(withJSONObject: [r]),
                       let s = String(data: d, encoding: .utf8) { json = String(s.dropFirst().dropLast()) } else { json = "null" }
                    w.dispatch("ValueCallback") { vm, _ in _ = try vm.callVirtual(cb, "onReceiveValue", "(Ljava/lang/Object;)V", [vm.jstr(json)]) }
                }
                return .void
            }
            d.m("addJavascriptInterface(Ljava/lang/Object;\(S))V") { vm, a in
                guard let w = web(a[0]), let o = a[1].obj, let n = vm.str(a[2]) else { return .void }
                w.interfaces[n] = o; w.installInterfaces(vm); return .void
            }
            d.m("removeJavascriptInterface(\(S))V") { vm, a in
                guard let w = web(a[0]), let n = vm.str(a[1]) else { return .void }
                w.interfaces[n] = nil; w.installInterfaces(vm); return .void
            }
            d.m("setHttpAuthUsernamePassword(\(S)\(S)\(S)\(S))V") { vm, a in
                web(a[0])?.auth["\(vm.str(a[1]) ?? "")|\(vm.str(a[2]) ?? "")"] = [vm.str(a[3]) ?? "", vm.str(a[4]) ?? ""]
                WebViews.authCount += 1
                return .void
            }
            d.m("getHttpAuthUsernamePassword(\(S)\(S))[\(S)") { vm, a in
                guard let pair = web(a[0])?.auth["\(vm.str(a[1]) ?? "")|\(vm.str(a[2]) ?? "")"] else { return .null }
                let arr = try vm.newArray("[\(S)", 2); arr.refs[0] = vm.string(pair[0]); arr.refs[1] = vm.string(pair[1]); return .ref(arr)
            }
            d.noop("onPause()V", "onResume()V", "pauseTimers()V", "resumeTimers()V", "destroy()V", "clearCache(Z)V", "clearHistory()V",
                   "clearFormData()V", "clearSslPreferences()V", "setInitialScale(I)V", "setNetworkAvailable(Z)V", "setDownloadListener(Landroid/webkit/DownloadListener;)V",
                   "setFindListener(Landroid/webkit/WebView$FindListener;)V", "requestFocusNodeHref(Landroid/os/Message;)V", "freeMemory()V")
        }
        // WebSettings: a property bag; JavaScript and the user agent reach the WKWebView
        fw.define("Landroid/webkit/WebSettings;") { d in
            d.peer = { Bag() }
            func owner(_ v: Value) -> AWeb? { (v.obj?.peer as? Bag)?.props["owner"]?.obj?.peer as? AWeb }
            d.m("setJavaScriptEnabled(Z)V") { _, a in
                (a[0].obj?.peer as? Bag)?.props["javaScriptEnabled"] = a[1]
                owner(a[0])?.web.configuration.defaultWebpagePreferences.allowsContentJavaScript = a[1].bool
                return .void
            }
            d.m("getJavaScriptEnabled()Z") { _, a in .z((a[0].obj?.peer as? Bag)?.props["javaScriptEnabled"]?.bool ?? false) }
            d.m("setUserAgentString(\(S))V") { vm, a in
                (a[0].obj?.peer as? Bag)?.props["userAgentString"] = a[1]; owner(a[0])?.web.customUserAgent = vm.str(a[1]); return .void
            }
            d.m("getUserAgentString()\(S)") { vm, a in
                (a[0].obj?.peer as? Bag)?.props["userAgentString"] ?? vm.jstr("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/120.0 Mobile Safari/537.36")
            }
            d.s("getDefaultUserAgent(Landroid/content/Context;)\(S)") { vm, _ in vm.jstr("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/120.0 Mobile Safari/537.36") }
        }
        AndroidViewExtras.lenientClasses.insert("Landroid/webkit/WebSettings;")
        for (name, sup) in [("Landroid/webkit/WebViewClient;", "Ljava/lang/Object;"), ("Landroid/webkit/WebChromeClient;", "Ljava/lang/Object;")] {
            fw.define(name, sup) { d in
                d.m("<init>()V") { _, _ in .void }
                if name.contains("ViewClient") {
                    d.m("shouldOverrideUrlLoading(\(W)\(S))Z") { _, _ in .z(false) }
                    d.m("shouldOverrideUrlLoading(\(W)Landroid/webkit/WebResourceRequest;)Z") { vm, a in
                        guard let r = a[2].obj, let u = try vm.callVirtual(r, "getUrl", "()Landroid/net/Uri;").obj else { return .z(false) }
                        let s = try vm.callVirtual(u, "toString", "()\(S)")
                        return try vm.callVirtual(a[0].obj!, "shouldOverrideUrlLoading", "(\(W)\(S))Z", [a[1], s])
                    }
                    d.m("shouldInterceptRequest(\(W)Landroid/webkit/WebResourceRequest;)Landroid/webkit/WebResourceResponse;") { _, _ in .null }
                    d.m("shouldInterceptRequest(\(W)\(S))Landroid/webkit/WebResourceResponse;") { _, _ in .null }
                    d.noop("onPageStarted(\(W)\(S)Landroid/graphics/Bitmap;)V", "onPageFinished(\(W)\(S))V", "onLoadResource(\(W)\(S))V",
                           "onReceivedError(\(W)Landroid/webkit/WebResourceRequest;Landroid/webkit/WebResourceError;)V",
                           "onReceivedError(\(W)I\(S)\(S))V", "doUpdateVisitedHistory(\(W)\(S)Z)V", "onPageCommitVisible(\(W)\(S))V",
                           "onReceivedHttpError(\(W)Landroid/webkit/WebResourceRequest;Landroid/webkit/WebResourceResponse;)V")
                } else {
                    d.m("onConsoleMessage(Landroid/webkit/ConsoleMessage;)Z") { _, _ in .z(false) }
                    d.m("onJsAlert(\(W)\(S)\(S)Landroid/webkit/JsResult;)Z") { _, _ in .z(false) }
                    d.noop("onProgressChanged(\(W)I)V", "onReceivedTitle(\(W)\(S))V", "onReceivedIcon(\(W)Landroid/graphics/Bitmap;)V",
                           "onCloseWindow(\(W))V", "onPermissionRequest(Landroid/webkit/PermissionRequest;)V")
                }
            }
            AndroidViewExtras.lenientClasses.insert(name)
        }
        fw.interface("Landroid/webkit/WebResourceRequest;", "getUrl()Landroid/net/Uri;", "getMethod()\(S)", "isForMainFrame()Z", "hasGesture()Z",
                     "isRedirect()Z", "getRequestHeaders()Ljava/util/Map;")
        fw.define("Lapknative/WebResourceRequest;", interfaces: ["Landroid/webkit/WebResourceRequest;"]) { d in
            d.peer = { Bag() }
            func p(_ v: Value) -> [String: Value] { (v.obj?.peer as? Bag)?.props ?? [:] }
            d.m("getUrl()Landroid/net/Uri;") { _, a in p(a[0])["url"] ?? .null }
            d.m("getMethod()\(S)") { _, a in p(a[0])["method"] ?? .null }
            d.m("isForMainFrame()Z") { _, a in p(a[0])["main"] ?? .z(true) }
            d.m("hasGesture()Z") { _, a in p(a[0])["gesture"] ?? .z(false) }
            d.m("isRedirect()Z") { _, _ in .z(false) }
            d.m("getRequestHeaders()Ljava/util/Map;") { vm, _ in .ref(try vm.new("Ljava/util/HashMap;").also { _ = try vm.callVirtual($0, "<init>", "()V") }) }
            d.m("toString()\(S)") { vm, a in try p(a[0])["url"]?.obj.map { try vm.callVirtual($0, "toString", "()\(S)") } ?? .null }
        }
        fw.define("Landroid/webkit/WebResourceError;") { _ in }
        fw.define("Lapknative/WebResourceError;", "Landroid/webkit/WebResourceError;") { d in
            d.peer = { Bag() }
            d.m("getErrorCode()I") { _, a in (a[0].obj?.peer as? Bag)?.props["code"] ?? .i(-1) }
            d.m("getDescription()Ljava/lang/CharSequence;") { _, a in (a[0].obj?.peer as? Bag)?.props["description"] ?? .null }
        }
        fw.define("Landroid/webkit/ConsoleMessage;") { d in
            d.peer = { Bag() }
            d.m("message()\(S)") { _, a in (a[0].obj?.peer as? Bag)?.props["message"] ?? .null }
            d.m("lineNumber()I") { _, _ in .i(0) }
            d.m("sourceId()\(S)") { vm, _ in vm.jstr("") }
            d.m("messageLevel()Landroid/webkit/ConsoleMessage$MessageLevel;") { vm, a in
                let c = try vm.cls("Landroid/webkit/ConsoleMessage$MessageLevel;"); try vm.ensureInit(c)
                let all = try vm.callStatic(c, "values", "()[Landroid/webkit/ConsoleMessage$MessageLevel;").obj as? JArray
                return .ref(all?.refs[Int((a[0].obj?.peer as? Bag)?.props["level"]?.int ?? 0)])
            }
        }
        fw.enumeration("Landroid/webkit/ConsoleMessage$MessageLevel;", ["TIP", "LOG", "WARNING", "ERROR", "DEBUG"])
        // WebResourceResponse (shouldInterceptRequest answers): kept as given
        fw.define("Landroid/webkit/WebResourceResponse;") { d in
            d.peer = { Bag() }
            d.m("<init>(\(S)\(S)Ljava/io/InputStream;)V") { _, a in
                let p = a[0].obj?.peer as? Bag; p?.props["mime"] = a[1]; p?.props["encoding"] = a[2]; p?.props["data"] = a[3]; return .void
            }
            d.m("<init>(\(S)\(S)I\(S)Ljava/util/Map;Ljava/io/InputStream;)V") { _, a in
                let p = a[0].obj?.peer as? Bag; p?.props["mime"] = a[1]; p?.props["encoding"] = a[2]; p?.props["status"] = a[3]; p?.props["data"] = a[6]; return .void
            }
        }
        AndroidViewExtras.lenientClasses.insert("Landroid/webkit/WebResourceResponse;")
        // CookieManager: WKWebView keeps its own cookies; the app's calls are accepted
        fw.define("Landroid/webkit/CookieManager;") { d in
            d.peer = { Bag() }
            d.s("getInstance()Landroid/webkit/CookieManager;") { vm, _ in
                if let o = vm.singletons["cookieManager"] { return .ref(o) }
                let o = try vm.new("Landroid/webkit/CookieManager;"); vm.singletons["cookieManager"] = o; return .ref(o)
            }
            d.m("getCookie(\(S))\(S)") { _, _ in .null }
            d.m("acceptCookie()Z") { _, _ in .z(true) }
            d.m("hasCookies()Z") { _, _ in .z(false) }
            d.s("allowFileSchemeCookies()Z") { _, _ in .z(false) }
            d.s("setAcceptFileSchemeCookies(Z)V") { _, _ in .void }
        }
        AndroidViewExtras.lenientClasses.insert("Landroid/webkit/CookieManager;")
    }
    static var authCount = 0
}

private extension JObject {
    func also(_ f: (JObject) throws -> Void) rethrows -> JObject { try f(self); return self }

}

extension WebViews {
    /// android.webkit.MimeTypeMap over UTType.
    static func mimeTypes(_ fw: Framework) {
        let M = "Landroid/webkit/MimeTypeMap;", S = "Ljava/lang/String;"
        fw.define(M, "Ljava/lang/Object;") { d in
            d.s("getSingleton()\(M)") { vm, _ in
                if let o = vm.singletons["mimetypemap"] { return .ref(o) }
                let o = try vm.new(M); vm.singletons["mimetypemap"] = o; return .ref(o)
            }
            d.s("getFileExtensionFromUrl(\(S))\(S)") { vm, a in
                var u = vm.str(a[0]) ?? ""
                if let i = u.firstIndex(where: { $0 == "#" || $0 == "?" }) { u = String(u[..<i]) }
                let name = u.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
                guard let dot = name.lastIndex(of: ".") else { return vm.jstr("") }
                return vm.jstr(String(name[name.index(after: dot)...]))
            }
            func mime(_ ext: String) -> String? {
                switch ext.lowercased() {
                case "apk": return "application/vnd.android.package-archive"
                case "json": return "application/json"
                default: return UTType(filenameExtension: ext.lowercased())?.preferredMIMEType
                }
            }
            d.m("getMimeTypeFromExtension(\(S))\(S)") { vm, a in vm.jstr(vm.str(a[1]).flatMap(mime)) }
            d.m("hasExtension(\(S))Z") { vm, a in .z(vm.str(a[1]).flatMap(mime) != nil) }
            d.m("getExtensionFromMimeType(\(S))\(S)") { vm, a in
                vm.jstr(vm.str(a[1]).flatMap { UTType(mimeType: $0)?.preferredFilenameExtension })
            }
            d.m("hasMimeType(\(S))Z") { vm, a in .z(vm.str(a[1]).flatMap { UTType(mimeType: $0) } != nil) }
        }
    }
}
