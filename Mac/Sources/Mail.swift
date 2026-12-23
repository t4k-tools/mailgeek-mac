import Foundation
import CoreFoundation

struct MailError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func legacyText(_ data: Data, charset: String = "") -> String {
    if !charset.isEmpty {
        let cs = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if cs != kCFStringEncodingInvalidId,
           let s = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(cs))) { return s }
    }
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
}

func quotedPrintable(_ data: Data) -> Data {
    let bytes = Array(data)
    var output = Data(), i = 0
    func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: return b - 48
        case 65...70: return b - 55
        case 97...102: return b - 87
        default: return nil
        }
    }
    while i < bytes.count {
        if bytes[i] == 61, i + 1 < bytes.count {
            if bytes[i+1] == 10 { i += 2; continue }
            if i+2 < bytes.count {
                if bytes[i+1] == 13 && bytes[i+2] == 10 { i += 3; continue }
                if let a = hex(bytes[i+1]), let b = hex(bytes[i+2]) { output.append(a*16+b); i += 3; continue }
            }
        }
        output.append(bytes[i]); i += 1
    }
    return output
}

private let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?]*)\?="#)
private let cidReference = try! NSRegularExpression(pattern: #"cid:([^"'\s<>)]+)"#, options: [.caseInsensitive])

func decodeHeader(_ s: String) -> String {
    let joined = s.replacingOccurrences(of: #"(?<=\?=)\s+(?==\?)"#, with: "", options: .regularExpression)
    let original = joined as NSString, result = NSMutableString(string: joined)
    // Le parole codificate adiacenti con lo stesso charset si uniscono a livello di byte:
    // alcuni client spezzano un carattere multibyte tra due parole.
    var runs = [(range: NSRange, charset: String, bytes: Data)]()
    for m in encodedWord.matches(in: joined, range: NSRange(location: 0, length: original.length)) {
        let payload = original.substring(with: m.range(at: 3))
        let binary = original.substring(with: m.range(at: 2)).lowercased() == "b"
        guard let bytes = binary ? Data(base64Encoded: payload) : quotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8)) else { continue }
        let charset = original.substring(with: m.range(at: 1)).lowercased()
        if let last = runs.last, last.charset == charset, NSMaxRange(last.range) == m.range.location {
            runs[runs.count - 1].range.length += m.range.length
            runs[runs.count - 1].bytes.append(bytes)
        } else { runs.append((m.range, charset, bytes)) }
    }
    for run in runs.reversed() { result.replaceCharacters(in: run.range, with: legacyText(run.bytes, charset: run.charset)) }
    return result as String
}

private final class LetterMemo {
    private let lock = NSLock()
    private var children: [Letter]?, bytes: Data?, linked: Set<String>?
    func references(_ make: () -> Set<String>) -> Set<String> {
        lock.lock(); let old = linked; lock.unlock()
        if let old { return old }
        let result = make()
        lock.lock(); linked = result; lock.unlock()
        return result
    }
    func parts(_ make: () -> [Letter]) -> [Letter] {
        lock.lock(); let old = children; lock.unlock()
        if let old { return old }
        let result = make()
        lock.lock(); children = result; lock.unlock()
        return result
    }
    func decoded(_ make: () -> Data) -> Data {
        lock.lock(); let old = bytes; lock.unlock()
        if let old { return old }
        let result = make()
        lock.lock(); bytes = result; lock.unlock()
        return result
    }
}

