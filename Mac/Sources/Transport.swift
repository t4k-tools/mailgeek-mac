import Foundation
import Network
import Security

func validHost(_ host: String) -> Bool {
    !host.isEmpty && host.count <= 253 && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
        $0.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$"#, options: .regularExpression) != nil
    }
}

struct Secrets: Codable {
    var pop = "", smtp = ""
    static func forProfile(_ profile: Profile, session: Secrets?) throws -> Self {
        if profile.sessionPasswordsOnly == true { return session ?? Secrets() }
        return try read(profile.id)
    }
    // Il trasferimento dei dati delle versioni precedenti avviene nello strumento esterno.
    static func query(_ id: UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"local.gm.MailGeek", kSecAttrAccount as String:id.uuidString]
    }
    static func read(_ id: UUID) throws -> Secrets {
        var q = query(id), result: CFTypeRef?
        q[kSecReturnData as String] = true
        let code = SecItemCopyMatching(q as CFDictionary, &result)
        if code == errSecItemNotFound { return Secrets() }
        guard code == errSecSuccess, let d = result as? Data else { throw MailError("Accesso al Portachiavi non riuscito (\(code)).") }
        return try JSONDecoder().decode(Self.self, from: d)
    }
    static func remove(_ id: UUID) throws {
        let code = SecItemDelete(query(id) as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else {
            throw MailError("Rimozione della password dal Portachiavi non riuscita (\(code)).")
        }
    }
    func save(_ id: UUID) throws {
        let q = Self.query(id)
        let values: [String:Any] = [kSecValueData as String:try JSONEncoder().encode(self), kSecAttrLabel as String:"MailGeek"]
        var code = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        if code == errSecItemNotFound { code = SecItemAdd(q.merging(values) { $1 } as CFDictionary, nil) }
        guard code == errSecSuccess else {
            throw MailError("Scrittura nel Portachiavi non riuscita (\(code)). Puoi scegliere «Usa le password solo per questa sessione» e salvare di nuovo.")
        }
    }
}

protocol Wire {
    func line() throws -> Data
    func write(_ command: String) throws
}

protocol LiteralWire: Wire {
    func bytes(_ count: Int) throws -> Data
    func bind(_ operation: MailOperation?)
    func close()
}
extension LiteralWire {
    func bind(_ operation: MailOperation?) {}
    func close() {}
}

private final class TLSCancellationBinding {
    let socket: NWConnection
    private let lock = NSLock()
    private var generation = UUID()
    init(_ socket: NWConnection) { self.socket = socket }
    func advance() -> UUID {
        lock.lock(); defer { lock.unlock() }
        generation = UUID(); return generation
    }
    func cancel(_ token: UUID) {
        lock.lock(); defer { lock.unlock() }
        if token == generation { socket.cancel() }
    }
}

final class TLSWire: LiteralWire {
    let connection: NWConnection
    private let binding: TLSCancellationBinding
    private var operation: MailOperation
    private var cancellation: UUID?
    private var buffer = Data()
    private var eof = false
    init(host: String, port: Int) throws {
        guard validHost(host), let number = UInt16(exactly: port), let endpoint = NWEndpoint.Port(rawValue: number), number > 0 else { throw MailError("Server o porta di ricezione non validi.") }
        connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .tls)
        binding = TLSCancellationBinding(connection)
        operation = MailOperation.current ?? MailOperation()
        let binding = self.binding, token = binding.advance()
        cancellation = operation.onCancel { binding.cancel(token) }
        try operation.check()
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure = error; ready.signal()
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "mailgeek.tls"))
        try wait(ready)
        connection.stateUpdateHandler = nil
        if let failure { connection.cancel(); throw failure }
    }
    deinit {
        if let cancellation { operation.removeHandler(cancellation) }
        connection.cancel()
    }
    func close() { connection.cancel() }
    func bind(_ next: MailOperation?) {
        let token = binding.advance(), binding = self.binding
        if let cancellation { operation.removeHandler(cancellation) }
        operation = next ?? MailOperation()
        cancellation = next?.onCancel { binding.cancel(token) }
    }
    private func wait(_ sem: DispatchSemaphore) throws {
        do { try operation.wait(sem) }
        catch { connection.cancel(); throw error }
    }
    func write(_ command: String) throws {
        try operation.check()
        let sem = DispatchSemaphore(value: 0)
        var failure: Error?
        connection.send(content: Data((command + "\r\n").utf8), completion: .contentProcessed { error in failure = error; sem.signal() })
        try wait(sem)
        if let failure { throw failure }
    }
    func line() throws -> Data {
        while true {
            try operation.check()
            if let end = buffer.firstIndex(of: 10) {
                var line = Data(buffer[..<end]); buffer.removeSubrange(...end)
                if line.last == 13 { line.removeLast() }
                return line
            }
            guard buffer.count < 1024*1024 else { throw MailError("Riga del server troppo lunga.") }
            try receive()
        }
    }
    func bytes(_ count: Int) throws -> Data {
        try operation.check()
        guard (0...32*1024*1024).contains(count) else { throw MailError("Il messaggio supera 32 MB.") }
        while buffer.count < count { try receive() }
        let result = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        return result
    }
    private func receive() throws {
        try operation.check()
        guard !eof else { throw MailError("Connessione interrotta.") }
        let sem = DispatchSemaphore(value: 0)
        var part: Data?, failure: Error?, finished = false
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { bytes, _, complete, error in
            part = bytes; failure = error; finished = complete; sem.signal()
        }
        try wait(sem)
        if let failure { throw failure }
        if let part { buffer.append(part) }
        eof = finished
    }
}

