import Foundation

private func captures(_ pattern: String, _ s: String) -> [String]? {
    let source = s as NSString
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
          let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: source.length)) else { return nil }
    return (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) }
}

struct IMAPFolder: Hashable, Identifiable {
    let name: String
    var delimiter: String? = nil
    var specialUse: MailboxKind? = nil
    var kind: MailboxKind? {
        if name.uppercased() == "INBOX" { return .inbox }
        let leaf = delimiter.flatMap { name.components(separatedBy: $0).last } ?? name
        return specialUse ?? MailboxKind.named(leaf)
    }
    var id: String { name }
    var title: String {
        if name.uppercased() == "INBOX" { return "Posta in arrivo" }
        var result = "", remainder = name[...]
        while let amp = remainder.firstIndex(of: "&"), let end = remainder[amp...].firstIndex(of: "-") {
            result += remainder[..<amp]
            var code = String(remainder[remainder.index(after: amp)..<end]).replacingOccurrences(of: ",", with: "/")
            let original = String(remainder[amp...end])
            if code.isEmpty { result += "&" }
            else {
                code += String(repeating: "=", count: (4-code.count%4)%4)
                result += Data(base64Encoded: code).flatMap {String(data: $0, encoding: .utf16BigEndian)} ?? original
            }
            remainder = remainder[remainder.index(after: end)...]
        }
        return result + remainder
    }
}

struct ConversationItem: Identifiable {
    let folder: String
    let row: Row
    let sentAt: Date?
    var id: String { folder + "\n" + row.id }
}

enum Incoming { case pop(POP), imap(IMAP) }

