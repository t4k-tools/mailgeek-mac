import Foundation
import libxml2.HTMLparser

// Rebuild the document from text and a small set of mail formatting elements.
// The original markup, attributes and stylesheet URLs never enter the web view.
struct HTMLMail {
    private static let formatting: Set<String> = ["p","div","span","section","article","blockquote","pre","code","strong","b","i","em","u","s","small","sup","sub","h1","h2","h3","h4","h5","h6","ul","ol","li","table","thead","tbody","tfoot","tr","td","th","caption","dl","dt","dd","br","hr"]
    private static let omit: Set<String> = ["head","script","style","iframe","frame","object","embed","svg","math","link","meta","base","template","noscript","audio","video","input","button","textarea","select"]
    private static let blocks: Set<String> = ["p","div","section","article","blockquote","pre","h1","h2","h3","h4","h5","h6","li","tr","br","hr","dt","dd"]
    private static let linkDetector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    private(set) var hasRemoteImages = false
    private(set) var text = ""
    private var markup = ""

    static func webURL(_ s: String) -> URL? {
        guard let url = URL(string:s), let scheme = url.scheme?.lowercased(),
              ["https","http"].contains(scheme), url.host?.isEmpty == false else { return nil }
        return url
    }
    private static func webLinks(in text: String) -> [(Range<String.Index>, URL)] {
        guard text.contains("://"), let linkDetector else { return [] }
        return linkDetector.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard let range = Range(match.range,in:text), let url = webURL(String(text[range])) else { return nil }
            return (range,url)
        }
    }
    static func linkedText(_ text: String) -> AttributedString? {
        let links = webLinks(in:text)
        guard !links.isEmpty else { return nil }
        var result = AttributedString(), cursor = text.startIndex
        for (range,url) in links {
            result += AttributedString(String(text[cursor..<range.lowerBound]))
            var link = AttributedString(String(text[range]))
            link.link = url
            result += link
            cursor = range.upperBound
        }
        return result + AttributedString(String(text[cursor...]))
    }
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
            .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
    }
    init?(_ source: String, inline: [String:String] = [:]) {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue
        guard let size = Int32(exactly:source.utf8.count),
              let doc = htmlReadMemory(source,size,nil,"UTF-8",Int32(options)) else { return nil }
        defer { xmlFreeDoc(doc) }
        guard let root = xmlDocGetRootElement(doc) else { return nil }
        append(root, inline:inline)
        text = text.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    init(plainText: String) {
        text = plainText
        markup = "<div class=\"mail-plain\">"
        var cursor = plainText.startIndex
        for (range,url) in Self.webLinks(in:plainText) {
            markup += Self.escaped(String(plainText[cursor..<range.lowerBound]))
            markup += "<a rel=\"noreferrer noopener\" href=\"\(Self.escaped(url.absoluteString))\">\(Self.escaped(String(plainText[range])))</a>"
            cursor = range.upperBound
        }
        markup += Self.escaped(String(plainText[cursor...])) + "</div>"
    }
    init?(sections: [HTMLMail]) {
        guard let first = sections.first else { return nil }
        if sections.count == 1 { self = first; return }
        hasRemoteImages = sections.contains(where: \.hasRemoteImages)
        text = sections.map(\.text).joined(separator: "\n")
        markup = sections.map { "<section>\($0.markup)</section>" }.joined(separator: "\n")
    }
    private mutating func append(_ node: xmlNodePtr, inline: [String:String]) {
        if node.pointee.type == XML_TEXT_NODE, let bytes = node.pointee.content {
            let value = String(cString:bytes)
            markup += Self.escaped(value); text += value
            return
        }
        guard node.pointee.type == XML_ELEMENT_NODE, let name = node.pointee.name else { return }
        let tag = String(cString:name).lowercased()
        if Self.omit.contains(tag) { return }
        func attr(_ key: String) -> String {
            guard let value = xmlGetProp(node,key) else { return "" }
            defer { xmlFree(value) }
            return String(cString:value)
        }
        if tag == "img" {
            let src = attr("src"), alt = attr("alt")
            var image: String?
            if src.lowercased().hasPrefix("cid:") {
                let key = String(src.dropFirst(4))
                image = inline[key.removingPercentEncoding ?? key]
            } else if let url = Self.webURL(src) { image = url.absoluteString; hasRemoteImages = true }
            text += alt
            if let image {
                let attribute = image.hasPrefix("data:") ? "src" : "data-external-image"
                markup += "<img referrerpolicy=\"no-referrer\" " + attribute + "=\"" + Self.escaped(image) + "\" alt=\"" + Self.escaped(alt) + "\">"
            } else { markup += Self.escaped(alt) }
            return
        }
        var element: String?
        if tag == "a", let link = Self.webURL(attr("href")) {
            element = tag
            markup += "<a rel=\"noreferrer noopener\" href=\"" + Self.escaped(link.absoluteString) + "\">"
        } else if Self.formatting.contains(tag) {
            element = tag; markup += "<" + tag
            if tag == "td" || tag == "th" {
                for key in ["colspan","rowspan"] {
                    if let span = Int(attr(key)), (2...100).contains(span) { markup += " " + key + "=\"" + String(span) + "\"" }
                }
            }
            if ["left","right","center","justify"].contains(attr("align").lowercased()) {
                markup += " align=\"" + attr("align").lowercased() + "\""
            }
            markup += ">"
        }
        if Self.blocks.contains(tag) && !text.hasSuffix("\n") { text += "\n" }
        var child = node.pointee.children
        while let current = child {
            append(current, inline:inline)
            child = current.pointee.next
        }
        if let element, !["br","hr"].contains(element) { markup += "</" + element + ">" }
        if Self.blocks.contains(tag) { text += "\n" }
        else if tag == "td" || tag == "th" { text += " " }
    }
    func document(showImages: Bool, subject: String? = nil, fields: [(label: String, value: String)] = []) -> String {
        let images = showImages ? "data: https: http:" : "data:"
        let body = showImages ? markup.replacingOccurrences(of:"<img referrerpolicy=\"no-referrer\" data-external-image=",with:"<img referrerpolicy=\"no-referrer\" src=") : markup
        let header = subject.map { subject in
            let rows = fields.map { field in
                "<dt>\(Self.escaped(field.label))</dt><dd>\(Self.escaped(field.value))</dd>"
            }.joined()
            return "<header><h1>\(Self.escaped(subject))</h1><dl>\(rows)</dl></header>"
        } ?? ""
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(images); style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"><meta name="referrer" content="no-referrer"><meta http-equiv="x-dns-prefetch-control" content="off"><style>
        :root{color-scheme:light dark}body{display:flow-root;margin:0;font:14px -apple-system,sans-serif;overflow-wrap:anywhere}img,table{max-width:100%}img{height:auto}table{border-collapse:collapse}td,th{padding:.25em}pre{white-space:pre-wrap}blockquote{margin-left:1em;padding-left:1em;border-left:2px solid GrayText}
        header{padding:18px;border-bottom:1px solid GrayText}header h1{font-size:22px;margin:0 0 8px}header dl{margin:0;display:grid;grid-template-columns:38px minmax(0,1fr);gap:6px}header dt{color:GrayText}header dd{margin:0}main{padding:18px}.mail-plain{white-space:pre-wrap}section+section{margin-top:1em}
        </style></head><body>\(header)<main>\(body)</main></body></html>
        """
    }
}
