import SwiftUI
import WebKit

struct HTMLMailView: View {
    let content: HTMLMail
    @ViewState private var showImages = false
    @ViewState private var height = 80.0
    @ViewState private var failed = false
    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            if content.hasRemoteImages && !failed {
                Button(showImages ? "Nascondi immagini esterne" : "Mostra immagini") { showImages.toggle() }
            }
            if failed {
                Text(verbatim:content.text).textSelection(.enabled)
                Button("Riprova in HTML") { failed = false }
            } else {
                MailWebView(document:content.document(showImages:showImages),height:$height,onFailure:{ failed = true })
                    .frame(height:max(32,height))
            }
        }
    }
}

private struct MailWebView: NSViewRepresentable {
    let document: String
    @Binding var height: Double
    var onFailure: () -> Void

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loaded: String?
        var onFailure: () -> Void = {}
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure() }
        }
        var reportHeight: (Double) -> Void = { _ in }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let number = message.body as? NSNumber, message.frameInfo.isMainFrame { reportHeight(ceil(number.doubleValue)) }
        }
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, HTMLMail.webURL(url.absoluteString) != nil {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(action.navigationType == .other && action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let controller = config.userContentController
        controller.add(context.coordinator, contentWorld:.defaultClient, name:"mailHeight")
        let resize = "const size=()=>window.webkit.messageHandlers.mailHeight.postMessage(document.body.getBoundingClientRect().height); new ResizeObserver(size).observe(document.body); size();"
        controller.addUserScript(WKUserScript(source:resize,injectionTime:.atDocumentEnd,forMainFrameOnly:true,in:.defaultClient))
        let view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = context.coordinator
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onFailure = onFailure
        context.coordinator.reportHeight = { if height != $0 { height = $0 } }
        if context.coordinator.loaded != document {
            context.coordinator.loaded = document
            view.loadHTMLString(document,baseURL:nil)
        }
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName:"mailHeight",contentWorld:.defaultClient)
    }
}