final class IMAP {
    struct Response {
        var line: String
        var literals = [Data]()
        var literalPrefixes = [String]()
    }
    private let wire: LiteralWire
    private var serial = 0
    init(_ wire: LiteralWire, user: String, password: String) throws {
        self.wire = wire
        let hello = String(decoding: try wire.line(), as: UTF8.self).uppercased()
        if hello == "* PREAUTH" || hello.hasPrefix("* PREAUTH ") { return }
        guard hello == "* OK" || hello.hasPrefix("* OK ") else { throw MailError("Il server non accetta connessioni IMAP.") }
        guard !user.isEmpty && !password.isEmpty else { throw MailError("Inserisci nome utente e password IMAP nel profilo.") }
        _ = try run("LOGIN " + quoted(user) + " " + quoted(password))
    }
    private func quoted(_ value: String) throws -> String {
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { throw MailError("Il parametro IMAP contiene un carattere non valido.") }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    private func run(_ command: String, continuations: [String] = []) throws -> [Response] {
        serial += 1
        let tag = "M" + String(serial)
        try wire.write(tag + " " + command)
        var pending = continuations[...]
        var responses = [Response](), size = 0
        while true {
            var line = String(decoding: try wire.line(), as: UTF8.self)
            if line.hasPrefix("+"), let bytes = pending.popFirst() {
                try wire.write(bytes)
                continue
            }
            var reply = Response(line: line)
            while let suffix = captures(#"\{([0-9]+)\+?\}$"#, line) {
                guard let length = Int(suffix[1]), length <= 32*1024*1024-size else { throw MailError("La risposta IMAP supera 32 MB.") }
                reply.literalPrefixes.append(line)
                reply.literals.append(try wire.bytes(length))
                size += length
                line = String(decoding: try wire.line(), as: UTF8.self)
                reply.line += line
            }
            size += reply.line.utf8.count
            guard size <= 32*1024*1024, responses.count < 100_000 else { throw MailError("Risposta IMAP troppo grande.") }
            let words = reply.line.split(separator: " ", maxSplits: 2)
            if words.first == Substring(tag) {
                guard pending.isEmpty, words.count >= 2, words[1].uppercased() == "OK" else { throw MailError("IMAP ha rifiutato il comando " + String(command.prefix(while: { $0 != " " })) + ". Verifica le impostazioni e i permessi della casella.") }
                responses.append(reply)
                return responses
            }
            guard !reply.line.uppercased().hasPrefix("* BYE") else { throw MailError("Il server ha chiuso la sessione IMAP.") }
            responses.append(reply)
        }
    }
    func appendSent(_ message: String, to folder: String, retry: Bool = false) throws {
        if retry {
            _ = try select(folder,readOnly:true)
            let headerEnd = message.range(of: "\r\n\r\n")?.upperBound ?? message.endIndex
            let id = MessageLinks(Letter(Data(message[..<headerEnd].utf8))).id ?? ""
            if !id.isEmpty {
                let hits = try run("UID SEARCH HEADER Message-ID " + quoted(id))
                if hits.contains(where:{ $0.line.uppercased().hasPrefix("* SEARCH ") && $0.line.split(separator:" ").dropFirst(2).contains(where:{ UInt32($0) != nil }) }) { return }
            }
        }
        _ = try run("APPEND " + quoted(folder) + " (\\Seen) {" + String(message.utf8.count) + "}",continuations:[message])
    }
    func logout() { try? wire.write("M" + String(serial + 1) + " LOGOUT") }
    func folders() throws -> [IMAPFolder] {
        var boxes = ["INBOX":IMAPFolder(name:"INBOX")]
        for reply in try run("LIST \"\" \"*\"") {
            guard let m = captures(#"^\* LIST\s+\(([^)]*)\)\s+(NIL|"(?:\\.|[^"\\])*")\s+(.+)$"#,reply.line),
                  !m[1].uppercased().split(separator: " ").contains("\\NOSELECT") else { continue }
            var name = m[3]
            if name.hasPrefix("{"), let d = reply.literals.first { name = String(decoding: d, as: UTF8.self) }
            else if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                var escaped = false, decoded = ""
                for c in name.dropFirst().dropLast() {
                    if c == "\\" && !escaped { escaped = true }
                    else { decoded.append(c); escaped = false }
                }
                name = decoded
            }
            guard !name.isEmpty else { continue }
            if name.uppercased() == "INBOX" { name = "INBOX" }
            let flags = m[1].lowercased().split(separator: " ")
            let roles: [String:MailboxKind] = ["sent":.sent,"drafts":.drafts,"junk":.junk,"trash":.trash,
                                                "archive":.archive,"all":.all,"important":.important,"flagged":.starred]
            let role = flags.compactMap { $0.first == "\\" ? roles[String($0.dropFirst())] : nil }.first
            let delimiter = m[2].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            boxes[name] = IMAPFolder(name:name, delimiter: delimiter.uppercased() == "NIL" || delimiter.isEmpty ? nil : delimiter, specialUse:role)
        }
        return boxes.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    private func select(_ folder: String, readOnly: Bool) throws -> (validity: UInt32, total: Int) {
        let response = try run((readOnly ? "EXAMINE " : "SELECT ") + quoted(folder))
        var validity: UInt32?, count: Int?
        for reply in response {
            if let m = captures(#"^\* [0-9]+ EXISTS$"#,reply.line) { count = Int(m[0].split(separator: " ")[1]) }
            if let m = captures(#"^(?:\*|M[0-9]+) OK \[UIDVALIDITY ([0-9]+)\]"#,reply.line) { validity = UInt32(m[1]) }
        }
        guard let validity, validity > 0, let count else { throw MailError("Cartella IMAP senza conteggio o UIDVALIDITY.") }
        return (validity,count)
    }
    private func validated(_ id: String, folder: String, readOnly: Bool) throws -> String {
        let state = try select(folder, readOnly: readOnly)
        let pair = id.split(separator: "/")
        guard pair.count == 2, UInt32(pair[0]) == state.validity, let uid = UInt32(pair[1]), uid > 0 else { throw MailError("La cartella è cambiata. Aggiorna l’elenco prima di continuare.") }
        return String(uid)
    }
    func list(_ folder: String, limit: Int) throws -> (rows: [Row], total: Int) {
        let (validity,total) = try select(folder, readOnly: true)
        guard total > 0 else { return ([],0) }
        let start = max(1,total-limit+1)
        let rows = try fetchRows("FETCH \(start):\(total)", validity:validity)
        return (rows,total)
    }
    private func fetchRows(_ prefix: String, validity: UInt32) throws -> [Row] {
        let replies = try run(prefix + " (UID FLAGS BODY.PEEK[HEADER.FIELDS (DATE FROM TO SUBJECT CONTENT-TYPE CONTENT-DISPOSITION)] BODYSTRUCTURE)")
        var rows = [(Int,Row)]()
        for r in replies {
            guard let seq = captures(#"^\* ([0-9]+) FETCH "#,r.line).flatMap({Int($0[1])}),
                  let uid = captures(#"\bUID ([0-9]+)\b"#,r.line), let headerIndex = r.literalPrefixes.firstIndex(where:{ $0.uppercased().contains("BODY[HEADER.FIELDS") }) else { continue }
            let header = r.literals[headerIndex]
            var row = Row("\(validity)/" + uid[1], Letter(header))
            let flags = captures(#"\bFLAGS \(([^)]*)\)"#,r.line)?[1] ?? ""
            if let range = r.line.range(of:#"\bBODYSTRUCTURE\s+(?=\()"#,options:[.regularExpression,.caseInsensitive]) {
                let firstLiteral = r.literalPrefixes.firstIndex { $0.range(of:#"\bBODYSTRUCTURE\s+\("#,options:[.regularExpression,.caseInsensitive]) != nil }
                let literals = firstLiteral.map { Array(r.literals.dropFirst($0)) } ?? []
                if let attached = BodyStructure.hasAttachments(String(r.line[range.upperBound...]),literals:literals) {
                    row.hasAttachments = attached
                }
            }
            row.unread = !flags.uppercased().split(separator:" ").contains("\\SEEN")
            rows.append((seq,row))
        }
        return rows.sorted { $0.0 > $1.0 }.map { $0.1 }
    }
    func search(_ query: MailSearch, folder: String) throws -> [Row] {
        try query.validate()
        let state = try select(folder, readOnly:true)
        guard state.total > 0 else { return [] }
        let date = DateFormatter()
        date.locale = Locale(identifier:"en_US_POSIX"); date.dateFormat = "dd-MMM-yyyy"
        let unicode = [query.text,query.sender].contains { !$0.utf8.allSatisfy { $0 < 128 } }
        var segments = [unicode ? "UID SEARCH CHARSET UTF-8 ALL" : "UID SEARCH ALL"]
        func add(_ value: String) { segments[segments.count - 1] += value }
        if let start = query.since { add(" SENTSINCE " + date.string(from:start)) }
        if let day = query.through, let end = Calendar.current.date(byAdding:.day,value:1,to:day) { add(" SENTBEFORE " + date.string(from:end)) }
        for (key,value) in [("FROM",query.sender),("TEXT",query.text)] where !value.isEmpty {
            add(" " + key + " ")
            if value.utf8.allSatisfy({ $0 < 128 }) { add(try quoted(value)) }
            else { add("{\(value.utf8.count)}"); segments.append(value) }
        }
        let replies = try run(segments[0], continuations:Array(segments.dropFirst()))
        let hits = replies.filter { $0.line.uppercased().hasPrefix("* SEARCH ") }
            .flatMap { $0.line.split(separator:" ").dropFirst(2).compactMap { UInt32($0) } }
        var matches = [Row]()
        for start in stride(from:0,to:hits.count,by:100) {
            try Task.checkCancellation()
            let ids = Set(hits.dropFirst(start).prefix(100))
            let prefix = "UID FETCH " + ids.sorted().map(String.init).joined(separator:",")
            matches += try fetchRows(prefix,validity:state.validity).filter { row in
                guard let last = row.messageKey.split(separator:"/").last, let uid = UInt32(last), ids.contains(uid) else { return false }
                return !query.attachmentsOnly || row.hasAttachments
            }
        }
        return matches
    }
    func read(_ id: String, folder: String) throws -> Data {
        let uid = try validated(id, folder: folder, readOnly: true)
        let replies = try run("UID FETCH " + uid + " (UID BODY.PEEK[])")
        for r in replies where captures(#"\bUID ([0-9]+)\b"#,r.line)?[1] == uid {
            if let data = r.literals.first { return data }
        }
        throw MailError("Il messaggio non è più in questa cartella.")
    }
    func related(to selected: Letter, folders: [String], sourceFolder: String, sourceID: String) throws -> [ConversationItem] {
        let start = MessageLinks(selected)
        var pending = Set(start.all), searched = Set<String>(), found = [ConversationItem]()
        var known = Set([start.id].compactMap { $0 })
        // SEARCH HEADER uses substring matching. Verify exact identifiers on FETCH before
        // following a link, and scope each UID to its mailbox and UIDVALIDITY.
        while !pending.isEmpty {
            try Task.checkCancellation()
            let batch = Array(pending.sorted().prefix(4))
            let keys = try batch.flatMap { id -> [String] in
                let value = try quoted(id)
                return ["Message-ID", "References", "In-Reply-To"].map { "HEADER " + $0 + " " + value }
            }
            let criterion = String(repeating: "OR ", count: keys.count - 1) + keys.joined(separator: " ")
            searched.formUnion(batch)
            pending.subtract(batch)
            for folder in folders {
                try Task.checkCancellation()
                let state = try select(folder, readOnly: true)
                guard state.total > 0 else { continue }
                let hits = try run("UID SEARCH " + criterion).flatMap { reply -> [UInt32] in
                    let words = reply.line.split(separator: " ")
                    guard words.count >= 2, words[0] == "*", words[1].uppercased() == "SEARCH" else { return [] }
                    return words.dropFirst(2).compactMap { UInt32($0) }.filter { $0 > 0 }
                }
                for offset in stride(from: 0, to: hits.count, by: 100) {
                    let ids = Set(hits.dropFirst(offset).prefix(100))
                    let list = ids.sorted().map(String.init).joined(separator: ",")
                    let headers = "BODY.PEEK[HEADER.FIELDS (DATE FROM TO SUBJECT MESSAGE-ID REFERENCES IN-REPLY-TO)]"
                    for reply in try run("UID FETCH " + list + " (UID " + headers + ")") {
                        guard let match = captures(#"\bUID ([0-9]+)\b"#,reply.line),
                              let uid = UInt32(match[1]), ids.contains(uid),
                              let index = reply.literalPrefixes.firstIndex(where: { $0.uppercased().contains("BODY[HEADER.FIELDS") }) else { continue }
                        let letter = Letter(reply.literals[index]), links = MessageLinks(letter)
                        let rowID = "\(state.validity)/\(uid)"
                        guard folder != sourceFolder || rowID != sourceID,
                              !Set(batch).isDisjoint(with: links.all) else { continue }
                        pending.formUnion(Set(links.all).subtracting(searched))
                        if let id = links.id {
                            guard known.insert(id).inserted else { continue }
                        } else if found.contains(where: { $0.folder == folder && $0.row.id == rowID }) { continue }
                        let row = Row(rowID, letter)
                        found.append(ConversationItem(folder: folder, row: row,
                                                      sentAt: row.sentAt))
                    }
                }
            }
        }
        return found.sorted { ($0.sentAt ?? .distantPast, $0.id) < ($1.sentAt ?? .distantPast, $1.id) }
    }
    func mark(_ id: String, folder: String, seen: Bool) throws {
        let uid = try validated(id, folder: folder, readOnly: false)
        _ = try run("UID STORE " + uid + (seen ? " +" : " -") + "FLAGS.SILENT (\\Seen)")
    }
    private func supports(_ capability: String) throws -> Bool {
        let flags = try run("CAPABILITY").filter { $0.line.uppercased().hasPrefix("* CAPABILITY ") }
            .flatMap { $0.line.uppercased().split(separator:" ").map(String.init) }
        return flags.contains(capability) || flags.contains("IMAP4REV2")
    }
    @discardableResult func move(_ id: String, folder: String, to: String) throws -> String? {
        let uid = try validated(id, folder: folder, readOnly: false)
        guard try supports("MOVE") else { throw MailError("Questo server non supporta il comando IMAP MOVE.") }
        let replies = try run("UID MOVE " + uid + " " + quoted(to))
        for reply in replies {
            if let m = captures(#"^(?:\*|M[0-9]+) OK \[COPYUID ([0-9]+) ([0-9]+) ([0-9]+)\]"#, reply.line),
               m[2] == uid, let validity = UInt32(m[1]), validity > 0, let destination = UInt32(m[3]), destination > 0 {
                return "\(validity)/\(destination)"
            }
        }
        return nil
    }
    func delete(_ id: String, folder: String) throws {
        let uid = try validated(id, folder: folder, readOnly: false)
        guard try supports("UIDPLUS") else { throw MailError("Per eliminare un singolo messaggio serve UIDPLUS. Puoi provare a spostarlo nel Cestino.") }
        _ = try run("UID STORE " + uid + " +FLAGS.SILENT (\\Deleted)")
        _ = try run("UID EXPUNGE " + uid)
    }
}