struct POP {
    let wire: Wire
    private let password: String
    init(_ wire: Wire, user: String, password: String) throws {
        self.wire = wire
        self.password = password
        guard !user.isEmpty, !password.isEmpty, [user,password].allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { throw MailError("Controlla nome utente e password POP3 nel profilo.") }
        try expectOK()
        try command("USER " + user)
        try command("PASS " + password)
    }
    private func expectOK() throws {
        try Task.checkCancellation()
        try MailOperation.current?.check()
        let reply = String(decoding:try wire.line(),as:UTF8.self)
        guard reply.components(separatedBy:" ").first == "+OK" else {
            let reason = String(reply.components(separatedBy:.controlCharacters).joined().prefix(400))
                .replacingOccurrences(of:password,with:"[omesso]")
            throw MailError("POP3 · " + reason + ". Controlla le credenziali e il supporto ai comandi POP3.")
        }
    }
    func command(_ text: String) throws {
        try Task.checkCancellation()
        try MailOperation.current?.check()
        try wire.write(text); try expectOK()
    }
    private func multiline(_ command: String) throws -> Data {
        try self.command(command)
        var data = Data()
        while true {
            try Task.checkCancellation()
            try MailOperation.current?.check()
            var line = try wire.line()
            if line == Data([46]) { return data }
            if line.starts(with: [46,46]) { line.removeFirst() }
            guard data.count + line.count < 32*1024*1024 else { throw MailError("Il messaggio o l’elenco supera il limite di 32 MB.") }
            data.append(line); data.append(contentsOf: [13,10])
        }
    }
    private func identifiers() throws -> [(Int,String)] {
        let data = try multiline("UIDL")
        var seen = Set<String>(), numbers = Set<Int>()
        return try String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }.map {
            let pair = $0.split(separator: " ")
            guard pair.count == 2, let n = Int(pair[0]), n > 0, numbers.insert(n).inserted, seen.insert(String(pair[1])).inserted else { throw MailError("Il server ha restituito un elenco UIDL non valido.") }
            return (n,String(pair[1]))
        }
    }
    func list(limit: Int, excluding: Set<String> = []) throws -> (rows: [Row], total: Int) {
        let ids = try identifiers().sorted { $0.0 > $1.0 }
        var rows = [Row]()
        for (number, uid) in ids.filter({ !excluding.contains($0.1) }).prefix(limit) {
            try Task.checkCancellation()
            try wire.write("TOP \(number) 0")
            let reply = String(decoding: try wire.line(), as: UTF8.self)
            if reply.hasPrefix("-ERR") {
                rows.append(Row(uid,Letter(try multiline("RETR \(number)"))))
            } else {
                guard reply.hasPrefix("+OK") else { throw MailError("Risposta POP3 non valida.") }
                var header = Data()
                while true {
                    try Task.checkCancellation()
                    try MailOperation.current?.check()
                    var line = try wire.line()
                    if line == Data([46]) { break }
                    if line.starts(with:[46,46]) { line.removeFirst() }
                    guard header.count + line.count < 1024*1024 else { throw MailError("Intestazione troppo lunga.") }
                    header.append(line); header.append(contentsOf: [13,10])
                }
                header.append(contentsOf: [13,10])
                let mail = Letter(header)
                var row = Row(uid,mail)
                row.attachmentStatusKnown = !mail.mediaType.hasPrefix("multipart/")
                rows.append(row)
            }
        }
        try command("QUIT")
        return (rows,ids.count)
    }
    func search(_ query: MailSearch) throws -> [Row] { try searchPage(query).rows }
    func searchPage(_ query: MailSearch, limit: Int? = nil, after: String? = nil, newestFirst: Bool = false) throws -> LocalSearchPage {
        var result = LocalSearchPage()
        let all = try identifiers(), ids = newestFirst ? all.sorted { $0.0 > $1.0 } : all
        var started = after == nil
        var metadata = query; metadata.text = ""; metadata.attachmentsOnly = false
        for (number, uid) in ids {
            try Task.checkCancellation()
            if !started { if uid == after { started = true }; continue }
            if let limit, result.rows.count >= limit { result.more = true; break }
            result.cursor = uid
            let mail: Letter
            if !query.sender.isEmpty || query.since != nil || query.through != nil {
                try wire.write("TOP \(number) 0")
                let response = String(decoding:try wire.line(),as:UTF8.self)
                if response.hasPrefix("+OK") {
                    var data = Data()
                    while true {
                        try Task.checkCancellation()
                        var line = try wire.line()
                        if line == Data([46]) { break }
                        if line.starts(with:[46,46]) { line.removeFirst() }
                        guard data.count < 1024 * 1024 else { throw MailError("Intestazione troppo lunga.") }
                        data.append(line); data.append(contentsOf:[13,10])
                    }
                    data.append(contentsOf:[13,10])
                    let header = Letter(data), row = Row(uid,header)
                    guard metadata.matches(date:row.sentAt,sender:header["from"],hasAttachments:false,content:{ "" }) else { continue }
                    if query.text.isEmpty && !query.attachmentsOnly {
                        var row = row; row.attachmentStatusKnown = !header.mediaType.hasPrefix("multipart/")
                        result.rows.append(row); continue
                    }
                } else if !response.hasPrefix("-ERR") { throw MailError("Risposta POP3 non valida.") }
                mail = Letter(try multiline("RETR " + String(number)))
            } else { mail = Letter(try multiline("RETR " + String(number))) }
            var row = Row(uid,mail)
            if query.localMatch(mail,row:&row) { result.rows.append(row) }
        }
        guard started else { throw MailError("La casella POP3 è cambiata. Ripeti la ricerca.") }
        try command("QUIT")
        return result
    }
    func act(uid: String, delete: Bool) throws -> Data {
        guard let (number,_) = try identifiers().first(where: { $0.1 == uid }) else { throw MailError("Il messaggio non è più presente sul server. Aggiorna l’elenco.") }
        var data = Data()
        if delete { try command("DELE \(number)") } else { data = try multiline("RETR \(number)") }
        try command("QUIT")
        return data
    }
}

