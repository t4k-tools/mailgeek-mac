import AppKit
import SwiftUI
import UniformTypeIdentifiers

func choose(_ title: String, directory: Bool) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title; panel.canChooseDirectories = directory; panel.canChooseFiles = !directory
    if !directory { panel.allowedContentTypes = [UTType(filenameExtension: "ini") ?? .data] }
    return panel.runModal() == .OK ? panel.url : nil
}

enum Folder: Hashable {
    case drafts, archive(String?), local(String,MailboxKind), inbox(UUID), mailbox(UUID,String), unified, globalSearch
    var combinesMail: Bool { self == .unified || self == .globalSearch }
}

struct UndoMailboxMove {
    let profile: Profile
    let original: String
    let destination: String
    let movedID: String
    func matches(_ current: Profile) -> Bool {
        current.id == profile.id && current.usesIMAP && current.popHost == profile.popHost &&
            current.popPort == profile.popPort && current.popUser == profile.popUser
    }
}

@MainActor final class Store: ObservableObject {
    @Published private(set) var lastMove: UndoMailboxMove?
    @Published private(set) var moving = false
    @Published private(set) var conversationRevision = 0
    private var delivering = Set<UUID>()
    let shelf: DraftShelf
    @Published private(set) var drafts = [Draft]()
    @Published private(set) var unreadableDraftCount = 0
    @Published private(set) var senderIssues = [String]()
    @Published private(set) var signatures = [MailSignature]()
    @Published var profiles: [Profile] = []
    @Published var root: URL?
    @Published var folder = Folder.archive(nil)
    @Published var archived = [Row]()
    @Published var inbox = [Row]()
    @Published var expandedGroups = Set<String>()
    @Published var expandedAccounts = Set<UUID>()
    @Published var mailboxes = [UUID:[IMAPFolder]]()
    @Published var selected: String?
    @Published private(set) var receivedFiles = [MailFile]()
    @Published var raw: Data? {
        didSet { if raw == nil { formattedBody = nil; if !receivedFiles.isEmpty { receivedFiles = [] } } }
    }
    @Published private(set) var formattedBody: HTMLMail?
    @Published var query = MailSearch()
    @Published private(set) var appliedQuery: MailSearch?
    @Published private(set) var collecting = false
    @Published private(set) var collectionNote = ""
    private var collectionTask: Task<Void,Never>?
    @Published var search = ""
    @Published var status = ""
    @Published var error: String?
    @Published var busy = false
    @Published var scanning = false
    @Published var total = 0
    @Published var limit = 50
    private var archiveRequest = UUID(), request = UUID(), reading = UUID()

