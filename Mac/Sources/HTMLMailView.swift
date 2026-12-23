import SwiftUI
import WebKit

struct MailMessageView: View {
    let mail: Letter
    let subject: String
    let text: String
    var formatted: HTMLMail?
    var linkedText: AttributedString?
    var source = false
    @ViewState private var showImages = false
    @ViewState private var failed = false

    private var fields: [(label: String, value: String)] {
        [("Da",mail["from"]),("A",mail["to"]),("Cc",mail["cc"]),("Ccn",mail["bcc"]),("Data",mail["date"])].filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let formatted, !source, !failed {
                if formatted.hasRemoteImages {
                    Button(showImages ? "Nascondi immagini esterne" : "Mostra immagini") { showImages.toggle() }
                        .padding(.horizontal, 18).padding(.vertical, 8)
                    Divider()
                }
                // The web view fills the reader and scrolls the complete HTML document.
                MailWebView(document: formatted.document(showImages: showImages, subject: subject, fields: fields)) {
                    failed = true
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(subject).font(.title2.bold())
                            ForEach(fields.indices, id: \.self) { i in
                                let field = fields[i]
                                HStack(alignment: .top) {
                                    Text(field.label).foregroundStyle(.secondary).frame(width: 38, alignment: .leading)
                                    Text(field.value)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                        Divider()
                        (source ? Text(verbatim:text) : linkedText.map(Text.init) ?? Text(verbatim:formatted?.text ?? text))
                            .font(source ? .system(.body, design: .monospaced) : .body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                        if failed && !source {
                            Button("Riprova in HTML") { failed = false }.padding(.horizontal, 18).padding(.bottom)
                        }
                    }.textSelection(.enabled)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MailWebView: NSViewRepresentable {
    let document: String
    var onFailure: () -> Void

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?
        var onFailure: () -> Void = {}
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure() }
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
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onFailure = onFailure
        if context.coordinator.loaded != document {
            context.coordinator.loaded = document
            view.loadHTMLString(document, baseURL: nil)
        }
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.stopLoading()
    }
}
