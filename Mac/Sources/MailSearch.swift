import Foundation

struct RemoteMailbox: Hashable {
    let account: UUID
    let name: String
}

struct MailSearch: Equatable {
    var text = ""
    var account: UUID?
    var sender = ""
    var since: Date?
    var through: Date?
    var attachmentsOnly = false

    var isSpecified: Bool {
        !text.isEmpty || account != nil || !sender.isEmpty || since != nil || through != nil || attachmentsOnly
    }
    func validate() throws {
        if let since, let through, Calendar.current.startOfDay(for:since) > Calendar.current.startOfDay(for:through) {
            throw MailError("La data finale deve seguire quella iniziale.")
        }
        if [text,sender].contains(where:{ $0.rangeOfCharacter(from:.controlCharacters) != nil }) {
            throw MailError("Inserisci il testo da cercare su una sola riga.")
        }
    }
    func matches(date: Date?, sender address: String, hasAttachments: Bool, content: () -> String) -> Bool {
        if attachmentsOnly && !hasAttachments { return false }
        if !sender.isEmpty && !address.localizedCaseInsensitiveContains(sender) { return false }
        if let since, date.map({ $0 >= Calendar.current.startOfDay(for:since) }) != true { return false }
        if let through, let end = Calendar.current.date(byAdding:.day,value:1,to:Calendar.current.startOfDay(for:through)),
           date.map({ $0 < end }) != true { return false }
        return text.isEmpty || content().localizedCaseInsensitiveContains(text)
    }
    func localMatch(_ mail: Letter, row: inout Row) -> Bool {
        row.hasAttachments = mail.containsAttachment()
        return matches(date:row.sentAt,sender:mail["from"],hasAttachments:row.hasAttachments) {
            [mail["from"],mail["to"],mail["cc"],row.subject,mail.searchableBody].joined(separator:"\n")
        }
    }
}

enum MailDate {
    private static let readers: [DateFormatter] = ["EEE, d MMM yyyy HH:mm:ss Z","d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z","d MMM yyyy HH:mm Z","EEE, d MMM yy HH:mm:ss Z","d MMM yy HH:mm:ss Z"].map { format in
        let date = DateFormatter(); date.locale = Locale(identifier:"en_US_POSIX"); date.dateFormat = format
        return date
    }
    // Fusi orari con nome delle vecchie intestazioni (RFC 5322, forme obsolete) e i più comuni in Italia.
    private static let zones = ["UT":"+0000","GMT":"+0000","UTC":"+0000","Z":"+0000","EST":"-0500","EDT":"-0400",
        "CST":"-0600","CDT":"-0500","MST":"-0700","MDT":"-0600","PST":"-0800","PDT":"-0700",
        "CET":"+0100","CEST":"+0200","MET":"+0100","MEST":"+0200","BST":"+0100"]
    static func parse(_ header: String) -> Date? {
        var stamp = header.components(separatedBy:" (")[0]
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces)
        // Anno a due cifre: da 00 a 49 vale 2000, da 50 a 99 vale 1900. Senza questa
        // correzione «04» verrebbe letto come anno 4 d.C.
        if let year = stamp.range(of:#"(?<=[A-Za-z]{3} )[0-9]{2}(?= [0-9]{1,2}:)"#,options:.regularExpression), let value = Int(stamp[year]) {
            stamp.replaceSubrange(year,with:String((value < 50 ? 2000 : 1900) + value))
        }
        if let space = stamp.lastIndex(of:" ") {
            let tail = String(stamp[stamp.index(after:space)...])
            if tail.range(of:#"^[+-][0-9]{4}$"#,options:.regularExpression) == nil {
                // Fuso con nome, sconosciuto o assente: senza indicazione vale UTC.
                let named = tail.range(of:#"^[A-Za-z]+$"#,options:.regularExpression) != nil
                stamp = (named ? String(stamp[..<space]) : stamp) + " " + (zones[tail.uppercased()] ?? "+0000")
            }
        }
        return readers.lazy.compactMap { $0.date(from:stamp) }.first
    }
}

