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
    static func parse(_ header: String) -> Date? {
        let stamp = header.components(separatedBy:" (")[0]
        return readers.lazy.compactMap { $0.date(from:stamp) }.first
    }
}

extension MailSearch {
    static func localResults(_ query: Self, root: URL?, drafts: [Draft], profiles: [Profile]) throws -> (rows:[Row],issues:[String]) {
        var rows = [Row](), issues = [String]()
        let account = profiles.first { $0.id == query.account }
        if let root = root?.standardizedFileURL.resolvingSymlinksInPath() {
            do {
                try visitArchiveFiles(root) { file in
                    if query.account != nil {
                        let group = file.resolvingSymlinksInPath().pathComponents.dropFirst(root.pathComponents.count).first
                        let names = [account?.archiveGroup, account?.legacyName, account?.name].compactMap { $0 }
                        guard let group, names.contains(where:{ $0.caseInsensitiveCompare(group) == .orderedSame }) else { return }
                    }
                    do {
                        let mail = Letter(try Data(contentsOf:file))
                        var row = Row(file.path,mail,url:file)
                        if query.localMatch(mail,row:&row) { rows.append(row) }
                    } catch { issues.append(file.lastPathComponent + " · " + error.localizedDescription) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { issues.append("Archivio locale · " + error.localizedDescription) }
        }
        for draft in drafts where query.account == nil || query.account == draft.senderID {
            let from = profiles.first { $0.id == draft.senderID }?.address ?? ""
            if query.matches(date:draft.modified,sender:from,hasAttachments:!draft.attachments.isEmpty,content:{
                [from,draft.to,draft.subject,draft.outgoingBody].joined(separator:"\n")
            }) {
                var row = Row(draft.id.uuidString,Letter(Data()))
                row.draftID = draft.id; row.subject = draft.subject.isEmpty ? "(Senza oggetto)" : draft.subject
                row.from = from; row.sentAt = draft.modified; row.date = draft.modified.formatted()
                row.hasAttachments = !draft.attachments.isEmpty
                rows.append(row)
            }
        }
        return (rows,issues)
    }
}