func mailbox(_ value: String) throws -> String {
    let v = value.trimmingCharacters(in: .whitespaces)
    let parts = v.split(separator:"@",omittingEmptySubsequences:false)
    guard v.utf8.count <= 254, parts.count == 2, !parts[0].isEmpty, parts[0].utf8.count <= 64,
          !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains(".."),
          parts[0].range(of: #"^[A-Za-z0-9.!#$%&'*+/=?^_\x60{|}~-]+\z"#,options:.regularExpression) != nil,
          validHost(String(parts[1])) else { throw MailError("Inserisci indirizzi email validi, separati da virgole.") }
    return v
}

// Divide una lista senza spezzare nomi tra virgolette, commenti o indirizzi tra parentesi angolari.
func mailboxList(_ value: String) throws -> [String] {
    let source = value.replacingOccurrences(of:"\t",with:" ")
    guard source.rangeOfCharacter(from:.controlCharacters) == nil else { throw MailError("La lista dei destinatari contiene caratteri non validi.") }
    var tokens = [String](), token = "", quoted = false, escaped = false, angle = false, comments = 0
    for c in source {
        if escaped { if comments == 0 { token.append(c) }; escaped = false; continue }
        if c == "\\" && (quoted || comments > 0) { if comments == 0 { token.append(c) }; escaped = true; continue }
        if comments > 0 {
            if c == "(" { comments += 1 }
            if c == ")" { comments -= 1 }
            continue
        }
        if c == "\"" { quoted.toggle(); token.append(c); continue }
        if !quoted {
            if c == "(" { comments = 1; continue }
            if c == "<" { guard !angle else { throw MailError("Lista dei destinatari non valida.") }; angle = true }
            if c == ">" { guard angle else { throw MailError("Lista dei destinatari non valida.") }; angle = false }
            if !angle && (c == "," || c == ";") {
                if !token.trimmingCharacters(in:.whitespaces).isEmpty { tokens.append(token) }
                token = ""; continue
            }
            if !angle && c == ":" && !token.contains("@") { token = ""; continue }
        }
        token.append(c)
    }
    guard !quoted && !escaped && !angle && comments == 0 else { throw MailError("Lista dei destinatari non valida.") }
    if !token.trimmingCharacters(in:.whitespaces).isEmpty { tokens.append(token) }
    var seen = Set<String>()
    let addresses = try tokens.map { input -> String in
        let text = input.trimmingCharacters(in:.whitespaces)
        var inQuotes = false, escape = false, begin: String.Index?
        for i in text.indices {
            let c = text[i]
            if escape { escape = false; continue }
            if c == "\\" && inQuotes { escape = true; continue }
            if c == "\"" { inQuotes.toggle() }
            if c == "<" && !inQuotes { begin = i; break }
        }
        if let begin, let end = text[begin...].firstIndex(of:">") {
            guard text[text.index(after:end)...].trimmingCharacters(in:.whitespaces).isEmpty else { throw MailError("Lista dei destinatari non valida.") }
            return try mailbox(String(text[text.index(after:begin)..<end]))
        }
        return try mailbox(text)
    }.filter { seen.insert($0.lowercased()).inserted }
    guard !addresses.isEmpty else { throw MailError("Inserisci almeno un destinatario.") }
    return addresses
}

// Conserva tutti i destinatari di Reply-To; per una propria mail risponde ai destinatari originali.
func replyRecipients(to mail: Letter, ownAddress: String?) throws -> [String] {
    let from = mail["from"]
    let senders = from.isEmpty ? [] : try mailboxList(from)
    let own = ownAddress.map { address in senders.contains { $0.caseInsensitiveCompare(address) == .orderedSame } } ?? false
    let source = own || from.isEmpty ? mail["to"] : (mail["reply-to"].isEmpty ? from : mail["reply-to"])
    return try mailboxList(source)
}

func makeMessage(from: String, to: [String], subject: String, body: String, date: Date = Date(), attachments: [MailFile] = [], replyReferences: [String]? = nil) throws -> String {
    guard !to.isEmpty, subject.rangeOfCharacter(from: .newlines) == nil else { throw MailError("Controlla il destinatario e l’oggetto.") }
    let sender = try mailbox(from), addresses = try to.map(mailbox)
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
    var chunks = [Data](), chunk = Data()
    for c in subject.unicodeScalars {
        let bytes = Data(String(c).utf8)
        if chunk.count + bytes.count > 42 { chunks.append(chunk); chunk = Data() }
        chunk.append(bytes)
    }
    if !chunk.isEmpty { chunks.append(chunk) }
    let encoded = chunks.map { "=?UTF-8?B?" + $0.base64EncodedString() + "?=" }.joined(separator: "\r\n ")
    let content = Data(text.utf8).base64EncodedString(options: [.lineLength76Characters,.endLineWithCarriageReturn,.endLineWithLineFeed])
    let headers = ["From: " + sender,"To: " + addresses.joined(separator: ",\r\n "), "Subject: " + encoded, "Date: " + formatter.string(from: date), "Message-ID: <" + UUID().uuidString + "@" + String(sender.split(separator:"@").last!) + ">", "MIME-Version: 1.0"]
    let textPart = ["Content-Type: text/plain; charset=UTF-8","Content-Transfer-Encoding: base64","",content]
    var sections = headers
    if let references = replyReferences, let parent = references.last {
        guard references.allSatisfy({ MessageLinks.ids(in: $0) == [$0] }) else {
            throw MailError("Riferimenti della risposta non validi.")
        }
        sections.append("In-Reply-To: " + parent)
        sections.append("References: " + references.joined(separator: "\r\n "))
    }
    if attachments.isEmpty { sections += textPart }
    else {
        let boundary = "Geek-" + UUID().uuidString
        sections += ["Content-Type: multipart/mixed; boundary=\"" + boundary + "\"","","--" + boundary] + textPart
        for file in attachments {
            let name = MailFile.safeName(file.name)
            let allowed = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
            let escaped = name.addingPercentEncoding(withAllowedCharacters:allowed) ?? "Allegato"
            let mime = file.type.range(of:#"^[A-Za-z0-9.+_-]+/[A-Za-z0-9.+_-]+\z"#,options:.regularExpression) == nil ? "application/octet-stream" : file.type
            sections += ["--" + boundary,"Content-Type: " + mime,"Content-Disposition: attachment;",
                         " filename*=UTF-8''" + escaped,"Content-Transfer-Encoding: base64","",
                         file.bytes.base64EncodedString(options:[.lineLength76Characters,.endLineWithCarriageReturn,.endLineWithLineFeed])]
        }
        sections.append("--" + boundary + "--")
    }
    return (sections + [""]).joined(separator:"\r\n")
}

struct SMTPDeliveryUncertain: LocalizedError {
    var errorDescription: String? { "Connessione interrotta dopo la trasmissione del messaggio. Verifica la consegna prima di riprovare." }
}

func smtpRequest(_ p: Profile, secret: Secrets, recipients: [String] = [], message: String? = nil) throws {
    guard validHost(p.smtpHost), (1...65535).contains(p.smtpPort) else { throw MailError("Controlla server e porta SMTP.") }
    let user = p.smtpUser.isEmpty ? p.popUser : p.smtpUser
    if p.smtpAuth && user.isEmpty { throw MailError("Nome utente SMTP mancante.") }
    if p.smtpAuth && secret.smtp.isEmpty { throw MailError("Password SMTP mancante.") }
    let url = "\(p.smtpStartTLS ? "smtp" : "smtps")://\(p.smtpHost):\(p.smtpPort)"
    var error = [CChar](repeating: 0, count: 512)
    let result = deliver_mail(url, p.smtpAuth ? user : "", secret.smtp, message == nil ? "" : try mailbox(p.address), recipients.joined(separator: "\n"), message, &error, 512)
    if result < 0 { throw SMTPDeliveryUncertain() }
    guard result > 0 else { throw MailError("SMTP · " + String(cString: error)) }
}


func checkIncoming(_ p: Profile, secret: Secrets) throws -> [IMAPFolder] {
    if let issue = p.incomingSettingsIssue { throw MailError(issue) }
    guard !secret.pop.isEmpty else { throw MailError("Password di ricezione mancante.") }
    let wire = try TLSWire(host:p.popHost,port:p.popPort)
    if p.usesIMAP {
        let client = try IMAP(wire,user:p.popUser,password:secret.pop)
        defer { client.logout() }
        return try client.folders()
    }
    try POP(wire,user:p.popUser,password:secret.pop).command("QUIT")
    return []
}


func submitSMTP(_ p: Profile, recipients: [String], message: String, session: Secrets?) throws {
    try smtpRequest(p,secret:p.smtpAuth ? Secrets.forProfile(p,session:session) : Secrets(),recipients:recipients,message:message)
}

func connectIMAP(_ p: Profile, session: Secrets?) throws -> IMAP {
    let secret = try Secrets.forProfile(p,session:session)
    guard !p.popUser.isEmpty && !secret.pop.isEmpty else {
        throw MailError("Inserisci nome utente e password di ricezione nel profilo.")
    }
    return try IMAP(TLSWire(host:p.popHost,port:p.popPort),user:p.popUser,password:secret.pop)
}

func copySent(_ p: Profile, folder: String, message: String, retry: Bool, session: Secrets?) throws {
    let client = try connectIMAP(p, session:session)
    defer { client.logout() }
    try client.appendSent(message,to:folder,retry:retry)
}