    private let openIMAP: (Profile, Secrets?) throws -> IMAP
    private let defaults: UserDefaults
    private(set) var sessionPasswords = [UUID:Secrets]()
    init(defaults: UserDefaults = .standard, shelf: DraftShelf = .standard, appDirectory: URL = Bundle.main.bundleURL.deletingLastPathComponent(),
         openIMAP: @escaping (Profile, Secrets?) throws -> IMAP = connectIMAP) {
        self.openIMAP = openIMAP
        self.shelf = shelf
        self.defaults = defaults
        if let d = defaults.data(forKey: "profiles") {
            do { profiles = try JSONDecoder().decode([Profile].self, from: d) }
            catch { self.error = "Impossibile leggere i profili salvati." }
        }
        if let data = defaults.data(forKey:"signatures") {
            do { signatures = try JSONDecoder().decode([MailSignature].self,from:data) }
            catch { self.error = "Impossibile leggere le firme salvate." }
        }
        let adjacent = appDirectory.appendingPathComponent("Save", isDirectory: true)
        if let path = defaults.string(forKey: "archive") { root = URL(fileURLWithPath: path, isDirectory: true) }
        else if FileManager.default.fileExists(atPath: adjacent.path) { root = adjacent }
        if profiles.isEmpty && error == nil && !defaults.bool(forKey: "removedLastProfile") {
            var directories = [appDirectory]
            if let root, root.lastPathComponent.caseInsensitiveCompare("Save") == .orderedSame {
                directories.append(root.deletingLastPathComponent())
            }
            if let ini = directories.lazy.compactMap(Self.profileFile(in:)).first {
                do {
                    try importProfiles(from:ini,asDrafts:true)
                } catch { self.error = "Recupero dei profili MailGeek: " + error.localizedDescription }
            }
        }
        reloadDrafts()
        if let root { scan(root) }
    }
    private static func profileFile(in directory: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        for name in ["mailgeek.INI", "POPCORN.INI"] {
            if let file = files.first(where: {
                $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
                FileManager.default.isReadableFile(atPath: $0.path)
            }) { return file }
        }
        return nil
    }
    var profile: Profile? {
        switch folder {
        case .unified,.globalSearch:
            guard let account = selectedRow?.origin?.account else { return nil }
            return profiles.first { $0.id == account && !$0.isDraft }
        case .archive,.local,.drafts: return nil
        case .inbox(let id), .mailbox(let id,_): return profiles.first { $0.id == id }
        }
    }
    var selectedRow: Row? {
        guard let selected else { return nil }
        return inbox.first { $0.id == selected }
    }
    var selectedKey: String? { folder.combinesMail ? selectedRow?.messageKey : selected }
    var selectedDraft: Draft? {
        let id = folder == .drafts ? selected.flatMap(UUID.init(uuidString:)) : selectedRow?.draftID
        return drafts.first { $0.id == id }
    }
    func prepareReplySender(_ draft: inout Draft) {
        guard let profile else { return }
        draft.senderID = profile.id
        draft.useSignature(of:profile,from:signatures)
    }
    var mailboxName: String {
        if folder.combinesMail, let name = selectedRow?.origin?.name { return name }
        if case .mailbox(_,let name) = folder { return name }
        return "INBOX"
    }
    func saveProfiles(_ all: [Profile]) throws {
        defaults.set(try JSONEncoder().encode(all), forKey: "profiles")
        if let move = lastMove, !all.contains(where: { move.matches($0) }) { lastMove = nil }
        profiles = all
        if folder.combinesMail { refresh() }
    }
    func deleteProfile(_ id: UUID, removeSecrets: (UUID) throws -> Void = Secrets.remove) throws {
        guard let removed = profiles.first(where: { $0.id == id }) else { return }
        let remaining = profiles.filter { $0.id != id }
        let encoded = try JSONEncoder().encode(remaining)
        if removed.hasStoredPasswords != false { try removeSecrets(id) }
        if remaining.isEmpty { defaults.set(true, forKey: "removedLastProfile") }
        defaults.set(encoded, forKey: "profiles")
        if profile?.id == id { select(.archive(nil)) }
        if lastMove?.profile.id == id { lastMove = nil }
        profiles = remaining
        sessionPasswords.removeValue(forKey: id)
        expandedAccounts.remove(id)
        mailboxes[id] = nil
        if folder.combinesMail { refresh() }
        status = "Profilo eliminato."
    }
    private func persistSignatures(_ values: [MailSignature]) throws {
        defaults.set(try JSONEncoder().encode(values),forKey:"signatures")
        signatures = values
    }
    func saveSignature(_ value: MailSignature) throws {
        var value = value
        value.name = value.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.name.isEmpty, !value.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw MailError("Inserisci il nome e il testo della firma.")
        }
        var values = signatures
        if let i = values.firstIndex(where:{ $0.id == value.id }) { values[i] = value }
        else { values.append(value) }
        try persistSignatures(values)
    }
    func deleteSignature(_ id: UUID) throws {
        var values = profiles
        for i in values.indices where values[i].signatureID == id {
            values[i].signatureID = nil
            values[i].signatureBelowQuote = false
        }
        try saveProfiles(values)
        try persistSignatures(signatures.filter { $0.id != id })
    }
    private func reloadDrafts() {
        do {
            let result = try shelf.load()
            drafts = result.drafts
            unreadableDraftCount = result.unreadable
            if folder == .drafts, let selected, !drafts.contains(where: { $0.id.uuidString == selected }) {
                self.selected = nil
            }
        } catch {
            self.error = "Lettura bozze locali: " + error.localizedDescription
        }
    }
    func saveDraft(_ input: Draft) throws {
        var draft = input
        draft.modified = Date()
        let previous = drafts.first { $0.id == draft.id }
        try shelf.save(draft)
        for file in previous?.attachments ?? [] where !draft.attachments.contains(file) {
            try? shelf.removeAttachment(file,from:draft.id)
        }
        drafts.removeAll { $0.id == draft.id }
        drafts.insert(draft,at:0)
    }
    func removeDraft(_ id: UUID) throws {
        try shelf.remove(id)
        drafts.removeAll { $0.id == id }
        if folder == .globalSearch {
            inbox.removeAll { $0.draftID == id }
            total = inbox.count
        }
        if selected == id.uuidString && (folder == .drafts || folder == .globalSearch) { selected = nil }
    }
    // Copia solo i file scelti per l'inoltro e salva una bozza recuperabile al riavvio.
    func prepareForward(_ input: Draft, files: [MailFile]) async throws -> Draft {
        var draft = input
        var copied = [DraftAttachment]()
        do {
            for file in files {
                let id = draft.id
                let item = try await Task.detached { [shelf] in try shelf.attach(file,to:id) }.value
                copied.append(item)
            }
            draft.attachments += copied
            try saveDraft(draft)
            return draft
        } catch {
            for item in copied { try? shelf.removeAttachment(item,from:draft.id) }
            throw error
        }
    }
    func deliver(_ input: Draft, profile p: Profile,
                 smtp: ((Profile,[String],String) throws -> Void)? = nil,
                 copy: ((Profile,String,String,Bool) throws -> Void)? = nil) async throws {
        guard delivering.insert(input.id).inserted else { throw MailError("Operazione già in corso per questo messaggio.") }
        defer { delivering.remove(input.id) }
        var draft = drafts.first { $0.id == input.id && $0.submitted } ?? input
        let retryCopy = draft.submitted
        let session = sessionPasswords[p.id]
        let send = smtp ?? { try submitSMTP($0,recipients:$1,message:$2,session:session) }
        let archiveSent = copy ?? { try copySent($0,folder:$1,message:$2,retry:$3,session:session) }
        if retryCopy && draft.senderID != p.id { throw MailError("Per la copia serve il profilo originale.") }
        if retryCopy, draft.copyFolder != nil {
            guard let account = draft.copyAccount else {
                throw MailError("Messaggio già inviato. Il server originale non è registrato in questa vecchia bozza. Usa «Salva messaggio inviato…» per recuperare la copia senza rispedire la mail.")
            }
            guard account.matches(p) else {
                throw MailError("Messaggio già inviato. Il server o l’utente di ricezione è cambiato: ripristina il profilo originale per completare la copia, oppure usa «Salva messaggio inviato…».")
            }
        }
        if !retryCopy {
            let recipients = try mailboxList(draft.to)
            let message = try await Task.detached { [shelf] in
                try makeMessage(from:p.address,to:recipients,subject:input.subject,body:input.outgoingBody,attachments:shelf.files(input),replyReferences:input.replyReferences)
            }.value
            draft.senderID = p.id
            draft.copyFolder = p.usesIMAP ? p.sentMailbox : nil
            draft.copyAccount = draft.copyFolder == nil ? nil : SentCopyAccount(p)
            try shelf.keepMessage(message,id:draft.id)
            draft.transmitting = true
            try saveDraft(draft)
            do { try await Task.detached { try send(p,recipients,message) }.value }
            catch {
                draft.transmitting = error is SMTPDeliveryUncertain
                try saveDraft(draft)
                throw error
            }
            draft.transmitting = false
            draft.submitted = true
            try saveDraft(draft)
        }
        if let folder = draft.copyFolder {
            let message = try shelf.message(draft.id)
            do { try await Task.detached { try archiveSent(p,folder,message,retryCopy) }.value }
            catch { throw MailError("Messaggio già inviato. Copia in Inviati da completare: " + error.localizedDescription) }
        }
        try removeDraft(draft.id)
        conversationRevision += 1
        status = draft.copyFolder == nil ? "Messaggio accettato dal server SMTP." : "Messaggio inviato e copiato nella cartella scelta."
    }
    func senders(readSecrets: (UUID) throws -> Secrets = Secrets.read) throws -> [Profile] {
        senderIssues = []
        return profiles.filter { p in
            guard !p.isDraft && p.hasSMTPSettings else { return false }
            if !p.smtpAuth { return true }
            if p.sessionPasswordsOnly == true { return sessionPasswords[p.id]?.smtp.isEmpty == false }
            if let ready = p.smtpConfigured { return ready }
            // Older profiles predate the configuration flag.
            do { return try !readSecrets(p.id).smtp.isEmpty }
            catch {
                senderIssues.append("«" + p.displayName + "»: password non accessibile. Riapri il profilo per sbloccare il Portachiavi o usare una password di sessione.")
                return false
            }
        }
    }
    func store(_ input: Profile, secrets: Secrets, previous: Secrets?, asDraft: Bool, sessionOnly: Bool = false,
               writeSecrets: (Secrets, UUID) throws -> Void = { try $0.save($1) }) throws {
        var p = input
        if let id = p.signatureID, !signatures.contains(where:{ $0.id == id }) {
            p.signatureID = nil
            p.signatureBelowQuote = false
        }
        p.draft = asDraft
        let canSend = p.hasSMTPSettings && (!p.smtpAuth || !secrets.smtp.isEmpty)
        let canReceive = p.hasIncomingSettings && !secrets.pop.isEmpty
        p.sessionPasswordsOnly = sessionOnly ? true : nil
        if !sessionOnly && previous == nil && (!secrets.pop.isEmpty || !secrets.smtp.isEmpty) {
            throw MailError("Per usare le password inserite scegli la modalità di sessione, oppure sblocca il Portachiavi e riapri il profilo.")
        }
        if sessionOnly {
            p.smtpConfigured = nil
            if !profiles.contains(where: { $0.id == p.id }) { p.hasStoredPasswords = false }
        } else if previous != nil {
            p.smtpConfigured = canSend
            p.hasStoredPasswords = !secrets.pop.isEmpty || !secrets.smtp.isEmpty
        } else {
            // Metadata can be edited while Keychain is locked. Recheck credentials on first use.
            p.smtpConfigured = nil
        }
        if !asDraft {
            guard !p.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MailError("Dai un nome al profilo.") }
            guard canReceive || canSend || (!sessionOnly && previous == nil && !input.isDraft) else { throw MailError("Completa la ricezione o l’invio per attivare il profilo. Puoi anche salvarlo come bozza.") }
        }
        if !sessionOnly, let previous, input.sessionPasswordsOnly == true || secrets.pop != previous.pop || secrets.smtp != previous.smtp {
            try writeSecrets(secrets, p.id)
        }
        var all = profiles
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        try saveProfiles(all)
        sessionPasswords[p.id] = sessionOnly ? secrets : nil
        mailboxes[p.id] = nil
        if asDraft || !canReceive {
            expandedAccounts.remove(p.id)
            if profile?.id == p.id { select(.archive(nil)) }
            status = asDraft ? "Bozza del profilo salvata." : "Profilo salvato."
        } else {
            expandedAccounts.insert(p.id)
            select(.inbox(p.id))
        }
    }
    func importINI() {
        guard let file = choose("Importa profili da INI", directory: false) else { return }
        do { try importProfiles(from:file) }
        catch { self.error = error.localizedDescription }
    }
    func importProfiles(from file: URL, asDrafts: Bool = false) throws {
        let directory = file.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("Save/Sign",isDirectory:true)
        var library = signatures, missing = 0, linked = 0
        let files = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles])) ?? []
        let records = Profile.imported(try Data(contentsOf:file),source:file) { path in
            let name = path.trimmingCharacters(in:CharacterSet(charactersIn:"\"")).replacingOccurrences(of:"\\",with:"/").components(separatedBy:"/").last ?? ""
            guard let url = files.first(where:{ $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }),
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
                  (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { missing += 1; return nil }
            if let prior = library.first(where:{ $0.sourcePath == url.standardizedFileURL.path }) { return prior.id }
            guard let body = try? MailSignature.text(from:url), !body.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { missing += 1; return nil }
            let value = MailSignature(name:url.deletingPathExtension().lastPathComponent,text:body,sourcePath:url.standardizedFileURL.path)
            library.append(value)
            return value.id
        }
        guard !records.isEmpty else { throw MailError("Il file non contiene sezioni Profile di MailGeek.") }
        var all = profiles, count = 0
        var matched = Set<UUID>()
        for p in records {
            // Una scheda esistente può corrispondere a una sola sezione della stessa importazione.
            let i = all.firstIndex { !matched.contains($0.id) && $0.legacyID == p.legacyID && p.legacyID != nil }
                ?? all.firstIndex { !matched.contains($0.id) && $0.isFromRenamedINI(of:p) }
                ?? all.firstIndex { !matched.contains($0.id) && $0.legacyID == nil && $0.name == p.name && $0.popUser == p.popUser && $0.popHost == p.popHost }
            if let i {
                matched.insert(all[i].id)
                all[i].legacyID = p.legacyID
                all[i].legacyName = p.legacyName
                all[i].archiveGroup = p.archiveGroup
                if all[i].signatureID == nil && all[i].signatureBelowQuote == nil, let id = p.signatureID {
                    all[i].signatureID = id
                    all[i].signatureBelowQuote = p.signatureBelowQuote
                    linked += 1
                }
            } else {
                var added = p
                if asDrafts { added.draft = true }
                all.append(added); count += 1
                matched.insert(added.id)
                if p.signatureID != nil { linked += 1 }
            }
        }
        let used = Set(all.compactMap(\.signatureID))
        try persistSignatures(library.filter { used.contains($0.id) || signatures.contains($0) })
        try saveProfiles(all)
        status = "\(count) profili aggiunti. Firme associate: \(linked)."
        if missing > 0 { status += " File firma mancanti o illeggibili per \(missing) profili." }
    }
    func profiles(forArchiveGroup group: String) -> [Profile] {
        profiles.filter { p in
            [p.name,p.legacyName,p.archiveGroup].compactMap { $0 }.contains { $0.caseInsensitiveCompare(group) == .orderedSame }
        }
    }
    func toggleGroup(_ group: String) {
        if expandedGroups.remove(group) == nil {
            expandedGroups.insert(group)
            select(.archive(group))
        }
    }
    func toggleAccount(_ p: Profile) {
        if expandedAccounts.remove(p.id) == nil {
            expandedAccounts.insert(p.id)
            select(.inbox(p.id))
        }
    }
    func select(_ f: Folder) {
        collectionTask?.cancel(); collecting = false; collectionNote = ""
        request = UUID(); reading = UUID(); busy = false; folder = f; selected = nil; raw = nil
        search = ""; status = ""; inbox = []; total = 0; limit = 50
        if profile != nil || f.combinesMail { refresh() }
    }
    func openArchive() {
        if let dir = choose("Scegli la cartella Save o un archivio di messaggi", directory: true) {
            select(.archive(nil)); scan(dir)
        }
    }
    func scan(_ dir: URL) {
        let token = UUID(); archiveRequest = token; scanning = true
        Task {
            do {
                let rows = try await Task.detached { try archiveRows(dir) }.value
                guard token == archiveRequest else { return }
                root = dir; archived = rows
                defaults.set(dir.path, forKey: "archive")
            } catch { if token == archiveRequest { self.error = error.localizedDescription } }
            if token == archiveRequest { scanning = false }
        }
    }
    func group(_ row: Row) -> String? {
        guard let root, let path = row.url?.deletingLastPathComponent().standardizedFileURL.path else { return nil }
        let base = root.standardizedFileURL.path
        guard path != base else { return nil }
        return String(path.dropFirst(base.count + (base == "/" ? 0 : 1)))
    }
    var archivePaths: [String] { Array(Set(archived.compactMap(group))).sorted() }
    var groups: [String] { Array(Set(archivePaths.compactMap { $0.split(separator: "/").first.map(String.init) })).sorted() }
    func localRows(in groupName: String, kind: MailboxKind = .all) -> [Row] {
        archived.filter { row in
            guard let path = group(row), path == groupName || path.hasPrefix(groupName + "/") else { return false }
            if kind == .all { return true }
            if path != groupName {
                let first = path.dropFirst(groupName.count+1).split(separator: "/").first
                return first.map { MailboxKind.named(String($0)) } == kind
            }
            guard kind == .drafts, let name = row.url?.lastPathComponent.lowercased() else { return false }
            // Recognize current saves and existing archive filenames without renaming mail.
            return ["mailgeekautosave -", "popcornautosave -"].contains(where: name.hasPrefix)
        }
    }
    var visible: [Row] {
        let rows: [Row]
        switch folder {
        case .archive(let group): rows = group.map { localRows(in:$0) } ?? archived
        case .local(let group,let kind): rows = localRows(in:group,kind:kind)
        case .drafts:
            rows = drafts.map { draft in
                var row = Row(draft.id.uuidString,Letter(Data()))
                row.subject = draft.subject.isEmpty ? "(Senza oggetto)" : draft.subject
                row.from = draft.to; row.date = draft.modified.formatted()
                row.hasAttachments = !draft.attachments.isEmpty
                return row
            }
        case .globalSearch: return inbox
        case .unified,.inbox,.mailbox: rows = inbox
        }
        guard !search.isEmpty else { return rows }
        return rows.filter { $0.subject.localizedCaseInsensitiveContains(search) || $0.from.localizedCaseInsensitiveContains(search) || $0.date.localizedCaseInsensitiveContains(search) }
    }
    func remote<T>(_ p: Profile, token: UUID = UUID(), _ operation: @escaping (Incoming) throws -> T, done: @escaping (T) -> Void) {
        request = token; busy = true; status = "Connessione a " + p.popHost + "…"
        Task {
            do {
                let result = try await withIncoming(p, operation)
                guard request == token else { return }
                status = ""; done(result)
            } catch { if request == token { status = ""; self.error = error.localizedDescription } }
            if request == token { busy = false }
        }
    }
    private func withIncoming<T>(_ p: Profile, _ operation: @escaping (Incoming) throws -> T) async throws -> T {
        if let issue = p.incomingSettingsIssue { throw MailError(issue) }
        if p.usesIMAP { return try await withIMAP(p) { try operation(.imap($0)) } }
        let session = sessionPasswords[p.id]
        let task = Task.detached {
            try Task.checkCancellation()
            let secret = try Secrets.forProfile(p,session:session)
            guard !secret.pop.isEmpty else { throw MailError("Inserisci la password di ricezione nel profilo.") }
            let wire = try TLSWire(host:p.popHost,port:p.popPort)
            return try operation(.pop(POP(wire,user:p.popUser,password:secret.pop)))
        }
        return try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
    }
    func refresh(more: Bool = false) {
        if folder.combinesMail { collect(more:more); return }
        if folder == .drafts { reloadDrafts(); return }
        guard let p = profile else { if let root { scan(root) }; return }
        let n = more ? limit + 50 : limit
        let name = mailboxName
        let token = UUID()
        remote(p, token: token, { session -> (rows: [Row], total: Int) in
            switch session {
            case .imap(let client):
                let folders = try client.folders()
                DispatchQueue.main.async {
                    if self.request == token { self.mailboxes[p.id] = folders }
                }
                return try client.list(name, limit: n)
            case .pop(let client): return try client.list(limit: n)
            }
        }) { result in
            self.limit = n; self.total = result.total; self.inbox = result.rows
            if !result.rows.contains(where: { $0.id == self.selected }) { self.selected = nil; self.raw = nil }
            if self.selected != nil { self.conversationRevision += 1 }
            self.status = "\(result.rows.count) di \(result.total) messaggi sul server"
        }
    }
    func read(_ id: String?) {
        raw = nil
        let token = UUID(); reading = token
        guard let id, let row = visible.first(where: { $0.id == id }) else { return }
        func display(_ data: Data) {
            guard self.reading == token && self.selected == id else { return }
            Task {
                let (files,formatted) = await Task.detached { let mail = Letter(data); return (mail.attachments(),mail.formattedBody) }.value
                guard self.reading == token && self.selected == id else { return }
                self.formattedBody = formatted
                self.receivedFiles = files
                self.raw = data
                if let i = self.inbox.firstIndex(where:{ $0.id == id }) { self.inbox[i].hasAttachments = !files.isEmpty }
                if let i = self.archived.firstIndex(where:{ $0.id == id }) { self.archived[i].hasAttachments = !files.isEmpty }
            }
        }
        if let url = row.url {
            Task {
                do {
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    display(data)
                } catch { if reading == token { self.error = error.localizedDescription } }
            }
        } else if let p = profile {
            let name = mailboxName
            remote(p, { client in
                switch client {
                case .imap(let c): return try c.read(row.messageKey, folder: name)
                case .pop(let c): return try c.act(uid: row.messageKey, delete: false)
                }
            }) { data in
                display(data)
            }
        }
    }
    func trashArchivedMessage(trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        guard !scanning, profile == nil, folder != .drafts,
              let root, let selected, let file = visible.first(where: { $0.id == selected })?.url else { return }
        let relative = file.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count)
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        guard !relative.isEmpty,
              root.standardizedFileURL.resolvingSymlinksInPath().pathComponents + relative == resolved.pathComponents,
              ["txt", "eml"].contains(resolved.pathExtension.lowercased()),
              (try resolved.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw MailError("Il file del messaggio è cambiato. Aggiorna l’archivio.")
        }
        try trash(file)
        reading = UUID()
        self.selected = nil
        raw = nil
        archived.removeAll { $0.id == selected }
        if folder == .globalSearch { inbox.removeAll { $0.id == selected }; total = inbox.count }
        status = "Messaggio spostato nel Cestino del Mac."
    }
    func primaryMailbox(_ kind: MailboxKind) -> String? {
        guard let p = profile, p.usesIMAP else { return nil }
        return MailboxNode.primaryFolders(mailboxes[p.id] ?? []).first { $0.kind == kind }?.id
    }
    var inTrash: Bool {
        primaryMailbox(.trash) == mailboxName
    }
    func conversationFolders(for p: Profile) -> [String] {
        var seen = Set<String>()
        return ([mailboxName, "INBOX"] + [p.sentMailbox, primaryMailbox(.sent)].compactMap { $0 })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    func withIMAP<T>(_ p: Profile, _ operation: @escaping (IMAP) throws -> T) async throws -> T {
        let session = sessionPasswords[p.id]
        let task = Task.detached { [openIMAP] in
            try Task.checkCancellation()
            let client = try openIMAP(p, session)
            defer { client.logout() }
            return try operation(client)
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    func deleteRemote() {
        guard !moving, let id = selected, let key = selectedKey, let p = profile, !p.usesIMAP || inTrash else { return }
        let name = mailboxName
        remote(p, { client in
            switch client {
            case .imap(let c): try c.delete(key, folder: name)
            case .pop(let c): _ = try c.act(uid: key, delete: true)
            }
        }) { _ in
            self.inbox.removeAll { $0.id == id }; self.total = max(0,self.total-1)
            self.selected = nil; self.raw = nil; self.status = "Messaggio eliminato dal server."
        }
    }
    func toggleRead() {
        guard let id = selected, let key = selectedKey, let p = profile, let unread = inbox.first(where: { $0.id == id })?.unread else { return }
        let name = mailboxName
        remote(p, { client in
            if case .imap(let c) = client { try c.mark(key, folder: name, seen: unread) }
        }) { _ in
            if let i = self.inbox.firstIndex(where: { $0.id == id }) { self.inbox[i].unread = !unread }
        }
    }
    func move(to destination: String) {
        guard !moving, let id = selectedKey, let p = profile, p.usesIMAP, destination != mailboxName else { return }
        performMove(profile: p, id: id, from: mailboxName, to: destination, undo: false)
    }
    func undoMove() {
        guard !moving, let move = lastMove, let current = profiles.first(where: move.matches) else { return }
        performMove(profile: current, id: move.movedID, from: move.destination, to: move.original, undo: true)
    }
    private func performMove(profile p: Profile, id: String, from: String, to: String, undo: Bool) {
        moving = true
        Task {
            defer { moving = false }
            do {
                let movedID = try await withIMAP(p) { try $0.move(id, folder: from, to: to) }
                let receipt = movedID.map { UndoMailboxMove(profile:p, original:from, destination:to, movedID:$0) }
                if let receipt, !profiles.contains(where: receipt.matches) { return }
                lastMove = undo ? nil : receipt
                if folder.combinesMail { refresh() }
                else if profile?.id == p.id {
                    if mailboxName == from {
                        if selected == id { selected = nil; raw = nil }
                        if inbox.contains(where: { $0.id == id }) {
                            inbox.removeAll { $0.id == id }; total = max(0,total - 1)
                        }
                    }
                    if mailboxName == to || (mailboxName == from && busy) { refresh() }
                }
                let destination = IMAPFolder(name: to).title
                status = undo ? "Messaggio ripristinato." : "Messaggio spostato in " + destination + "."
                if !undo && movedID == nil { status += " Per ripristinarlo, apri la cartella e scegli Messaggio → Sposta in." }
            } catch { self.error = error.localizedDescription }
        }
    }
    func exportAttachment(_ attachment: MailFile) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = MailFile.safeName(attachment.name)
        if panel.runModal() == .OK, let url = panel.url {
            do { try attachment.bytes.write(to:url,options:.atomic) } catch { self.error = error.localizedDescription }
        }
    }
    func export() {
        guard let raw else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Messaggio.eml"
        if panel.runModal() == .OK, let url = panel.url {
            do { try raw.write(to: url, options: .atomic) } catch { self.error = error.localizedDescription }
        }
    }
    // Esporta la copia esatta già trasmessa, anche se il profilo originale è stato modificato.
    func exportSentMessage(_ draft: Draft) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Messaggio inviato.eml"
        if panel.runModal() == .OK, let url = panel.url {
            do { try Data(shelf.message(draft.id).utf8).write(to:url,options:.atomic) }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension Store {
    func submitSearch() {
        var normalized = query
        normalized.text = normalized.text.trimmingCharacters(in:.whitespacesAndNewlines)
        normalized.sender = normalized.sender.trimmingCharacters(in:.whitespacesAndNewlines)
        do { try normalized.validate() }
        catch { self.error = error.localizedDescription; return }
        appliedQuery = normalized.isSpecified ? normalized : nil
        select(.globalSearch)
    }

    private func collect(more: Bool) {
        collectionTask?.cancel()
        let criteria = folder == .globalSearch ? appliedQuery : nil
        guard folder != .globalSearch || criteria != nil else {
            collecting = false; collectionNote = ""; return
        }
        let n = more ? limit + 50 : limit
        let publishAsLoaded = inbox.isEmpty
        let accounts = profiles.filter { !$0.isDraft && $0.hasIncomingSettings && (criteria?.account == nil || criteria?.account == $0.id) }
        let localRoot = root, savedDrafts = drafts, allProfiles = profiles
        collecting = true; collectionNote = "Caricamento…"
        collectionTask = Task {
            var results = [Row](), count = 0, issues = [String]()
            func sortedResults() -> [Row] {
                results.sorted { ($0.sentAt ?? .distantPast, $0.id) > ($1.sentAt ?? .distantPast, $1.id) }
            }
            if let criteria {
                let local = Task.detached {
                    try MailSearch.localResults(criteria,root:localRoot,drafts:savedDrafts,profiles:allProfiles)
                }
                do {
                    let part = try await withTaskCancellationHandler(operation:{ try await local.value },onCancel:{ local.cancel() })
                    guard !Task.isCancelled else { return }
                    results += part.rows; count += part.rows.count; issues += part.issues
                    if publishAsLoaded { inbox = sortedResults() }
                } catch { issues.append(error.localizedDescription) }
            }
            for p in accounts {
                guard !Task.isCancelled else { return }
                collectionNote = (criteria == nil ? "Apertura di " : "Ricerca in ") + p.displayName + "…"
                do {
                    let part = try await withIncoming(p) { session -> (rows:[Row],total:Int,folders:[IMAPFolder],issues:[String]) in
                        var rows = [Row](), total = 0, folders = [IMAPFolder](), issues = [String]()
                        func add(_ page: [Row], in name: String) {
                            for var row in page {
                                row.origin = RemoteMailbox(account:p.id,name:name)
                                rows.append(row)
                            }
                        }
                        switch session {
                        case .imap(let client):
                            folders = try client.folders()
                            if let criteria {
                                for box in folders {
                                    try Task.checkCancellation()
                                    do { add(try client.search(criteria,folder:box.name),in:box.name) }
                                    catch { issues.append(p.displayName + " / " + box.title + " · " + error.localizedDescription) }
                                }
                                total = rows.count
                            } else {
                                let page = try client.list("INBOX",limit:n)
                                add(page.rows,in:"INBOX"); total = page.total
                            }
                        case .pop(let client):
                            if let criteria { add(try client.search(criteria),in:"INBOX"); total = rows.count }
                            else { let page = try client.list(limit:n); add(page.rows,in:"INBOX"); total = page.total }
                        }
                        return (rows,total,folders,issues)
                    }
                    guard !Task.isCancelled else { return }
                    results += part.rows; count += part.total; issues += part.issues
                    mailboxes[p.id] = part.folders
                    if publishAsLoaded { inbox = sortedResults() }
                } catch { issues.append(p.displayName + " · " + error.localizedDescription) }
            }
            guard !Task.isCancelled else { return }
            inbox = sortedResults()
            limit = n; total = count
            if !inbox.contains(where:{ $0.id == selected }) { selected = nil; raw = nil }
            if selected != nil { conversationRevision += 1 }
            collecting = false
            collectionNote = issues.isEmpty ? "" : "Risultati parziali · " + issues.joined(separator:"\n")
        }
    }
}