struct LocalSearchPage {
    var rows = [Row](), issues = [String]()
    var more = false
    var cursor: String?
}
private final class SearchDocument {
    let text: String, attachments: Bool
    init(_ mail: Letter) {
        text = [mail["from"],mail["to"],mail["cc"],mail["subject"],mail.searchableBody].joined(separator:"\n")
        attachments = mail.containsAttachment()
    }
}

extension MailSearch {
    private static let documents: NSCache<NSString,SearchDocument> = {
        let cache = NSCache<NSString,SearchDocument>(); cache.totalCostLimit = 32 * 1024 * 1024; cache.countLimit = 2000; return cache
    }()
    static func localResults(_ query: Self, root: URL?, drafts: [Draft], profiles: [Profile], index: [Row]? = nil,
                             limit: Int? = nil, after: String? = nil) throws -> LocalSearchPage {
        var result = LocalSearchPage(), candidates = [Row]()
        let account = profiles.first { $0.id == query.account }
        if let root {
            do { candidates = try index ?? archiveRows(root) }
            catch is CancellationError { throw CancellationError() }
            catch { result.issues.append("Archivio locale · " + error.localizedDescription) }
            if query.account != nil {
                let names = [account?.archiveGroup, account?.legacyName, account?.name].compactMap { $0 }
                candidates = candidates.filter { row in
                    let group = row.url?.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count).first
                    return group.map { name in names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } } ?? false
                }
            }
        }
        let draftIndex = Dictionary(uniqueKeysWithValues:drafts.map { ($0.id,$0) })
        for draft in drafts where query.account == nil || query.account == draft.senderID {
            var row = Row(draft.id.uuidString,Letter(Data()))
            row.draftID = draft.id; row.subject = draft.subject.isEmpty ? "(Senza oggetto)" : draft.subject
            row.from = profiles.first { $0.id == draft.senderID }?.address ?? ""
            row.sentAt = draft.modified; row.date = draft.modified.formatted(); row.hasAttachments = !draft.attachments.isEmpty
            candidates.append(row)
        }
        candidates.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        var metadata = query; metadata.text = ""; metadata.attachmentsOnly = false
        for var row in candidates {
            try Task.checkCancellation()
            if let after, row.id.localizedStandardCompare(after) != .orderedDescending { continue }
            if let limit, result.rows.count >= limit { result.more = true; break }
            result.cursor = row.id
            guard metadata.matches(date:row.sentAt,sender:row.draftID == nil ? row.senderHeader : row.from,hasAttachments:row.hasAttachments,content:{ "" }) else { continue }
            if let id = row.draftID, let draft = draftIndex[id] {
                if query.matches(date:row.sentAt,sender:row.from,hasAttachments:row.hasAttachments,content:{
                    [row.from,draft.to,draft.cc ?? "",draft.bcc ?? "",draft.subject,draft.outgoingBody].joined(separator:"\n")
                }) { result.rows.append(row) }
            } else if let file = row.url {
                do {
                    if query.text.isEmpty && (!query.attachmentsOnly || row.attachmentStatusKnown) {
                        if !query.attachmentsOnly || row.hasAttachments { result.rows.append(row) }
                        continue
                    }
                    let info = try file.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
                    let cacheKey = (file.path + "#" + String(info.contentModificationDate?.timeIntervalSince1970 ?? 0) + "#" + String(info.fileSize ?? 0)) as NSString
                    let document: SearchDocument
                    if let saved = documents.object(forKey:cacheKey) { document = saved }
                    else {
                        document = SearchDocument(Letter(try Data(contentsOf:file)))
                        documents.setObject(document,forKey:cacheKey,cost:document.text.utf8.count)
                    }
                    row.hasAttachments = document.attachments; row.attachmentStatusKnown = true
                    if query.matches(date:row.sentAt,sender:row.from,hasAttachments:row.hasAttachments,content:{ document.text }) { result.rows.append(row) }
                } catch is CancellationError { throw CancellationError() }
                catch { result.issues.append(file.lastPathComponent + " · " + error.localizedDescription) }
            }
        }
        return result
    }
}
