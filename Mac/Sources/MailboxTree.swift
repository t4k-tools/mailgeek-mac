import Foundation

enum SpamScope: String, Codable { case sender, domain }

struct SpamRule: Codable, Identifiable {
    let id: UUID
    let account: UUID
    let host: String
    let port: Int
    let user: String
    let scope: SpamScope
    let value: String
    let blocked: Bool
    init(profile: Profile, sender: String, scope: SpamScope, blocked: Bool) {
        id = UUID(); account = profile.id; host = profile.popHost.lowercased()
        port = profile.popPort; user = profile.popUser
        self.scope = scope; self.blocked = blocked
        value = scope == .sender ? sender : String(sender.split(separator:"@").last ?? "")
    }
    func belongs(to p: Profile) -> Bool {
        account == p.id && host == p.popHost.lowercased() && port == p.popPort && user == p.popUser
    }
    func matches(_ sender: String) -> Bool {
        scope == .sender ? value == sender : value == sender.split(separator:"@").last.map(String.init)
    }
    static func sender(_ from: String) -> String? {
        if let addresses = try? mailboxList(from) { return addresses.count == 1 ? addresses[0].lowercased() : nil }
        // Intestazione già decodificata: il nome può contenere virgole non quotate.
        // Vale soltanto un unico indirizzo tra parentesi angolari.
        let source = from as NSString
        let found = angleAddress.matches(in:from,range:NSRange(location:0,length:source.length))
        guard found.count == 1, let address = try? mailbox(source.substring(with:found[0].range(at:1))) else { return nil }
        return address.lowercased()
    }
    private static let angleAddress = try! NSRegularExpression(pattern:#"<([^<>\s]+@[^<>\s]+)>"#)
    static func decision(_ from: String, profile: Profile, rules: [SpamRule]) -> Bool? {
        guard let sender = sender(from) else { return nil }
        let matches = rules.filter { $0.belongs(to:profile) && $0.matches(sender) }
        return matches.last(where: { $0.scope == .sender })?.blocked ?? matches.last?.blocked
    }
    static func cleanSubject(_ subject: String) -> String {
        subject.replacingOccurrences(of:#"^(?:\s*\*\*\*SPAM\*\*\*\s*)+"#,with:"",options:[.regularExpression,.caseInsensitive])
    }
}

enum MailboxKind: String, CaseIterable, Codable {
    case inbox = "Posta in arrivo", important = "Importanti", sent = "Inviati", drafts = "Bozze"
    case starred = "Speciali", all = "Tutti i messaggi", archive = "Archivio", junk = "Spam", trash = "Cestino"

    static let primaryIMAP: [Self] = [.inbox, .starred, .sent, .drafts, .archive, .junk, .trash]
    var imapTitle: String {
        switch self {
        case .sent: return "Posta inviata"
        case .junk: return "Posta indesiderata"
        default: return rawValue
        }
    }

    var icon: String {
        switch self {
        case .inbox: return "tray"
        case .important: return "chevron.right.2"
        case .sent: return "paperplane"
        case .drafts: return "doc"
        case .starred: return "star"
        case .all: return "tray.2"
        case .archive: return "archivebox"
        case .junk: return "exclamationmark.octagon"
        case .trash: return "trash"
        }
    }
    static let local: [Self] = [.inbox,.sent,.drafts,.all,.junk,.trash]
    static func named(_ name: String) -> Self? {
        switch name.lowercased() {
        case "inbox","posta in arrivo": return .inbox
        case "important","importanti": return .important
        case "sent","sent items","sent mail","posta inviata","inviati": return .sent
        case "drafts","bozze": return .drafts
        case "starred","speciali": return .starred
        case "all mail","tutti i messaggi": return .all
        case "archive","archivio": return .archive
        case "spam","junk","posta indesiderata": return .junk
        case "trash","deleted items","cestino": return .trash
        default: return nil
        }
    }
}

extension IMAPFolder {
    // Ordine della ricerca globale: prima le cartelle dove la posta si trova più spesso,
    // Spam e Cestino per ultimi. A parità di rango resta l'ordine ricevuto.
    static func searchOrder(_ folders: [IMAPFolder]) -> [IMAPFolder] {
        func rank(_ box: IMAPFolder) -> Int {
            guard let kind = box.kind else { return 3 }
            switch kind {
            case .inbox: return 0
            case .sent: return 1
            case .archive: return 2
            case .important, .starred: return 3
            case .all: return 4
            case .drafts: return 5
            case .junk: return 6
            case .trash: return 7
            }
        }
        return folders.enumerated().sorted { (rank($0.element),$0.offset) < (rank($1.element),$1.offset) }.map(\.element)
    }
}

// La copia locale delle cartelle vale soltanto per lo stesso server e utente IMAP.
struct MailboxSnapshot: Codable {
    let host: String
    let port: Int
    let user: String
    let folders: [IMAPFolder]
    init(_ profile: Profile, folders: [IMAPFolder]) {
        host = profile.popHost.lowercased(); port = profile.popPort; user = profile.popUser
        self.folders = folders
    }
    func matches(_ profile: Profile) -> Bool {
        !profile.isDraft && profile.usesIMAP && host == profile.popHost.lowercased() &&
            port == profile.popPort && user == profile.popUser
    }
}

struct MailboxNode: Identifiable {
    let id: String
    let title: String
    let kind: MailboxKind?
    let selectable: Bool
    var children: [Self]

    static func primaryFolders(_ folders: [IMAPFolder]) -> [Self] {
        func priority(_ box: IMAPFolder) -> (Int, Int, String) {
            let rank = box.name.uppercased() == "INBOX" ? 0 : (box.specialUse == nil ? 2 : 1)
            let depth = box.delimiter.map { box.name.components(separatedBy: $0).count } ?? 1
            return (rank, depth, box.name)
        }
        let byRole = Dictionary(grouping: folders, by: \.kind)
        return MailboxKind.primaryIMAP.compactMap { kind in
            guard let box = byRole[kind]?.min(by: { priority($0) < priority($1) }) else { return nil }
            return Self(id: box.name, title: kind.imapTitle, kind: kind, selectable: true, children: [])
        }
    }

    static func sections(_ folders: [IMAPFolder]) -> (primary: [Self], personal: [Self]) {
        let primary = primaryFolders(folders)
        let primaryIDs = Set(primary.map(\.id))
        return (primary, personalTree(folders.filter { !primaryIDs.contains($0.name) }))
    }

    private static func personalTree(_ folders: [IMAPFolder]) -> [Self] {
        var listed = [String:IMAPFolder](), parts = [String:String](), children = [String:Set<String>]()
        for box in folders {
            listed[box.name] = box
            let components = box.delimiter.map { box.name.components(separatedBy: $0) } ?? [box.name]
            var parent = ""
            for (i, label) in components.enumerated() {
                let key = components.prefix(i+1).joined(separator: box.delimiter ?? "")
                guard !key.isEmpty else { continue }
                parts[key] = label
                children[parent, default: []].insert(key)
                parent = key
            }
        }
        func nodes(_ parent: String) -> [Self] {
            (children[parent] ?? []).flatMap { key -> [Self] in
                let box = listed[key], leaf = IMAPFolder(name: parts[key] ?? key).title
                let nested = nodes(key)
                if parent.isEmpty, box == nil, ["[gmail]","[google mail]"].contains(key.lowercased()) { return nested }
                let kind = box?.kind.flatMap { MailboxKind.primaryIMAP.contains($0) ? nil : $0 }
                return [Self(id:key,title:kind?.rawValue ?? leaf,kind:kind,selectable:box != nil,children:nested)]
            }.sorted {
                let l = $0.kind.flatMap { MailboxKind.allCases.firstIndex(of:$0) } ?? Int.max
                let r = $1.kind.flatMap { MailboxKind.allCases.firstIndex(of:$0) } ?? Int.max
                return l == r ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : l < r
            }
        }
        return nodes("")
    }
}