struct Letter {
    private let memo = LetterMemo()
    let headers: [String: String]
    let payload: Data
    init(_ data: Data) {
        let crlf = data.range(of: Data([13,10,13,10])), lf = data.range(of: Data([10,10]))
        guard let split = [crlf, lf].compactMap({$0}).min(by: {$0.lowerBound < $1.lowerBound}) else {
            headers = [:]; payload = data; return
        }
        let block = legacyText(data.subdata(in: data.startIndex..<split.lowerBound))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\n[ \t]+"#, with: " ", options: .regularExpression)
        var fields = [String:String]()
        for line in block.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            if fields[key] == nil { fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        headers = fields; payload = data.subdata(in: split.upperBound..<data.endIndex)
    }
    subscript(_ key: String) -> String { decodeHeader(headers[key] ?? "") }
    func parameter(_ key: String, header: String = "content-type") -> String {
        let type = headers[header] ?? ""
        let escaped = NSRegularExpression.escapedPattern(for:key)
        let re = try! NSRegularExpression(pattern: "(?i);\\s*" + escaped + #"\s*=\s*(?:"((?:\\.|[^"\\])*)"|([^;\s]+))"#)
        let ns = type as NSString
        guard let m = re.firstMatch(in:type,range:NSRange(location:0,length:ns.length)) else { return "" }
        return ns.substring(with:m.range(at:m.range(at:1).location == NSNotFound ? 2 : 1))
            .replacingOccurrences(of:#"\\(.)"#,with:"$1",options:.regularExpression)
    }
    var mediaType: String {
        (headers["content-type"] ?? "text/plain").components(separatedBy:";")[0].lowercased().trimmingCharacters(in:.whitespaces)
    }
    private var fileName: String? {
        for (header,key) in [("content-disposition","filename"),("content-type","name")] {
            if let value = extendedParameter(key,header:header) { return value }
            let plain = parameter(key,header:header)
            if !plain.isEmpty { return decodeHeader(plain) }
        }
        return nil
    }
    // Ricompone i parametri RFC 2231 prima di decodificare i byte nel charset dichiarato.
    private func extendedParameter(_ key: String, header: String) -> String? {
        var pieces = [(String,Bool)]()
        let single = parameter(key+"*",header:header)
        if !single.isEmpty { pieces = [(single,true)] }
        else {
            for n in 0..<32 {
                let encoded = parameter(key+"*"+String(n)+"*",header:header)
                let plain = parameter(key+"*"+String(n),header:header)
                guard !encoded.isEmpty || !plain.isEmpty else { break }
                pieces.append(encoded.isEmpty ? (plain,false) : (encoded,true))
            }
        }
        guard !pieces.isEmpty else { return nil }
        var charset = "", bytes = Data()
        for (index,piece) in pieces.enumerated() {
            var value = piece.0
            if index == 0 && piece.1 {
                let segments = value.split(separator:"'",maxSplits:2,omittingEmptySubsequences:false)
                if segments.count == 3 { charset = String(segments[0]); value = String(segments[2]) }
            }
            let raw = Array(value.utf8)
            var i = 0
            while i < raw.count {
                if piece.1, raw[i] == 37, i+2 < raw.count,
                   let byte = UInt8(String(decoding:raw[(i+1)...(i+2)],as:UTF8.self),radix:16) {
                    bytes.append(byte); i += 3
                } else { bytes.append(raw[i]); i += 1 }
            }
        }
        return decodeHeader(legacyText(bytes,charset:charset))
    }
    private var disposition: String {
        (headers["content-disposition"] ?? "").components(separatedBy:";")[0]
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
    }
    // Una risorsa grafica del corpo HTML non è un allegato da spedire con un inoltro di testo.
    // Fuori da multipart/related lo è soltanto se l'HTML la richiama con cid: altrimenti una
    // foto «inline» con nome file (Apple Mail, iPhone) resterebbe invisibile e non salvabile.
    private func isEmbeddedImage(root: Letter, related: Bool) -> Bool {
        guard mediaType.hasPrefix("image/"), disposition != "attachment" else { return false }
        let id = headers["content-id"]?.trimmingCharacters(in:CharacterSet(charactersIn:"<> \t"))
        if related { return disposition == "inline" || id != nil }
        guard let id, !id.isEmpty else { return false }
        return root.referencedImages.contains(id)
    }
    // Identificativi richiamati con cid: dalle parti HTML del messaggio.
    private var referencedImages: Set<String> {
        memo.references {
            var found = Set<String>()
            collectReferences(0,into:&found)
            return found
        }
    }
    private func collectReferences(_ depth: Int, into found: inout Set<String>) {
        guard depth < 12 else { return }
        if mediaType == "text/html" {
            guard !isFile else { return }
            let source = legacyText(decodedPayload,charset:parameter("charset")) as NSString
            for m in cidReference.matches(in:source as String,range:NSRange(location:0,length:source.length)) {
                let key = source.substring(with:m.range(at:1))
                found.insert(key)
                if let plain = key.removingPercentEncoding { found.insert(plain) }
            }
        } else {
            for part in parts { part.collectReferences(depth + 1,into:&found) }
        }
    }
    private var isFile: Bool {
        (headers["content-disposition"] ?? "").lowercased().hasPrefix("attachment") || fileName != nil
    }
    var mayContainFiles: Bool { containsAttachment() }
    private var decodedPayload: Data {
        memo.decoded {
        switch (headers["content-transfer-encoding"] ?? "").lowercased() {
        case "base64": return Data(base64Encoded:payload,options:.ignoreUnknownCharacters) ?? payload
        case "quoted-printable": return quotedPrintable(payload)
        default: return payload
        }
        }
    }
    private var parts: [Letter] {
        memo.parts {
        let boundary = parameter("boundary")
        guard mediaType.hasPrefix("multipart/"), !boundary.isEmpty else { return [] }
        let marker = Data(("--"+boundary).utf8), close = marker + Data([45,45])
        var result = [Letter](), start: Int?, cursor = payload.startIndex
        while cursor < payload.endIndex {
            let end = payload[cursor...].firstIndex(of:10) ?? payload.endIndex
            var line = payload[cursor..<end]
            while let last = line.last, [9,13,32].contains(last) { line = line.dropLast() }
            let next = end < payload.endIndex ? end+1 : end
            if line == marker || line == close {
                if let start {
                    var stop = cursor
                    if stop > start && payload[stop-1] == 10 { stop -= 1 }
                    if stop > start && payload[stop-1] == 13 { stop -= 1 }
                    result.append(Letter(payload.subdata(in:start..<stop)))
                }
                if line == close { return result }
                start = next
            }
            cursor = next
        }
        if let start { result.append(Letter(payload.subdata(in:start..<payload.endIndex))) }
        return result
        }
    }
    private func isAttachment(root: Letter, related: Bool) -> Bool {
        !isEmbeddedImage(root:root,related:related) &&
            (isFile || (!mediaType.hasPrefix("multipart/") && !mediaType.hasPrefix("text/")))
    }
    func containsAttachment() -> Bool { containsAttachment(0,root:self,related:false) }
    private func containsAttachment(_ depth: Int, root: Letter, related: Bool) -> Bool {
        guard depth < 12 else { return false }
        if isAttachment(root:root,related:related) { return true }
        let inside = mediaType == "multipart/related"
        return parts.contains { $0.containsAttachment(depth + 1,root:root,related:inside) }
    }
    func attachments() -> [MailFile] { attachments(0,root:self,related:false) }
    private func attachments(_ depth: Int, root: Letter, related: Bool) -> [MailFile] {
        guard depth < 12 else { return [] }
        if isAttachment(root:root,related:related) {
            return [MailFile(name:MailFile.safeName(fileName ?? "Allegato"),type:mediaType,bytes:decodedPayload)]
        }
        let inside = mediaType == "multipart/related"
        return parts.flatMap { $0.attachments(depth + 1,root:root,related:inside) }
    }
    private enum BodySection {
        case plain(String)
        case html(String, related: Letter?)
        var isHTML: Bool { if case .html = self { return true }; return false }
    }
    private func bodySections(_ depth: Int, preferHTML: Bool, related: Letter? = nil) -> [BodySection] {
        guard depth < 12, !isFile else { return [] }
        switch mediaType {
        case "text/plain":
            let value = legacyText(decodedPayload,charset:parameter("charset"))
            return [.plain(value.replacingOccurrences(of:"\r\n",with:"\n"))]
        case "text/html":
            return [.html(legacyText(decodedPayload,charset:parameter("charset")),related:related)]
        case "multipart/alternative":
            var fallback = [BodySection]()
            for part in parts.reversed() {
                let sections = part.bodySections(depth+1,preferHTML:preferHTML,related:related)
                guard !sections.isEmpty else { continue }
                if sections.contains(where:\.isHTML) == preferHTML { return sections }
                if fallback.isEmpty { fallback = sections }
            }
            return fallback
        case "multipart/related":
            let start = parameter("start").trimmingCharacters(in:CharacterSet(charactersIn:"<>"))
            let root = parts.first { part in
                !start.isEmpty && part.headers["content-id"]?.trimmingCharacters(in:CharacterSet(charactersIn:"<>")) == start
            } ?? parts.first
            return root?.bodySections(depth+1,preferHTML:preferHTML,related:self) ?? []
        default:
            return parts.flatMap { $0.bodySections(depth+1,preferHTML:preferHTML,related:related) }
        }
    }
    private func inlineImages(_ depth: Int, into images: inout [String:String]) {
        guard depth < 12 else { return }
        if ["image/png","image/jpeg","image/gif","image/webp"].contains(mediaType), let cid = headers["content-id"] {
            images[cid.trimmingCharacters(in:CharacterSet(charactersIn:"<>"))] = "data:" + mediaType + ";base64," + decodedPayload.base64EncodedString()
        } else {
            for part in parts { part.inlineImages(depth + 1, into:&images) }
        }
    }
    var formattedBody: HTMLMail? {
        let sections = bodySections(0,preferHTML:true)
        guard sections.contains(where:\.isHTML) else { return nil }
        // Sanitize each HTML document independently before joining independent parts.
        var messageImages: [String:String]?
        return HTMLMail(sections:sections.compactMap { section in
            switch section {
            case .plain(let text): return HTMLMail(plainText:text)
            case .html(let source, let related):
                var images = [String:String]()
                if source.localizedCaseInsensitiveContains("cid:") {
                    if let related { related.inlineImages(0,into:&images) }
                    else if let messageImages { images = messageImages }
                    else { inlineImages(0,into:&images); messageImages = images }
                }
                return HTMLMail(source,inline:images)
            }
        })
    }
    private func bodyText(_ sections: [BodySection]) -> String? {
        let texts = sections.compactMap { section -> String? in
            switch section {
            case .plain(let text): return text
            case .html(let source, _): return HTMLMail(source)?.text
            }
        }
        return texts.isEmpty ? nil : texts.joined(separator:"\n")
    }
    var searchableBody: String {
        let plain = bodyText(bodySections(0,preferHTML:false))
        let rich = bodyText(bodySections(0,preferHTML:true))
        return [plain,rich == plain ? nil : rich].compactMap { $0 }.joined(separator:"\n")
    }
    var plainBody: String? {
        let sections = bodySections(0,preferHTML:false)
        return sections.contains(where:{ !$0.isHTML }) ? bodyText(sections) : nil
    }
    var body: String { plainBody ?? formattedBody?.text ?? "Questo messaggio non contiene testo leggibile." }
}

// Keep only complete, printable Message-IDs, including their angle brackets.
struct MessageLinks {
    private static let pattern = try! NSRegularExpression(pattern: #"<[^<>@\s]+@[^<>@\s]+>"#)
    static func ids(in value: String) -> [String] {
        let source = value as NSString
        return pattern.matches(in: value, range: NSRange(location: 0, length: source.length)).compactMap {
            let id = source.substring(with: $0.range)
            guard id.utf8.count <= 980, id.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
            return id
        }
    }

    let id: String?
    let ancestors: [String]
    init(_ letter: Letter) {
        id = Self.ids(in: letter.headers["message-id"] ?? "").first
        let references = Self.ids(in: letter.headers["references"] ?? "")
        let parents = Self.ids(in: letter.headers["in-reply-to"] ?? "")
        var seen = Set<String>()
        ancestors = (references + parents).filter { seen.insert($0).inserted }
    }
    var all: [String] { ancestors + [id].compactMap { $0 } }
}

struct MailSignature: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "", text = ""
    var sourcePath: String?

    static func text(from url: URL) throws -> String {
        legacyText(try Data(contentsOf:url)).replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
    }
}

struct MailFile {
    let name: String, type: String, bytes: Data
    static func safeName(_ input: String) -> String {
        let leaf = input.replacingOccurrences(of:"\\",with:"/").components(separatedBy:"/").last ?? ""
        let clean = leaf.components(separatedBy:.controlCharacters).joined().trimmingCharacters(in:.whitespacesAndNewlines)
        return clean.isEmpty || clean.hasPrefix(".") ? "Allegato" : clean
    }
}

struct DraftAttachment: Identifiable, Codable, Equatable {
    var id = UUID()
    let name: String, type: String
}

struct Draft: Identifiable, Codable, Equatable {
    var id = UUID()
    var senderID: UUID?
    var replyReferences: [String]?
    mutating func linkReply(to mail: Letter) {
        let links = MessageLinks(mail)
        if let parent = links.id { replyReferences = links.ancestors.filter { $0 != parent } + [parent] }
    }
    var attachments = [DraftAttachment]()
    var transmitting = false
    var submitted = false
    var copyFolder: String?
    var copyAccount: SentCopyAccount?
    var modified = Date()
    var hasContent: Bool {
        !to.isEmpty || !subject.isEmpty || !body.isEmpty || !quote.isEmpty || !attachments.isEmpty ||
            cc?.isEmpty == false || bcc?.isEmpty == false
    }
    var to = "", subject = "", body = "", quote = "", signature = ""
    // Facoltativi: le bozze salvate dalle versioni precedenti non hanno questi campi.
    var cc: String?
    var bcc: String?
    var signatureBelowQuote = false

    var likelyMissingAttachment: Bool {
        guard attachments.isEmpty, !submitted, !transmitting else { return false }
        let mention = #"\b(?:in allegat[oi]|allego|alleghiamo|si allega(?:no)?|(?:file|document[oi]) allegat[oi]|please find attached|(?:i(?:'ve| have) |we(?:'ve| have) )attached|see (?:the )?attached)\b"#
        let negative = #"\b(?:non (?:ti |vi |le )?(?:allego|alleghiamo|si allega(?:no)?)|(?:non è|non sono) in allegat[oi])\b"#
        return ([subject] + body.components(separatedBy: .newlines)).contains { line in
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix(">") else { return false }
            let authored = line.replacingOccurrences(of: negative, with: "", options: [.regularExpression, .caseInsensitive])
            return authored.range(of: mention, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    mutating func useSignature(of profile: Profile?, from library: [MailSignature]) {
        signature = library.first { $0.id == profile?.signatureID }?.text ?? ""
        signatureBelowQuote = profile?.signatureBelowQuote == true
    }
    var outgoingBody: String {
        let sections = signatureBelowQuote ? [body,quote,signature] : [body,signature,quote]
        return sections.filter { !$0.isEmpty }.joined(separator:"\n\n")
    }
}

// Memorizza soltanto la destinazione originale, mai le credenziali.
struct SentCopyAccount: Codable, Equatable {
    let host: String
    let port: Int
    let user: String
    init(_ profile: Profile) {
        host = profile.popHost.lowercased(); port = profile.popPort; user = profile.popUser
    }
    func matches(_ profile: Profile) -> Bool {
        profile.usesIMAP && self == SentCopyAccount(profile)
    }
}

struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "", address = "", popHost = "", popUser = "", smtpHost = "", smtpUser = ""
    // Nome mostrato ai destinatari nel campo Da. Senza nome parte il solo indirizzo.
    var senderName: String?
    var signatureID: UUID?
    var signatureBelowQuote: Bool?
    var draft: Bool?
    var incomingCheckedAt: Date?
    var smtpCheckedAt: Date?
    var sentMailbox: String?
    // true: nessuna copia degli inviati, la conserva il provider. Senza scelta vale il rilevamento automatico.
    var providerKeepsSent: Bool?
    // Gmail e Outlook salvano da soli la posta spedita via SMTP: una seconda copia sarebbe un doppione.
    var providerSavesSentMail: Bool {
        let hosts = [smtpHost.lowercased(), popHost.lowercased()]
        return ["gmail.com","googlemail.com","office365.com","outlook.com"].contains { domain in
            hosts.contains { $0 == domain || $0.hasSuffix("." + domain) }
        }
    }
    var junkMailbox: String?
    var trashMailbox: String?
    var archiveMailbox: String?
    var smtpConfigured: Bool?
    var hasStoredPasswords: Bool?
    var sessionPasswordsOnly: Bool?
    var legacyID: String?
    var legacyName: String?
    var archiveGroup: String?
    var isDraft: Bool { draft == true }
    var normalizedInput: Self {
        var profile = self
        let lines = name.components(separatedBy:.newlines)
            .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        if let first = lines.first, lines.dropFirst().allSatisfy({ $0 == first }) { profile.name = first }
        else { profile.name = lines.joined(separator:" ") }
        let shown = (senderName ?? "").components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespaces)
        profile.senderName = shown.isEmpty ? nil : String(shown.prefix(120))
        profile.popHost = popHost.trimmingCharacters(in:.whitespacesAndNewlines)
        profile.smtpHost = smtpHost.trimmingCharacters(in:.whitespacesAndNewlines)
        return profile
    }
    var displayName: String {
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        return address.isEmpty ? "Profilo senza nome" : address
    }
    var hasSMTPSettings: Bool {
        validHost(smtpHost) && (1...65535).contains(smtpPort) && (try? mailbox(address)) != nil
            && (!smtpAuth || !smtpUser.isEmpty || !popUser.isEmpty)
    }
    var incomingSettingsIssue: String? {
        let protocolName = usesIMAP ? "IMAP" : "POP3"
        if popHost.isEmpty { return "Ricezione: inserisci il server " + protocolName + "." }
        if !validHost(popHost) { return "Ricezione: inserisci solo il nome del server " + protocolName + ", senza prefisso, porta o spazi." }
        if !(1...65535).contains(popPort) { return "Ricezione: inserisci una porta TLS compresa tra 1 e 65535." }
        if popUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Ricezione: inserisci il nome utente indicato dal provider." }
        return nil
    }
    var hasIncomingSettings: Bool { incomingSettingsIssue == nil }
    var imap: Bool?
    var usesIMAP: Bool { imap == true }
    static var newIMAP: Profile { var p = Profile(); p.imap = true; p.popPort = 993; return p }
    var popPort = 995, smtpPort = 465
    var smtpStartTLS = false
    var smtpAuth = true
    func isFromRenamedINI(of other: Profile) -> Bool {
        guard let legacyID, let otherID = other.legacyID, legacyName == other.legacyName else { return false }
        // The stored key ends in the original INI filename followed by the section.
        let old = URL(fileURLWithPath: legacyID), new = URL(fileURLWithPath: otherID)
        guard old.deletingLastPathComponent() == new.deletingLastPathComponent() else { return false }
        func recognizedSection(_ key: URL) -> Substring? {
            let parts = key.lastPathComponent.lowercased().split(separator: "#", maxSplits: 1)
            guard parts.count == 2, parts[0].hasSuffix(".ini") else { return nil }
            return parts[1]
        }
        // Riconosce il passaggio da un file INI importato al nome corrente nello stesso percorso.
        guard old.lastPathComponent.lowercased().hasPrefix("mailgeek.ini#") ||
              new.lastPathComponent.lowercased().hasPrefix("mailgeek.ini#") else { return false }
        guard let section = recognizedSection(old) else { return false }
        return section == recognizedSection(new)
    }
    static func imported(_ data: Data, source: URL? = nil, signatureID: (String) -> UUID? = { _ in nil }) -> [Profile] {
        var records = [[String:String]](), record: [String:String]?
        for line in legacyText(data).components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("[") {
                if let record { records.append(record) }
                record = s.range(of: #"^\[profile[0-9]+\]$"#, options: [.regularExpression,.caseInsensitive]) == nil ? nil : ["section":s.lowercased()]
            } else if let i = s.firstIndex(of: "="), record != nil {
                let key = s[..<i].lowercased()
                if ["profilename","address","popserver","username","smtpserver","smtpusername","usesmtpauth","popport","smtpport","fullname","usetagfile","tagfile","tagabovebelow","autosavedraftpath"].contains(key) {
                    record?[key] = String(s[s.index(after: i)...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        if let record { records.append(record) }
        return records.compactMap { r in
            var p = Profile()
            p.name = r["profilename"] ?? ""; p.address = r["address"] ?? ""
            p.popHost = r["popserver"] ?? ""; p.popUser = r["username"] ?? ""
            p.smtpHost = r["smtpserver"] ?? ""; p.smtpUser = r["smtpusername"] ?? ""
            p.legacyName = p.name
            if let full = r["fullname"], !full.isEmpty { p.senderName = full }
            if let source, let section = r["section"] {
                p.legacyID = source.standardizedFileURL.resolvingSymlinksInPath().path + "#" + section
            }
            p.archiveGroup = r["autosavedraftpath"]?.replacingOccurrences(of:"\\",with:"/").split(separator:"/").last.map(String.init)
            p.hasStoredPasswords = false
            p.smtpAuth = !["0","FALSE","NO"].contains(r["usesmtpauth"]?.uppercased() ?? "")
            if let port = Int(r["popport"] ?? ""), port != 110 { p.popPort = port }
            if let port = Int(r["smtpport"] ?? "") { p.smtpPort = port == 25 ? 587 : port; p.smtpStartTLS = p.smtpPort == 587 }
            // Senza porta il vecchio programma usava la 25: si propone la stessa conversione.
            else { p.smtpPort = 587; p.smtpStartTLS = true }
            if ["TRUE","1"].contains(r["usetagfile"]?.uppercased() ?? ""), let file = r["tagfile"],
               let id = signatureID(file) {
                p.signatureID = id
                p.signatureBelowQuote = ["FALSE","0"].contains(r["tagabovebelow"]?.uppercased() ?? "")
            }
            p.draft = p.smtpAuth || !p.hasSMTPSettings
            return p.name.isEmpty && p.popHost.isEmpty && p.smtpHost.isEmpty ? nil : p
        }
    }
}

struct Row: Identifiable, Hashable {
    let messageKey: String
    var origin: RemoteMailbox?
    var draftID: UUID?
    var sentAt: Date?
    var id: String {
        guard let origin else { return messageKey }
        return origin.account.uuidString + ":" + Data(origin.name.utf8).base64EncodedString() + ":" + messageKey
    }
    var subject: String, from: String, date: String
    let senderHeader: String
    var hasAttachments: Bool
    var attachmentStatusKnown = true
    var unread: Bool?
    var url: URL?
    init(_ id: String, _ mail: Letter, url: URL? = nil) {
        senderHeader = mail["from"]
        messageKey = id; self.url = url; hasAttachments = mail.mayContainFiles
        subject = mail["subject"].isEmpty ? (url?.deletingPathExtension().lastPathComponent ?? "(Senza oggetto)") : mail["subject"]
        from = mail["from"].isEmpty ? mail["to"] : mail["from"]; date = mail["date"]; sentAt = MailDate.parse(date)
    }
}

func visitArchiveFiles(_ root: URL, _ handle: (URL) throws -> Void) throws {
    let keys: [URLResourceKey] = [.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey]
    func visit(_ dir: URL) throws {
        for file in try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles,.skipsPackageDescendants]).sorted(by:{ $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys:Set(keys))
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                if file.lastPathComponent.lowercased() != "sign" { try visit(file) }
            } else if values.isRegularFile == true, ["txt","eml"].contains(file.pathExtension.lowercased()) {
                try handle(file)
            }
        }
    }
    try visit(root)
}

func archiveRows(_ root: URL) throws -> [Row] {
    var rows = [Row]()
    try visitArchiveFiles(root) { file in
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var data = Data()
        while data.count < 1024 * 1024 {
            try Task.checkCancellation()
            guard let part = try handle.read(upToCount:4096), !part.isEmpty else { break }
            data.append(part)
            if data.range(of:Data([13,10,13,10])) != nil || data.range(of:Data([10,10])) != nil { break }
        }
        let mail = Letter(data)
        var row = Row(file.path,mail,url:file)
        row.attachmentStatusKnown = !mail.mediaType.hasPrefix("multipart/")
        rows.append(row)
    }
    return rows.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
}
