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
    var isLocalArchive: Bool {
        switch self { case .archive,.local: return true; default: return false }
    }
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

private struct RemoteMessageKey: Hashable {
    let account: UUID, host: String, port: Int, user: String, folder: String, uid: String
    let imap: Bool
    init(_ p: Profile, folder: String, uid: String) {
        account = p.id; host = p.popHost.lowercased(); port = p.popPort; user = p.popUser
        self.folder = folder; self.uid = uid
        imap = p.usesIMAP
    }
    func matches(_ p: Profile) -> Bool {
        account == p.id && host == p.popHost.lowercased() && port == p.popPort && user == p.popUser && imap == p.usesIMAP
    }
}

enum MessageBatchAction {
    case mark(seen: Bool), archive, move(String), trash
}

struct MessageBatch {
    fileprivate enum RemoteAction {
        case mark(seen: Bool), move(String), delete
    }
    fileprivate enum Operation {
        case archiveTrash(root: URL, file: URL)
        case remote(RemoteMessageKey, RemoteAction)
    }
    fileprivate struct Item {
        let id: String, subject: String
        let operation: Operation
    }
    fileprivate let view: UUID
    fileprivate let items: [Item]
    let title: String
    let permanentCount: Int
    let localTrashCount: Int
    var count: Int { items.count }
    var requiresConfirmation: Bool { permanentCount > 0 || localTrashCount > 0 }
}

private struct FolderSearchProgress {
    let mailbox: IMAPFolder
    var cursor: String?
    var issue: String?
}
private struct AccountSearchProgress {
    var pendingFolders: [FolderSearchProgress]?
    var cursor: String?
}
private struct CollectedPage {
    let account: UUID?
    var rows = [Row](), issues = [String](), total = 0, more = false, succeeded = true
    var progress: AccountSearchProgress?
    var localCursor: String?
}

@MainActor final class Store: ObservableObject {
    @Published private(set) var lastMove: UndoMailboxMove?
    @Published private(set) var moving = false
    @Published private(set) var conversationRevision = 0
    private var delivering = Set<UUID>()
    private var draftSaves = [UUID:Task<Void,Never>]()
    private var pendingDraftSaves = [UUID:(draft:Draft,revision:Int)]()
    let shelf: DraftShelf
    @Published private(set) var drafts = [Draft]() { didSet { if folder == .drafts { visibleCache = nil } } }
    @Published private(set) var unreadableDraftCount = 0
    @Published private(set) var senderIssues = [String]()
    @Published private(set) var signatures = [MailSignature]()
    @Published var profiles: [Profile] = []
    @Published var root: URL? { didSet { rebuildArchiveIndex() } }
    @Published private(set) var archiveProblem: String?
    @Published var folder = Folder.archive(nil) { didSet { if folder != oldValue { visibleCache = nil } } }
    @Published var archived = [Row]() { didSet { rebuildArchiveIndex() } }
    private(set) var archivePaths = [String](), groups = [String]()
    private var localRowCache = [Folder:[Row]]()
    private var visibleCache: [Row]?
    @Published var inbox = [Row]() { didSet { if !folder.isLocalArchive && folder != .drafts { visibleCache = nil } } }
    @Published var expandedGroups = Set<String>()
    @Published var expandedAccounts = Set<UUID>()
    @Published var mailboxes = [UUID:[IMAPFolder]]()
    @Published private(set) var loadingMailboxes = Set<UUID>()
    @Published private(set) var mailboxIssues = [UUID:String]()
    private var mailboxRequests = [UUID:UUID]()
    private var mailboxCache = [String:MailboxSnapshot]()
    @Published var selected: String?
    @Published private(set) var multipleSelection = Set<String>()
    @Published private(set) var receivedFiles = [MailFile]()
    @Published var raw: Data? {
        didSet {
            if displayedMail != nil { displayedMail = nil }
            displayedSpamSender = nil
            if raw == nil { formattedBody = nil; displayedText = ""; displayedLinkedText = nil; if !receivedFiles.isEmpty { receivedFiles = [] } }
        }
    }
    @Published private(set) var formattedBody: HTMLMail?
    @Published private(set) var displayedMail: Letter?
    @Published private(set) var displayedText = ""
    @Published private(set) var displayedLinkedText: AttributedString?
    private var displayedSpamSender: String?
    private var bodyCache = ByteCache<RemoteMessageKey,ParsedMail>(budget:64 * 1024 * 1024)
    private let imapPool = IMAPSessionPool()
    private var conversationCache = ByteCache<ConversationCacheKey,ConversationResult>(budget:4 * 1024 * 1024)
    private let reuseConnections: Bool
    private let systemIMAP: Bool
    private var connectionEpochs = [UUID:UUID]()
    @Published var query = MailSearch()
    @Published private(set) var appliedQuery: MailSearch?
    @Published private(set) var collecting = false
    @Published private(set) var collectionNote = ""
    private var collectionTask: Task<Void,Never>?
    private var searchProgress = [UUID:AccountSearchProgress]()
    private var moreAccounts = Set<UUID>()
    private var loadedTotals = [UUID:Int]()
    private var localSearchCursor: String?
    private var localSearchMore = false
    @Published var search = "" { didSet { if search != oldValue { visibleCache = nil } } }
    @Published var status = ""
    @Published var error: String?
    @Published private(set) var busy = false
    @Published private(set) var markingRead = false
    private var loadingList = false, loadingMessage = false
    private var listTask: Task<Void,Never>?, readTask: Task<Void,Never>?
    private var listFolderLoad: (profile:Profile,token:UUID)?
    private var mutationRequests = Set<UUID>()
    private var pendingSeen = [RemoteMessageKey:(token:UUID,task:Task<Void,Never>)]()
    private var listRevision = 0
    private var flagRevision = 0
    private var flagUpdates = [RemoteMessageKey:(revision:Int,unread:Bool)]()
    @Published var scanning = false
    @Published var total = 0
    @Published private(set) var hasMoreMessages = false
    @Published var limit = 50
    private var archiveRequest = UUID(), listRequest = UUID(), reading = UUID(), viewRequest = UUID()

    private let openIMAP: (Profile, Secrets?) throws -> IMAP
    private let defaults: UserDefaults
    @Published private(set) var spamRules = [SpamRule]()
    // Richiesta di file: pagina esterna che sostituisce il codice [allegato] nei messaggi spediti.
    @Published private(set) var uploadAddress = ""
    @Published private(set) var uploadSigned = false
    var readUploadSecret: () throws -> String = UploadService.readSecret
    @Published var confirmSpam = false
    @Published private(set) var filteringSpam = Set<UUID>()
    @Published private(set) var spamIssues = [UUID:String]()
    private var spamTasks = [UUID:Task<Void,Never>]()
    private var spamRunIDs = [UUID:UUID]()
    private var spamLastRun = [UUID:Date]()
    private(set) var sessionPasswords = [UUID:Secrets]()
    init(defaults: UserDefaults = .standard, shelf: DraftShelf = .standard, appDirectory: URL = Bundle.main.bundleURL.deletingLastPathComponent(),
         openIMAP: ((Profile, Secrets?) throws -> IMAP)? = nil, reuseConnections: Bool? = nil) {
        self.openIMAP = openIMAP ?? connectIMAP
        self.systemIMAP = openIMAP == nil
        self.reuseConnections = reuseConnections ?? (openIMAP == nil)
        self.shelf = shelf
        self.defaults = defaults
        uploadAddress = defaults.string(forKey:"uploadServiceURL") ?? ""
        uploadSigned = defaults.bool(forKey:"uploadServiceSigned")
        if let data = defaults.data(forKey:"spamRules") {
            do { spamRules = try JSONDecoder().decode([SpamRule].self,from:data) }
            catch { self.error = "Impossibile leggere le regole antispam salvate." }
        }
        if let d = defaults.data(forKey: "profiles") {
            do {
                let saved = try JSONDecoder().decode([Profile].self,from:d)
                // A ogni avvio i profili si dispongono in ordine alfabetico (senza distinguere maiuscole);
                // a parità di nome resta l'ordine salvato.
                profiles = saved.map(\.normalizedInput).enumerated().sorted {
                    let r = $0.element.displayName.localizedStandardCompare($1.element.displayName)
                    return r == .orderedSame ? $0.offset < $1.offset : r == .orderedAscending
                }.map(\.element)
                if saved != profiles { defaults.set(try JSONEncoder().encode(profiles),forKey:"profiles") }
            }
            catch { self.error = "Impossibile leggere i profili salvati." }
        }
        if let data = defaults.data(forKey:"signatures") {
            do { signatures = try JSONDecoder().decode([MailSignature].self,from:data) }
            catch { self.error = "Impossibile leggere le firme salvate." }
        }
        if let data = defaults.data(forKey:"imapFolderCache"),
           let cached = try? JSONDecoder().decode([String:MailboxSnapshot].self,from:data) {
            for p in profiles {
                if let snapshot = cached[p.id.uuidString], snapshot.matches(p) {
                    mailboxCache[p.id.uuidString] = snapshot
                    mailboxes[p.id] = snapshot.folders
                }
            }
        }
        // Mostra subito gli account attivi; le cartelle arrivano dalla cache o dal caricamento dedicato.
        expandedAccounts = Set(profiles.filter { !$0.isDraft }.map(\.id))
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
        let candidates = files.filter {
                $0.pathExtension.caseInsensitiveCompare("ini") == .orderedSame &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
                FileManager.default.isReadableFile(atPath: $0.path)
        }
        return candidates.first { $0.lastPathComponent.lowercased() == "mailgeek.ini" }
            ?? (candidates.count == 1 ? candidates.first : nil)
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
    var listSelection: Set<String> {
        multipleSelection.isEmpty ? Set(selected.map { [$0] } ?? []) : multipleSelection
    }
    func setListSelection(_ ids: Set<String>) {
        guard ids != listSelection else { return }
        let matching = visible.lazy.filter { ids.contains($0.id) }
        let accepted = folder == .drafts ? Set(matching.prefix(1).map(\.id)) : Set(matching.map(\.id))
        let preview = accepted.count == 1 ? accepted.first : nil
        multipleSelection = accepted.count > 1 ? accepted : []
        if selected != preview {
            cancelRead(); raw = nil; selected = preview
        }
    }
    func restrictListSelectionToVisibleRows() {
        guard !listSelection.isEmpty else { return }
        setListSelection(listSelection.intersection(visible.map(\.id)))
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
    func saveProfiles(_ input: [Profile]) throws {
        let all = input.map(\.normalizedInput)
        for p in all where profiles.first(where:{ $0.id == p.id }) != p { invalidateConnections(p.id) }
        defaults.set(try JSONEncoder().encode(all), forKey: "profiles")
        for old in profiles where !all.contains(where: { $0.id == old.id && MailboxSnapshot(old,folders:[]).matches($0) }) {
            invalidateMailboxes(old.id)
        }
        if let move = lastMove, !all.contains(where: { move.matches($0) }) { lastMove = nil }
        profiles = all
        persistMailboxCache()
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
        invalidateMailboxes(id)
        persistMailboxCache()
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
            let pending = pendingDraftSaves.values.map(\.draft)
            let onDisk = result.drafts.filter { pendingDraftSaves[$0.id] == nil }
            drafts = (pending + onDisk).sorted { $0.modified > $1.modified }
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
        draftSaves.removeValue(forKey:draft.id)?.cancel()
        let revision = shelf.reserveWrite(draft.id)
        pendingDraftSaves[draft.id] = (draft,revision)
        guard try shelf.save(draft,revision:revision) else {
            throw MailError("La bozza è cambiata durante il salvataggio. Riprova.")
        }
        pendingDraftSaves[draft.id] = nil
        drafts.removeAll { $0.id == draft.id }
        drafts.insert(draft,at:0)
    }
    func scheduleDraft(_ input: Draft, onError: @escaping (Error) -> Void) {
        guard input.hasContent || drafts.contains(where:{ $0.id == input.id }) else { return }
        var draft = input; draft.modified = Date()
        let revision = shelf.reserveWrite(draft.id), shelf = self.shelf
        draftSaves[draft.id]?.cancel()
        pendingDraftSaves[draft.id] = (draft,revision)
        drafts.removeAll { $0.id == draft.id }; drafts.insert(draft,at:0)
        draftSaves[draft.id] = Task {
            do {
                try await Task.sleep(nanoseconds:500_000_000)
                let saved = try await Task.detached { try shelf.save(draft,revision:revision) }.value
                if saved && pendingDraftSaves[draft.id]?.revision == revision {
                    pendingDraftSaves[draft.id] = nil; draftSaves[draft.id] = nil
                }
            } catch {
                if !Task.isCancelled, pendingDraftSaves[draft.id]?.revision == revision { onError(error) }
            }
        }
    }
    func flushScheduledDrafts() throws {
        for entry in Array(pendingDraftSaves.values) { try saveDraft(entry.draft) }
    }
    func removeDraft(_ id: UUID) throws {
        try shelf.remove(id)
        draftSaves.removeValue(forKey:id)?.cancel(); pendingDraftSaves[id] = nil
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
            // This new draft never opened in the editor. Its attachment copies are rolled back too.
            pendingDraftSaves[draft.id] = nil
            for item in copied { try? shelf.removeAttachment(item,from:draft.id) }
            throw error
        }
    }
    func deliver(_ input: Draft, profile p: Profile,
                 smtp: ((Profile,[String],String) throws -> Void)? = nil,
                 copy: ((Profile,String,String,Bool) throws -> Void)? = nil) async throws {
        guard delivering.insert(input.id).inserted else { throw MailError("Operazione già in corso per questo messaggio.") }
        defer { delivering.remove(input.id) }
        let submittedDraft = pendingDraftSaves[input.id]?.draft
        var draft = submittedDraft.flatMap { $0.submitted ? $0 : nil }
            ?? drafts.first { $0.id == input.id && $0.submitted } ?? input
        let retryCopy = draft.submitted
        let session = sessionPasswords[p.id]
        let epoch = connectionEpochs[p.id] ?? UUID(); connectionEpochs[p.id] = epoch
        var frozenSMTP = Secrets()
        if !retryCopy && smtp == nil && p.smtpAuth {
            frozenSMTP = try await Task.detached { try Secrets.forProfile(p,session:session) }.value
            guard connectionEpochs[p.id] == epoch, profiles.contains(where:{ $0.id == p.id && $0.smtpHost == p.smtpHost && $0.smtpPort == p.smtpPort && $0.smtpUser == p.smtpUser }) else {
                throw MailError("Il profilo è cambiato durante la preparazione. Riapri la bozza prima di inviare.")
            }
        }
        let smtpSecret = frozenSMTP
        let send = smtp ?? { try smtpRequest($0,secret:smtpSecret,recipients:$1,message:$2) }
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
            let lists = try deliveryRecipients(to:draft.to,cc:draft.cc,bcc:draft.bcc)
            // La busta SMTP comprende tutti; nel messaggio compaiono solo A e Cc.
            let recipients = lists.to + lists.cc + lists.bcc
            let (content, uploadLink) = try await resolvingUploadLink(input)
            let message = try await Task.detached { [shelf] in
                try makeMessage(from:p.address,senderName:p.senderName,to:lists.to,cc:lists.cc,subject:input.subject,body:content.outgoingBody,attachments:shelf.files(input),replyReferences:input.replyReferences,uploadLink:uploadLink)
            }.value
            draft.senderID = p.id
            // Senza una scelta esplicita serve l'elenco delle cartelle per trovare quella degli inviati.
            if p.usesIMAP, p.sentMailbox == nil, p.providerKeepsSent != true, !p.providerSavesSentMail, mailboxes[p.id] == nil {
                await loadMailboxes(p)
            }
            draft.copyFolder = sentCopyFolder(for:p)
            draft.copyAccount = draft.copyFolder == nil ? nil : SentCopyAccount(p)
            try shelf.keepMessage(sentCopy(of:message,bcc:lists.bcc),id:draft.id)
            draft.transmitting = true
            do { try saveDraft(draft) }
            catch {
                if let pending = pendingDraftSaves[draft.id] {
                    draft.transmitting = false
                    pendingDraftSaves[draft.id] = (draft,pending.revision)
                }
                throw error
            }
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
            do {
                if let copy { try await Task.detached { try copy(p,folder,message,retryCopy) }.value }
                else {
                    // Il tempo concesso cresce con la dimensione, come per l'invio SMTP.
                    let allowed = 120 + Double(message.utf8.count) / 16384
                    try await withIMAP(p,timeout:allowed) { try $0.appendSent(message,to:folder,retry:retryCopy) }
                }
            }
            catch { throw MailError("Messaggio già inviato. Copia in Inviati da completare: " + error.localizedDescription) }
        }
        try removeDraft(draft.id)
        conversationRevision += 1
        status = draft.copyFolder == nil ? "Messaggio accettato dal server SMTP." : "Messaggio inviato e copiato nella cartella scelta."
    }
    // Salva la pagina di caricamento. Un indirizzo vuoto disattiva la funzione; il segreto è facoltativo.
    func saveUploadService(address: String, secret: String, writeSecret: (String) throws -> Void = UploadService.saveSecret) throws {
        let value = address.trimmingCharacters(in:.whitespacesAndNewlines)
        if !value.isEmpty { _ = try UploadService(address:value).link() }
        let kept = value.isEmpty ? "" : secret.trimmingCharacters(in:.whitespacesAndNewlines)
        try writeSecret(kept)
        defaults.set(value,forKey:"uploadServiceURL")
        defaults.set(!kept.isEmpty,forKey:"uploadServiceSigned")
        uploadAddress = value; uploadSigned = !kept.isEmpty
    }
    // Link pronto da incollare altrove (altro programma di posta, messaggistica): è lo stesso che
    // prenderebbe il posto di [allegato], firmato se la pagina lo richiede.
    func uploadLink() async throws -> String {
        guard !uploadAddress.isEmpty else {
            throw MailError("Pagina di caricamento non impostata. Apri «Richiesta di file…» e indica l’indirizzo.")
        }
        var service = UploadService(address:uploadAddress)
        if uploadSigned {
            let read = readUploadSecret
            service.secret = try await Task.detached { try read() }.value
            guard !service.secret.isEmpty else {
                throw MailError("Il segreto della pagina di caricamento non è più nel Portachiavi. Apri «Richiesta di file…» e salvalo di nuovo.")
            }
        }
        return try service.link()
    }
    // Testo da spedire: nel solo testo scritto dall'utente, mai nella citazione, [allegato] diventa il link.
    // Il link torna anche a parte: serve a mostrarlo come «carica il file» nella versione HTML.
    private func resolvingUploadLink(_ input: Draft) async throws -> (draft: Draft, link: String?) {
        guard UploadService.contains(input.body), !uploadAddress.isEmpty else { return (input, nil) }
        let link = try await uploadLink()
        var output = input
        output.body = input.body.replacingOccurrences(of:UploadService.marker,with:link,options:.caseInsensitive)
        return (output, link)
    }
    // Cartella per la copia degli inviati: quella scelta nel profilo, altrimenti quella rilevata
    // sul server. Prima, senza una scelta esplicita, il messaggio spedito non restava da nessuna parte.
    func sentCopyFolder(for p: Profile) -> String? {
        guard p.usesIMAP, p.providerKeepsSent != true else { return nil }
        if let chosen = p.sentMailbox, !chosen.isEmpty { return chosen }
        guard !p.providerSavesSentMail else { return nil }
        return primaryMailbox(.sent,for:p)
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
        var p = input.normalizedInput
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
        invalidateConnections(p.id)
        try saveProfiles(all)
        sessionPasswords[p.id] = sessionOnly ? secrets : nil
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
    func openAccount(_ p: Profile) {
        guard !p.isDraft else { return }
        expandedAccounts.insert(p.id)
        if folder != .inbox(p.id) { select(.inbox(p.id)) }
        else { refresh() }
    }
    // Il caricamento della struttura non dipende dalla cartella o dal messaggio selezionato.
    func loadSidebarMailboxes() async {
        let accounts = profiles.filter { !$0.isDraft && $0.usesIMAP }
        await withTaskGroup(of:Void.self) { group in
            var next = 0
            while next < min(3,accounts.count) {
                let p = accounts[next]; group.addTask { await self.loadMailboxes(p) }; next += 1
            }
            for await _ in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if next < accounts.count { let p = accounts[next]; group.addTask { await self.loadMailboxes(p) }; next += 1 }
            }
        }
    }
    func loadMailboxes(_ p: Profile, force: Bool = false) async {
        guard p.usesIMAP && !p.isDraft && !loadingMailboxes.contains(p.id),
              profiles.contains(where:{ $0.id == p.id && MailboxSnapshot(p,folders:[]).matches($0) }),
              force || mailboxes[p.id] == nil else { return }
        let token = beginMailboxes(p)
        do {
            let folders = try await withIMAP(p) { try $0.folders() }
            finishMailboxes(p,token:token,folders:folders)
        } catch { failMailboxes(p,token:token,error:error) }
    }
    private func persistMailboxCache() {
        if let data = try? JSONEncoder().encode(mailboxCache) { defaults.set(data,forKey:"imapFolderCache") }
    }
    private func invalidateConnections(_ id: UUID) {
        if let old = connectionEpochs.updateValue(UUID(),forKey:id) {
            Task { await imapPool.invalidate(id,epoch:old) }
        }
    }
    private func connectionIsCurrent(_ p: Profile, epoch: UUID) -> Bool {
        connectionEpochs[p.id] == epoch && profiles.contains {
            RemoteMessageKey(p,folder:"",uid:"").matches($0) && !$0.isDraft
        }
    }
    private func invalidateMailboxes(_ id: UUID) {
        invalidateConnections(id)
        bodyCache.removeAll()
        mailboxes[id] = nil; mailboxCache[id.uuidString] = nil; mailboxRequests[id] = nil
        loadingMailboxes.remove(id); mailboxIssues[id] = nil
        spamTasks[id]?.cancel(); spamTasks[id] = nil; spamRunIDs[id] = nil
        filteringSpam.remove(id); spamIssues[id] = nil; spamLastRun[id] = nil
        flagUpdates = flagUpdates.filter { $0.key.account != id }
    }
    private func beginMailboxes(_ p: Profile) -> UUID {
        let token = UUID()
        mailboxRequests[p.id] = token; loadingMailboxes.insert(p.id); mailboxIssues[p.id] = nil
        return token
    }
    private func beginMailboxDiscoveryIfNeeded(_ p: Profile) -> UUID? {
        guard p.usesIMAP, mailboxes[p.id] == nil, !loadingMailboxes.contains(p.id) else { return nil }
        return beginMailboxes(p)
    }
    private func currentMailboxRequest(_ p: Profile, token: UUID) -> Bool {
        mailboxRequests[p.id] == token && profiles.contains {
            $0.id == p.id && MailboxSnapshot(p,folders:[]).matches($0)
        }
    }
    private func finishMailboxes(_ p: Profile, token: UUID, folders: [IMAPFolder]) {
        guard currentMailboxRequest(p,token:token) else { return }
        mailboxes[p.id] = folders; mailboxCache[p.id.uuidString] = MailboxSnapshot(p,folders:folders)
        mailboxRequests[p.id] = nil; loadingMailboxes.remove(p.id); mailboxIssues[p.id] = nil
        persistMailboxCache()
    }
    private func failMailboxes(_ p: Profile, token: UUID, error: Error) {
        guard currentMailboxRequest(p,token:token) else { return }
        mailboxRequests[p.id] = nil; loadingMailboxes.remove(p.id)
        if !(error is CancellationError) { mailboxIssues[p.id] = error.localizedDescription }
    }
    func select(_ f: Folder) {
        collectionTask?.cancel(); collecting = false; collectionNote = ""
        cancelList(); cancelRead(); viewRequest = UUID(); folder = f; multipleSelection = []; selected = nil; raw = nil
        search = ""; status = ""; inbox = []; total = 0; limit = 50; hasMoreMessages = false
        searchProgress.removeAll(); moreAccounts.removeAll(); loadedTotals.removeAll(); localSearchCursor = nil; localSearchMore = false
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
                if archiveProblem != nil && folder.isLocalArchive { status = "Archivio locale disponibile." }
                archiveProblem = nil
                defaults.set(dir.path, forKey: "archive")
            } catch {
                guard token == archiveRequest else { return }
                let issue = Self.archiveIssue(error)
                if root?.standardizedFileURL.path == dir.standardizedFileURL.path {
                    // Conserva il percorso e i messaggi precedenti: un disco esterno potrebbe tornare disponibile.
                    archiveProblem = issue
                    if folder.isLocalArchive { status = "Archivio locale non disponibile." }
                } else {
                    // Una scelta non leggibile non sostituisce l'archivio corrente.
                    self.error = issue
                }
            }
            if token == archiveRequest { scanning = false }
        }
    }
    // Traduce gli errori del filesystem in istruzioni per recuperare l'accesso all'archivio.
    private static func archiveIssue(_ error: Error) -> String {
        if let code = (error as? CocoaError)?.code {
            if code == .fileReadNoSuchFile || code == .fileNoSuchFile {
                return "La cartella o un file dell’archivio non è più disponibile. Se l’archivio è su un disco esterno, ricollegalo e premi Riprova. Puoi anche scegliere un’altra cartella con «Apri archivio…»."
            }
            if code == .fileReadNoPermission {
                return "MailGeek non può leggere l’archivio. Controlla l’autorizzazione alla cartella in Privacy e sicurezza di macOS, poi premi Riprova o scegli un’altra cartella con «Apri archivio…»."
            }
        }
        return "Impossibile leggere l’archivio locale. Riprova o scegli un’altra cartella con «Apri archivio…». Dettagli: " + error.localizedDescription
    }
    func group(_ row: Row) -> String? {
        guard let root, let path = row.url?.deletingLastPathComponent().standardizedFileURL.path else { return nil }
        let base = root.standardizedFileURL.path
        guard path != base else { return nil }
        return String(path.dropFirst(base.count + (base == "/" ? 0 : 1)))
    }
    private func rebuildArchiveIndex() {
        archivePaths = Array(Set(archived.compactMap(group))).sorted()
        groups = Array(Set(archivePaths.compactMap { $0.split(separator:"/").first.map(String.init) })).sorted()
        localRowCache.removeAll()
        if folder.isLocalArchive { visibleCache = nil }
    }
    func localRows(in groupName: String, kind: MailboxKind = .all) -> [Row] {
        let key = Folder.local(groupName,kind)
        if let saved = localRowCache[key] { return saved }
        let rows = archived.filter { row in
            guard let path = group(row), path == groupName || path.hasPrefix(groupName + "/") else { return false }
            if kind == .all { return true }
            if path != groupName {
                let first = path.dropFirst(groupName.count+1).split(separator: "/").first
                return first.map { MailboxKind.named(String($0)) } == kind
            }
            guard kind == .drafts, let name = row.url?.lastPathComponent.lowercased() else { return false }
            // Recognize current saves and existing archive filenames without renaming mail.
            return name.range(of:#"^[a-z0-9 _-]*autosave -"#,options:.regularExpression) != nil
        }
        localRowCache[key] = rows
        return rows
    }
    var visible: [Row] {
        if let visibleCache { return visibleCache }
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
        if search.isEmpty {
            if folder == .drafts { visibleCache = rows }
            return rows
        }
        let filtered = rows.filter { $0.subject.localizedCaseInsensitiveContains(search) || $0.from.localizedCaseInsensitiveContains(search) || $0.date.localizedCaseInsensitiveContains(search) }
        visibleCache = filtered
        return filtered
    }
    private enum RequestKind { case list, mutation }
    private func updateBusy() { busy = loadingList || loadingMessage || !mutationRequests.isEmpty }
    private func cancelList() {
        listTask?.cancel(); listTask = nil; listRequest = UUID(); loadingList = false; updateBusy()
        // Folder discovery belongs to the sidebar. If the foreground load had
        // not published it yet, continue discovery in its own short operation.
        if let (p,token) = listFolderLoad, currentMailboxRequest(p,token:token) {
            failMailboxes(p,token:token,error:CancellationError())
            if mailboxes[p.id] == nil {
                let replacement = beginMailboxes(p)
                Task {
                    do {
                        let folders = try await withIMAP(p) { try $0.folders() }
                        finishMailboxes(p,token:replacement,folders:folders)
                    } catch { failMailboxes(p,token:replacement,error:error) }
                }
            }
        }
        listFolderLoad = nil
    }
    private func cancelRead() {
        readTask?.cancel(); readTask = nil; reading = UUID(); loadingMessage = false; updateBusy()
    }
    private func remote<T>(_ p: Profile, kind: RequestKind = .mutation, token: UUID = UUID(), changesMailbox: Bool = true,
                   onFailure: ((Error) -> Void)? = nil,
                   _ operation: @Sendable @escaping (Incoming) async throws -> T, done: @escaping (T) -> Void) {
        if kind == .list {
            cancelList(); listRequest = token; loadingList = true
        } else { mutationRequests.insert(token) }
        updateBusy()
        let revision = listRevision, view = viewRequest
        status = "Connessione a " + p.popHost + "…"
        let task = Task {
            defer {
                if kind == .list {
                    if listRequest == token { loadingList = false; listTask = nil; listFolderLoad = nil }
                } else { mutationRequests.remove(token) }
                updateBusy()
            }
            do {
                try Task.checkCancellation()
                let result = try await withIncoming(p, operation)
                if kind == .list {
                    guard listRequest == token, !Task.isCancelled else { return }
                    // A mutation completed after this snapshot was requested. Fetch a fresh one.
                    if revision != listRevision { refresh(); return }
                } else if changesMailbox { listRevision += 1 }
                if viewRequest == view { status = "" }
                done(result)
            } catch {
                onFailure?(error)
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if kind == .mutation || listRequest == token {
                    if viewRequest == view { status = "" }
                    self.error = error.localizedDescription
                }
            }
        }
        if kind == .list { listTask = task }
    }
    private func withIncoming<T>(_ p: Profile, _ operation: @Sendable @escaping (Incoming) async throws -> T) async throws -> T {
        if let issue = p.incomingSettingsIssue { throw MailError(issue) }
        if p.usesIMAP { return try await withIMAPConnection(p) { try await operation(.imap($0)) } }
        let session = sessionPasswords[p.id], control = MailOperation()
        let epoch = connectionEpochs[p.id] ?? UUID(); connectionEpochs[p.id] = epoch
        let task = Task.detached {
            try await MailOperation.$current.withValue(control) {
                try control.check()
                let secret = try Secrets.forProfile(p,session:session)
                guard await self.connectionIsCurrent(p,epoch:epoch) else { throw CancellationError() }
                try control.check()
                guard !secret.pop.isEmpty else { throw MailError("Inserisci la password di ricezione nel profilo.") }
                let wire = try TLSWire(host:p.popHost,port:p.popPort)
                return try await operation(.pop(POP(wire,user:p.popUser,password:secret.pop)))
            }
        }
        return try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ control.cancel(); task.cancel() })
    }
    func refresh(more: Bool = false) {
        if folder.combinesMail { collect(more:more); return }
        if folder == .drafts { reloadDrafts(); return }
        guard let p = profile else { if let root { scan(root) }; return }
        let n = more ? limit + 50 : limit
        let oldRows = more ? inbox : []
        let before = oldestUID(oldRows)
        let excluded = Set(oldRows.map(\.messageKey))
        let name = mailboxName
        let flagsAtStart = flagRevision
        let token = UUID()
        let foldersToken = beginMailboxDiscoveryIfNeeded(p)
        remote(p, kind:.list, token: token, onFailure:{ error in
            if let foldersToken { self.failMailboxes(p,token:foldersToken,error:error) }
        }, { session -> (rows: [Row], total: Int) in
            switch session {
            case .imap(let client):
                if let foldersToken {
                    let folders = try client.folders()
                    DispatchQueue.main.async { self.finishMailboxes(p,token:foldersToken,folders:folders) }
                }
                return try client.list(name, limit:more ? 50 : n,before:before)
            case .pop(let client): return try client.list(limit:more ? 50 : n,excluding:excluded)
            }
        }) { result in
            self.limit = n; self.total = result.total
            let page = self.mergeReadFlags(result.rows,profile:p,folder:name,since:flagsAtStart)
            let known = Set(self.inbox.map(\.id))
            self.inbox = more ? self.inbox + page.filter { !known.contains($0.id) } : page
            self.hasMoreMessages = self.total > self.inbox.count && !(more && result.rows.isEmpty)
            if self.selected != nil && !self.inbox.contains(where: { $0.id == self.selected }) {
                self.cancelRead(); self.selected = nil; self.raw = nil
            }
            if self.selected != nil { self.conversationRevision += 1 }
            self.status = "\(result.rows.count) di \(result.total) messaggi sul server"
            if !more && name.uppercased() == "INBOX" { self.applySpamRules(p) }
        }
        if let foldersToken { listFolderLoad = (p,foldersToken) }
    }
    private func oldestUID(_ rows: [Row]) -> String? {
        rows.compactMap { row -> (String,UInt32)? in
            guard let last = row.messageKey.split(separator:"/").last, let uid = UInt32(last) else { return nil }
            return (row.messageKey,uid)
        }.min(by:{ $0.1 < $1.1 })?.0
    }
    private func presentRead(_ data: Data, id: String, token: UUID, mark: RemoteMessageKey? = nil) async -> Bool {
        guard reading == token, selected == id, !Task.isCancelled else { return false }
        let parsing = Task.detached { () throws -> ParsedMail in
            try Task.checkCancellation()
            let result = ParsedMail(data)
            try Task.checkCancellation()
            return result
        }
        guard let content = try? await withTaskCancellationHandler(operation:{ try await parsing.value },onCancel:{ parsing.cancel() }),
              reading == token, selected == id, !Task.isCancelled else { return false }
        if let p = profile, let row = selectedRow, row.url == nil {
            bodyCache.set(content,for:RemoteMessageKey(p,folder:mailboxName,uid:row.messageKey),cost:content.cost)
        }
        return presentContent(content,id:id,token:token,mark:mark)
    }
    private func presentContent(_ content: ParsedMail, id: String, token: UUID, mark: RemoteMessageKey? = nil) -> Bool {
        guard reading == token, selected == id, !Task.isCancelled else { return false }
        formattedBody = content.html; receivedFiles = content.files; raw = content.data
        displayedSpamSender = content.spamSender
        displayedMail = content.letter; displayedText = content.text; displayedLinkedText = content.linkedText
        if let i = inbox.firstIndex(where:{ $0.id == id }) { inbox[i].hasAttachments = !content.files.isEmpty; inbox[i].attachmentStatusKnown = true }
        if let i = archived.firstIndex(where:{ $0.id == id }) { archived[i].hasAttachments = !content.files.isEmpty; archived[i].attachmentStatusKnown = true }
        loadingMessage = false; updateBusy()
        // Once visible, Seen is an independent mutation. Changing selection must not
        // cancel it or delay the next message. Keep its task for explicit flag changes.
        if let mark {
            guard pendingSeen[mark] == nil, let task = readTask else { return false }
            pendingSeen[mark] = (token,task); readTask = nil; markingRead = true
        }
        return true
    }
    private func confirmRead(_ key: RemoteMessageKey, unread: Bool) {
        guard profiles.contains(where:key.matches) else { return }
        flagRevision += 1
        flagUpdates[key] = (flagRevision,unread)
        for i in inbox.indices {
            let row = inbox[i]
            let account = row.origin?.account ?? profile?.id
            let name = row.origin?.name ?? mailboxName
            if account == key.account && name == key.folder && row.messageKey == key.uid { inbox[i].unread = unread }
        }
    }
    private func mergeReadFlags(_ rows: [Row], profile p: Profile? = nil, folder name: String = "INBOX", since revision: Int) -> [Row] {
        rows.map { original in
            var row = original
            guard let p = p ?? profiles.first(where:{ $0.id == row.origin?.account }) else { return row }
            let key = RemoteMessageKey(p,folder:row.origin?.name ?? name,uid:row.messageKey)
            if let change = flagUpdates[key], change.revision > revision { row.unread = change.unread }
            return row
        }
    }
    func read(_ id: String?) {
        cancelRead(); raw = nil
        let token = reading
        guard let id, let row = visible.first(where: { $0.id == id }) else { return }
        let p = profile, name = mailboxName
        let key = p.map { RemoteMessageKey($0,folder:name,uid:row.messageKey) }
        let cached = key.flatMap { bodyCache.get($0) }
        loadingMessage = true; updateBusy()
        readTask = Task {
            defer {
                if reading == token { loadingMessage = false; readTask = nil }
                if let key, pendingSeen[key]?.token == token { pendingSeen[key] = nil }
                markingRead = !pendingSeen.isEmpty
                updateBusy()
            }
            do {
                if let url = row.url {
                    let task = Task.detached { try Data(contentsOf:url) }
                    let data = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
                    _ = await presentRead(data,id:id,token:token)
                } else if let p, let key {
                    if let cached {
                        let needsSeen = p.usesIMAP && row.unread != false
                        let shown = presentContent(cached,id:id,token:token,mark:needsSeen ? key : nil)
                        if shown && needsSeen {
                            do {
                                try await withIMAP(p) { try $0.mark(row.messageKey,folder:name,seen:true) }
                                confirmRead(key,unread:false)
                            } catch { if !(error is CancellationError) { reportReadIssue(error,id:id,token:token) } }
                        }
                        return
                    }
                    try await withIncoming(p) { client in
                        let data: Data
                        switch client {
                        case .imap(let c): data = try c.read(row.messageKey,folder:name)
                        case .pop(let c): data = try c.act(uid:row.messageKey,delete:false)
                        }
                        let needsSeen = p.usesIMAP && row.unread != false
                        let displayed = await self.presentRead(data,id:id,token:token,mark:needsSeen ? key : nil)
                        guard displayed, needsSeen, case .imap(let c) = client else { return }
                        do {
                            try c.mark(row.messageKey,folder:name,seen:true)
                            await self.confirmRead(key,unread:false)
                        } catch {
                            if !(error is CancellationError) {
                                await self.reportReadIssue(error,id:id,token:token)
                            }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled, !(error is CancellationError), reading == token { self.error = error.localizedDescription }
            }
        }
    }
    private func reportReadIssue(_ issue: Error, id: String, token: UUID) {
        if reading == token, selected == id {
            error = "Messaggio aperto, ma non è stato possibile segnarlo come letto sul server: " + issue.localizedDescription
        }
    }
    func trashArchivedMessage(trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        guard !scanning, profile == nil, folder != .drafts,
              let root, let selected, let file = visible.first(where: { $0.id == selected })?.url else { return }
        try Self.trashArchiveFile(file, under: root, trash: trash)
        removeDisplayedMessage(selected,archive:true)
        status = "Messaggio spostato nel Cestino del Mac."
    }
    nonisolated private static func trashArchiveFile(_ file: URL, under root: URL,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let relative = file.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count)
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        guard !relative.isEmpty,
              root.standardizedFileURL.resolvingSymlinksInPath().pathComponents + relative == resolved.pathComponents,
              ["txt", "eml"].contains(resolved.pathExtension.lowercased()),
              (try resolved.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw MailError("Il file del messaggio è cambiato. Aggiorna l’archivio.")
        }
        try trash(file)
    }
    // Choose neighbours in the filtered, visible order. Do not steal a selection
    // that the user changed while the server was completing the operation.
    private func removeDisplayedMessage(_ id: String, archive: Bool = false) {
        removeDisplayedMessages([id], archivedIDs: archive ? [id] : [])
    }
    private func removeDisplayedMessages(_ ids: Set<String>, archivedIDs: Set<String>) {
        guard !ids.isEmpty else { return }
        let rows = visible
        let selection = listSelection, affected = selection.intersection(ids)
        let neighbours: [String]
        if !affected.isEmpty, let last = rows.lastIndex(where: { affected.contains($0.id) }) {
            neighbours = rows.dropFirst(last + 1).map(\.id) + rows.prefix(last).reversed().map(\.id)
        } else { neighbours = [] }
        let previousCount = inbox.count
        inbox.removeAll { ids.contains($0.id) }
        if previousCount != inbox.count { total = max(0,total - (previousCount - inbox.count)) }
        if !archivedIDs.isEmpty { archived.removeAll { archivedIDs.contains($0.id) } }
        if !affected.isEmpty {
            let remaining = Set(visible.map(\.id))
            let surviving = selection.intersection(remaining)
            if !surviving.isEmpty { setListSelection(surviving) }
            else { setListSelection(Set(neighbours.first(where: remaining.contains).map { [$0] } ?? [])) }
        }
    }
    private func removeRemoteMessage(_ key: RemoteMessageKey) {
        if let id = removeFromCacheAndFindRow(key) { removeDisplayedMessage(id) }
    }
    private func removeFromCacheAndFindRow(_ key: RemoteMessageKey) -> String? {
        bodyCache.remove(key)
        guard profiles.contains(where:key.matches) else { return nil }
        return inbox.first(where:{ row in
            row.messageKey == key.uid && (row.origin == RemoteMailbox(account:key.account,name:key.folder) ||
                (!folder.combinesMail && row.origin == nil && profile?.id == key.account && mailboxName == key.folder))
        })?.id
    }
    func primaryMailbox(_ kind: MailboxKind) -> String? {
        guard let p = profile else { return nil }
        return primaryMailbox(kind, for: p)
    }
    private func primaryMailbox(_ kind: MailboxKind, for p: Profile) -> String? {
        guard p.usesIMAP else { return nil }
        let configured: String?
        switch kind { case .junk: configured = p.junkMailbox; case .trash: configured = p.trashMailbox; case .archive: configured = p.archiveMailbox; default: configured = nil }
        if let configured, configured.uppercased() != "INBOX", mailboxes[p.id]?.contains(where:{ $0.name == configured }) == true { return configured }
        return MailboxNode.primaryFolders(mailboxes[p.id] ?? []).first { $0.kind == kind }?.id
    }
    var inTrash: Bool {
        primaryMailbox(.trash) == mailboxName
    }
    var canClassifySpam: Bool {
        profile?.usesIMAP == true && selectedKey != nil && raw != nil &&
            !busy && !moving && selectedDraft == nil
    }
    var spamSender: String? {
        if displayedMail != nil { return displayedSpamSender }
        return raw.flatMap { SpamRule.sender(Letter($0)["from"]) }
    }
    func subject(_ subject: String, from: String, profile p: Profile?) -> String {
        guard let p, SpamRule.decision(from,profile:p,rules:spamRules) == false else { return subject }
        return SpamRule.cleanSubject(subject)
    }
    func subject(for row: Row) -> String {
        let p = row.origin.flatMap { origin in profiles.first { $0.id == origin.account } } ?? profile
        return subject(row.subject,from:row.senderHeader,profile:p)
    }
    func removeSpamRule(_ id: UUID) {
        do { try persistSpamRules(spamRules.filter { $0.id != id }) }
        catch { self.error = error.localizedDescription }
    }
    private func persistSpamRules(_ rules: [SpamRule]) throws {
        defaults.set(try JSONEncoder().encode(rules),forKey:"spamRules")
        spamRules = rules
        for task in spamTasks.values { task.cancel() }
        spamLastRun.removeAll()
        spamIssues.removeAll()
    }
    func classifySpam(_ spam: Bool, scope: SpamScope = .sender) {
        guard canClassifySpam, let p = profile, let key = selectedKey, let sender = spamSender else {
            error = "Seleziona un messaggio IMAP con un solo mittente valido."; return
        }
        let from = mailboxName
        let destination: String
        if spam {
            guard let junk = primaryMailbox(.junk) else {
                error = "Cartella Spam non individuata. Aggiorna le cartelle dell’account prima di riprovare."; return
            }
            destination = junk
        } else { destination = primaryMailbox(.junk) == from ? "INBOX" : from }
        let rule = SpamRule(profile:p,sender:sender,scope:scope,blocked:spam)
        moving = true
        Task {
            defer { moving = false }
            do {
                let result = try await withIMAP(p) { client -> (Bool,String?) in
                    let reported = try client.classifySpam(key,folder:from,spam:spam)
                    let moved = from == destination ? nil : try client.move(key,folder:from,to:destination)
                    return (reported,moved)
                }
                guard profiles.contains(where: { $0.id == p.id && rule.belongs(to:$0) }) else { return }
                var rules = spamRules.filter {
                    !($0.belongs(to:p) && $0.scope == scope && $0.value == rule.value)
                }
                // Choosing the entire domain supersedes its earlier individual exceptions.
                if scope == .domain {
                    rules.removeAll { $0.belongs(to:p) && rule.matches($0.value) }
                }
                rules.append(rule)
                try persistSpamRules(rules)
                listRevision += 1
                // Spam undo also needs to undo the rule; use Non è spam instead of a partial undo.
                lastMove = nil
                if from != destination {
                    if folder.combinesMail {
                        if let row = inbox.first(where: { $0.origin == RemoteMailbox(account:p.id,name:from) && $0.messageKey == key }) {
                            removeDisplayedMessage(row.id)
                        }
                        refresh()
                    }
                    else if profile?.id == p.id && mailboxName == from {
                        removeDisplayedMessage(key)
                    }
                }
                status = spam ? "Spostato in Spam. Regola salvata per " + rule.value + "." : "Messaggio riconosciuto come non spam. Mittente consentito."
                status += result.0 ? " Classificazione comunicata al server IMAP." : " Il server non supporta i marcatori antispam persistenti."
            } catch { self.error = "Classificazione non completata: " + error.localizedDescription + " Aggiorna la cartella prima di riprovare." }
        }
    }

    private struct SpamFilterResult {
        var moved = [String]()
        var issue: String?
    }
    func retrySpamFilters() {
        for p in profiles where !p.isDraft && p.usesIMAP { applySpamRules(p,force:true) }
    }
    func applySpamRules(_ p: Profile, force: Bool = false) {
        guard p.usesIMAP, !p.isDraft, spamTasks[p.id] == nil,
              profiles.contains(where:{ $0.id == p.id && MailboxSnapshot(p,folders:[]).matches($0) }),
              spamRules.contains(where:{ $0.belongs(to:p) && $0.blocked }),
              force || spamLastRun[p.id].map({ Date().timeIntervalSince($0) >= 60 }) != false else { return }
        let rules = spamRules, run = UUID()
        spamRunIDs[p.id] = run; filteringSpam.insert(p.id)
        spamTasks[p.id] = Task {
            defer {
                if spamRunIDs[p.id] == run {
                    spamTasks[p.id] = nil; spamRunIDs[p.id] = nil; filteringSpam.remove(p.id)
                    // Rule edits cancel this run and allow the next refresh to retry immediately.
                    if !Task.isCancelled { spamLastRun[p.id] = Date() }
                }
            }
            do {
                let result = try await withIMAP(p) { client in
                    let folders = try client.folders()
                    return Self.filterSpam(client,profile:p,folders:folders,rules:rules)
                }
                guard profiles.contains(where:{ $0.id == p.id && MailboxSnapshot(p,folders:[]).matches($0) }) else { return }
                if !result.moved.isEmpty {
                    listRevision += 1
                    for uid in result.moved {
                        if let row = inbox.first(where:{ row in
                            row.messageKey == uid && (row.origin == RemoteMailbox(account:p.id,name:"INBOX") ||
                                (row.origin == nil && profile?.id == p.id && mailboxName == "INBOX"))
                        }) { removeDisplayedMessage(row.id) }
                    }
                }
                if !Task.isCancelled { spamIssues[p.id] = result.issue }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { spamIssues[p.id] = error.localizedDescription }
            }
        }
    }
    // Failures belong to the filter, not to the mailbox loader. Preserve receipts
    // for moves completed before an error or cancellation, and stop further work.
    nonisolated private static func filterSpam(_ client: IMAP, profile p: Profile, folders: [IMAPFolder], rules: [SpamRule]) -> SpamFilterResult {
        var result = SpamFilterResult()
        let blocked = rules.filter { $0.belongs(to:p) && $0.blocked }
        guard !blocked.isEmpty else { return result }
        let destination = p.junkMailbox.flatMap { saved in saved.uppercased() == "INBOX" ? nil : folders.first(where:{ $0.name == saved })?.name }
            ?? MailboxNode.primaryFolders(folders).first(where: { $0.kind == .junk })?.id
        guard let junk = destination else {
            result.issue = "Regole antispam attive, ma la cartella Spam non è stata individuata."
            return result
        }
        var handled = Set<String>()
        do {
            for rule in blocked {
                try Task.checkCancellation()
                var query = MailSearch(); query.sender = rule.value
                for row in try client.search(query,folder:"INBOX") {
                    try Task.checkCancellation()
                    guard handled.insert(row.messageKey).inserted,
                          SpamRule.decision(row.senderHeader,profile:p,rules:rules) == true else { continue }
                    _ = try client.classifySpam(row.messageKey,folder:"INBOX",spam:true)
                    _ = try client.move(row.messageKey,folder:"INBOX",to:junk)
                    result.moved.append(row.messageKey)
                }
            }
        } catch {
            if !(error is CancellationError) { result.issue = error.localizedDescription }
        }
        return result
    }
    func conversation(_ p: Profile, mail: Letter, folder: String, uid: String, force: Bool = false) async throws -> ConversationResult {
        let key = ConversationCacheKey(p,folder:folder,uid:uid,revision:conversationRevision)
        if !force, let cached = conversationCache.get(key) { return cached }
        let folders = conversationFolders(for:p)
        let result = try await withIMAP(p) { client in
            let items = try client.related(to:mail,folders:folders,sourceFolder:folder,sourceID:uid)
            return ConversationResult(items:items,truncated:client.conversationTruncated)
        }
        try Task.checkCancellation()
        conversationCache.set(result,for:key,cost:max(1024,result.items.count * 2048))
        return result
    }
    func conversationContent(_ p: Profile, item: ConversationItem) async throws -> ParsedMail {
        let key = RemoteMessageKey(p,folder:item.folder,uid:item.row.messageKey)
        if let cached = bodyCache.get(key) { return cached }
        let content = try await withIMAP(p) { client in ParsedMail(try client.read(item.row.messageKey,folder:item.folder)) }
        try Task.checkCancellation()
        bodyCache.set(content,for:key,cost:content.cost)
        return content
    }
    func conversationFolders(for p: Profile) -> [String] {
        var seen = Set<String>()
        return ([mailboxName, "INBOX"] + [p.sentMailbox, primaryMailbox(.sent)].compactMap { $0 })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func origin(of row: Row) -> (Profile, String)? {
        guard row.url == nil, row.draftID == nil else { return nil }
        if let origin = row.origin, let account = profiles.first(where: { $0.id == origin.account && !$0.isDraft }) {
            return (account, origin.name)
        }
        if !folder.combinesMail, let profile, !profile.isDraft { return (profile, mailboxName) }
        return nil
    }
    var batchDestinations: [IMAPFolder] {
        guard !multipleSelection.isEmpty else { return [] }
        let rows = visible.filter { multipleSelection.contains($0.id) }
        let origins = rows.compactMap { origin(of: $0) }
        guard origins.count == multipleSelection.count, let first = origins.first, first.0.usesIMAP,
              origins.allSatisfy({ $0.0.id == first.0.id }) else { return [] }
        let sources = Set(origins.map(\.1))
        let junk = primaryMailbox(.junk, for: first.0)
        return (mailboxes[first.0.id] ?? []).filter { box in
            !sources.contains(box.name) && box.name != junk &&
                !(box.name.uppercased() == "INBOX" && junk.map(sources.contains) == true)
        }
    }
    func messageBatch(_ action: MessageBatchAction) -> MessageBatch? {
        guard !multipleSelection.isEmpty, !busy, !moving else { return nil }
        let rows = visible.filter { multipleSelection.contains($0.id) }
        guard rows.count == multipleSelection.count else { return nil }
        let destination: String?
        if case .move(let mailbox) = action {
            guard batchDestinations.contains(where: { $0.name == mailbox }) else { return nil }
            destination = mailbox
        } else { destination = nil }
        var items = [MessageBatch.Item](), permanent = 0, local = 0
        for row in rows {
            if case .trash = action, row.draftID == nil, let file = row.url, let root, !scanning {
                local += 1
                items.append(.init(id: row.id, subject: row.subject, operation: .archiveTrash(root: root, file: file)))
                continue
            }
            guard let (p, source) = origin(of: row) else { return nil }
            let operation: MessageBatch.RemoteAction
            switch action {
            case .mark(let seen):
                guard p.usesIMAP else { return nil }
                operation = .mark(seen: seen)
            case .archive:
                guard let archive = primaryMailbox(.archive, for: p), archive != source,
                      archive != primaryMailbox(.junk, for: p) else { return nil }
                operation = .move(archive)
            case .move:
                guard let destination else { return nil }
                operation = .move(destination)
            case .trash:
                if p.usesIMAP {
                    guard let trash = primaryMailbox(.trash, for: p), trash != primaryMailbox(.junk, for: p) else { return nil }
                    if trash == source { permanent += 1; operation = .delete }
                    else { operation = .move(trash) }
                } else { permanent += 1; operation = .delete }
            }
            let key = RemoteMessageKey(p, folder: source, uid: row.messageKey)
            items.append(.init(id: row.id, subject: row.subject, operation: .remote(key,operation)))
        }
        let title: String
        switch action {
        case .mark(let seen): title = seen ? "Segna come letti" : "Segna come non letti"
        case .archive: title = "Archivia"
        case .move(let mailbox): title = "Sposta in " + IMAPFolder(name: mailbox).title
        case .trash:
            if permanent == items.count { title = "Elimina dal server" }
            else if permanent > 0 { title = "Sposta o elimina" }
            else { title = "Sposta nel Cestino" }
        }
        return MessageBatch(view: viewRequest, items: items, title: title, permanentCount: permanent, localTrashCount: local)
    }

    func runMessageBatch(_ batch: MessageBatch) {
        guard !busy, !moving, batch.view == viewRequest,
              Set(batch.items.map(\.id)) == multipleSelection,
              multipleSelection.isSubset(of: Set(visible.map(\.id))) else {
            error = "La selezione o la casella è cambiata. Scegli di nuovo i messaggi."
            return
        }
        moving = true
        status = "Operazione su \(batch.count) messaggi…"
        Task {
            defer { moving = false }
            var completed = [MessageBatch.Item](), failures = [String]()
            for item in batch.items {
                do {
                    switch item.operation {
                    case .archiveTrash(let originalRoot, let file):
                        guard root == originalRoot else { throw MailError("L’archivio selezionato è cambiato.") }
                        try await Task.detached { try Self.trashArchiveFile(file, under: originalRoot) }.value
                    case .remote(let key, let action):
                        if case .mark = action, let pending = pendingSeen[key]?.task { await pending.value }
                        guard let profile = profiles.first(where: key.matches), !profile.isDraft else {
                            throw MailError("Il profilo di posta è cambiato.")
                        }
                        try await withIncoming(profile) { connection in
                            switch (connection, action) {
                            case (.imap(let client), .mark(let seen)): try client.mark(key.uid, folder: key.folder, seen: seen)
                            case (.imap(let client), .move(let target)): _ = try client.move(key.uid, folder: key.folder, to: target)
                            case (.imap(let client), .delete): try client.delete(key.uid, folder: key.folder)
                            case (.pop(let client), .delete): _ = try client.act(uid: key.uid, delete: true)
                            default: throw MailError("Questa operazione non è disponibile per l’account.")
                            }
                        }
                        if case .mark(let seen) = action { confirmRead(key, unread: !seen) }
                    }
                    completed.append(item)
                } catch { failures.append(item.subject + " · " + error.localizedDescription) }
            }
            var removed = Set<String>(), local = Set<String>(), destinations = Set<RemoteMailbox>()
            var mailboxChanged = false
            for item in completed {
                switch item.operation {
                case .archiveTrash(let originalRoot, _):
                    if root == originalRoot { local.insert(item.id); removed.insert(item.id) }
                case .remote(let key, let action):
                    if case .mark = action { continue }
                    if case .move(let name) = action {
                        lastMove = nil
                        if profiles.contains(where:key.matches) { destinations.insert(RemoteMailbox(account:key.account,name:name)) }
                    }
                    mailboxChanged = true
                    if let id = removeFromCacheAndFindRow(key) { removed.insert(id) }
                }
            }
            if mailboxChanged || !local.isEmpty { listRevision += 1 }
            removeDisplayedMessages(removed, archivedIDs: local)
            let summary = "\(completed.count) di \(batch.count) messaggi elaborati."
            if viewRequest == batch.view { status = summary }
            if !failures.isEmpty {
                error = ([summary] + failures.prefix(5) + (failures.count > 5 ? ["Altri \(failures.count - 5) messaggi non elaborati."] : [])).joined(separator: "\n")
            }
            if !folder.combinesMail, let profile,
               destinations.contains(RemoteMailbox(account:profile.id,name:mailboxName)) { refresh() }
        }
    }

    func withIMAP<T>(_ p: Profile, timeout: TimeInterval = 120, _ operation: @escaping (IMAP) throws -> T) async throws -> T {
        try await withIMAPConnection(p,timeout:timeout) { try operation($0) }
    }
    private func withIMAPConnection<T>(_ p: Profile, timeout: TimeInterval = 120, _ operation: @Sendable @escaping (IMAP) async throws -> T) async throws -> T {
        let session = sessionPasswords[p.id], control = MailOperation(timeout:timeout)
        let epoch = connectionEpochs[p.id] ?? UUID(); connectionEpochs[p.id] = epoch
        let key = IMAPLeaseKey(p,epoch:epoch), pooled = reuseConnections, pool = imapPool, system = systemIMAP
        let task = Task.detached { [openIMAP] in
            try await MailOperation.$current.withValue(control) {
                try control.check()
                func makeClient() async throws -> IMAP {
                    if !system { return try openIMAP(p,session) }
                    let secret = try Secrets.forProfile(p,session:session)
                    guard await self.connectionIsCurrent(p,epoch:epoch) else { throw CancellationError() }
                    try control.check()
                    guard !p.popUser.isEmpty, !secret.pop.isEmpty else { throw MailError("Inserisci nome utente e password di ricezione nel profilo.") }
                    return try IMAP(TLSWire(host:p.popHost,port:p.popPort),user:p.popUser,password:secret.pop)
                }
                if !pooled {
                    let client = try await makeClient()
                    defer { client.logout() }
                    try control.check()
                    return try await operation(client)
                }
                var client = try await pool.acquire(key)
                do {
                    if let previous = client {
                        previous.bind(control)
                        do { try previous.noop() }
                        catch { previous.close(); client = nil; try control.check() }
                    }
                    if client == nil { client = try await makeClient() }
                    guard let connected = client else { throw MailError("Connessione IMAP non disponibile.") }
                    connected.bind(control)
                    try control.check()
                    let result = try await operation(connected)
                    await pool.release(key,client:connected)
                    return result
                } catch {
                    client?.close(); await pool.release(key,client:nil)
                    throw error
                }
            }
        }
        return try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ control.cancel(); task.cancel() })
    }

    func deleteRemote() {
        guard !moving, selected != nil, let key = selectedKey, let p = profile, !p.usesIMAP || inTrash else { return }
        let name = mailboxName, view = viewRequest
        let keyIdentity = RemoteMessageKey(p,folder:name,uid:key)
        remote(p, { client in
            switch client {
            case .imap(let c): try c.delete(key, folder: name)
            case .pop(let c): _ = try c.act(uid: key, delete: true)
            }
        }) { _ in
            self.removeRemoteMessage(keyIdentity)
            if self.viewRequest == view { self.status = "Messaggio eliminato dal server." }
        }
    }
    func toggleRead() {
        guard let id = selected, let key = selectedKey, let p = profile, let unread = inbox.first(where: { $0.id == id })?.unread else { return }
        let name = mailboxName, identity = RemoteMessageKey(p,folder:mailboxName,uid:key)
        let pending = pendingSeen[identity]?.task
        remote(p, changesMailbox:false, { client in
            if let pending { await pending.value }
            if case .imap(let c) = client { try c.mark(key, folder: name, seen: unread) }
        }) { _ in self.confirmRead(identity,unread:!unread) }
    }
    func move(to destination: String) {
        guard !moving, let id = selectedKey, let p = profile, p.usesIMAP, destination != mailboxName else { return }
        if destination == primaryMailbox(.junk) { confirmSpam = true; return }
        if mailboxName == primaryMailbox(.junk) && destination.uppercased() == "INBOX" { classifySpam(false); return }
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
                guard profiles.contains(where:RemoteMessageKey(p,folder:from,uid:id).matches) else { return }
                let receipt = movedID.map { UndoMailboxMove(profile:p, original:from, destination:to, movedID:$0) }
                if let receipt, !profiles.contains(where: receipt.matches) { return }
                listRevision += 1
                lastMove = undo ? nil : receipt
                if folder.combinesMail {
                    if let row = inbox.first(where: { $0.origin == RemoteMailbox(account:p.id,name:from) && $0.messageKey == id }) {
                        removeDisplayedMessage(row.id)
                    }
                    refresh()
                }
                else if profile?.id == p.id {
                    if mailboxName == from {
                        if inbox.contains(where: { $0.id == id }) {
                            removeDisplayedMessage(id)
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

    private func accountPage(_ p: Profile, criteria: MailSearch?, more: Bool, count: Int,
                             previous: [Row], progress initial: AccountSearchProgress?) async -> CollectedPage {
        let searchNeedsFolders = p.usesIMAP && criteria != nil && initial?.pendingFolders == nil
        let token: UUID?
        if searchNeedsFolders {
            token = loadingMailboxes.contains(p.id) ? nil : beginMailboxes(p)
        } else {
            token = criteria == nil ? beginMailboxDiscoveryIfNeeded(p) : nil
        }
        let before = more ? oldestUID(previous) : nil
        let excluded = more ? Set(previous.map(\.messageKey)) : []
        do {
            let page = try await withIncoming(p) { session -> CollectedPage in
                var page = CollectedPage(account:p.id)
                func add(_ rows: [Row], in name: String) {
                    page.rows += rows.map { original in var row = original; row.origin = RemoteMailbox(account:p.id,name:name); return row }
                }
                switch session {
                case .imap(let client):
                    var folders = [IMAPFolder]()
                    if token != nil || searchNeedsFolders {
                        folders = try client.folders()
                        if let token {
                            let discovered = folders
                            DispatchQueue.main.async { self.finishMailboxes(p,token:token,folders:discovered) }
                        }
                    }
                    if let criteria {
                        var progress = initial ?? AccountSearchProgress()
                        // Posta in arrivo e Inviati per prime: in ordine alfabetico finivano oltre la prima pagina.
                        var pending = ArraySlice(progress.pendingFolders ?? IMAPFolder.searchOrder(folders).map { FolderSearchProgress(mailbox:$0) })
                        var retry = [FolderSearchProgress]()
                        var visited = 0
                        while page.rows.count < 50, visited < 10, var next = pending.popFirst() {
                            try Task.checkCancellation(); try MailOperation.current?.check()
                            visited += 1
                            let box = next.mailbox
                            do {
                                add(try client.search(criteria,folder:box.name,limit:50 - page.rows.count,before:next.cursor),in:box.name)
                                if client.searchHasMore {
                                    next.cursor = client.searchCursor
                                    next.issue = nil
                                    pending.insert(next,at:pending.startIndex)
                                    break
                                }
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                next.issue = p.displayName + " / " + box.title + " · " + error.localizedDescription
                                retry.append(next)
                            }
                        }
                        // Failed folders keep their cursor and go behind the unvisited folders.
                        let remaining = Array(pending) + retry
                        progress.pendingFolders = remaining
                        page.issues = remaining.compactMap(\.issue)
                        page.more = !remaining.isEmpty
                        page.progress = progress; page.total = page.rows.count
                    } else {
                        let result = try client.list("INBOX",limit:more ? 50 : count,before:before)
                        add(result.rows,in:"INBOX"); page.total = result.total
                        page.more = (more ? previous.count : 0) + page.rows.count < result.total && !page.rows.isEmpty
                    }
                case .pop(let client):
                    if let criteria {
                        let result = try client.searchPage(criteria,limit:50,after:initial?.cursor,newestFirst:true)
                        add(result.rows,in:"INBOX"); page.total = page.rows.count; page.more = result.more
                        var progress = AccountSearchProgress(); progress.cursor = result.cursor; page.progress = progress
                    } else {
                        let result = try client.list(limit:more ? 50 : count,excluding:excluded)
                        add(result.rows,in:"INBOX"); page.total = result.total
                        page.more = (more ? previous.count : 0) + page.rows.count < result.total && !page.rows.isEmpty
                    }
                }
                return page
            }
            return page
        } catch {
            if let token { failMailboxes(p,token:token,error:error) }
            var page = CollectedPage(account:p.id); page.succeeded = false
            if !(error is CancellationError) { page.issues = [p.displayName + " · " + error.localizedDescription] }
            return page
        }
    }

    private func collect(more: Bool) {
        collectionTask?.cancel()
        let criteria = folder == .globalSearch ? appliedQuery : nil
        guard folder != .globalSearch || criteria != nil else { collecting = false; collectionNote = ""; return }
        let accounts = profiles.filter { !$0.isDraft && $0.hasIncomingSettings && (criteria?.account == nil || criteria?.account == $0.id) }
        let active = more ? accounts.filter { moreAccounts.contains($0.id) } : accounts
        let previous = inbox, progress = more ? searchProgress : [:]
        let localAfter = more ? localSearchCursor : nil, searchLocal = criteria != nil && (!more || localSearchMore)
        let localRoot = root, index = archived, savedDrafts = drafts, allProfiles = profiles
        let count = more ? limit + 50 : limit, revision = listRevision, flags = flagRevision
        if !more { searchProgress.removeAll(); moreAccounts.removeAll(); localSearchMore = false; localSearchCursor = nil }
        collecting = true; collectionNote = "Caricamento…"
        collectionTask = Task {
            var results = previous, issues = [String](), totals = loadedTotals
            let valid = Set(accounts.map(\.id))
            results.removeAll { $0.origin.map { !valid.contains($0.account) } ?? (criteria == nil) }
            totals = totals.filter { valid.contains($0.key) }
            @MainActor func removeDiscardedDrafts() {
                guard criteria != nil else { return }
                let liveDrafts = Set(drafts.map(\.id))
                results.removeAll { $0.draftID.map { !liveDrafts.contains($0) } ?? false }
            }
            await withTaskGroup(of:CollectedPage.self) { group in
                if searchLocal, let criteria {
                    group.addTask {
                        let task = Task.detached {
                            try MailSearch.localResults(criteria,root:localRoot,drafts:savedDrafts,profiles:allProfiles,
                                                       index:index.isEmpty ? nil : index,limit:50,after:localAfter)
                        }
                        var page = CollectedPage(account:nil)
                        do {
                            let local = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
                            page.rows = local.rows; page.issues = local.issues; page.more = local.more; page.localCursor = local.cursor
                        } catch { page.succeeded = false; if !(error is CancellationError) { page.issues = [error.localizedDescription] } }
                        return page
                    }
                }
                var next = 0
                func addAccount(_ p: Profile) {
                    let rows = previous.filter { $0.origin?.account == p.id }, state = progress[p.id]
                    group.addTask { await self.accountPage(p,criteria:criteria,more:more,count:count,previous:rows,progress:state) }
                }
                while next < min(3,active.count) { addAccount(active[next]); next += 1 }
                while let page = await group.next() {
                    guard !Task.isCancelled else { group.cancelAll(); return }
                    if revision != listRevision { group.cancelAll(); refresh(); return }
                    if page.succeeded {
                        if !more { results.removeAll { $0.origin?.account == page.account } }
                        let known = Set(results.map(\.id)); results += page.rows.filter { !known.contains($0.id) }
                        if let id = page.account {
                            totals[id] = page.total
                            if page.more { moreAccounts.insert(id) } else { moreAccounts.remove(id) }
                            if let state = page.progress { searchProgress[id] = state }
                        } else { localSearchMore = page.more; localSearchCursor = page.localCursor }
                    } else if criteria != nil, let id = page.account { moreAccounts.insert(id) }
                    issues += page.issues
                    removeDiscardedDrafts()
                    inbox = mergeReadFlags(results,since:flags).sorted { ($0.sentAt ?? .distantPast,$0.id) > ($1.sentAt ?? .distantPast,$1.id) }
                    total = criteria == nil ? totals.values.reduce(0,+) : inbox.count
                    hasMoreMessages = !moreAccounts.isEmpty || localSearchMore
                    collectionNote = issues.isEmpty ? "Caricamento…" : "Risultati parziali · " + issues.joined(separator:"\n")
                    if let id = page.account, let p = accounts.first(where:{ $0.id == id }), criteria == nil && !more && page.succeeded { applySpamRules(p) }
                    if page.account != nil && next < active.count { addAccount(active[next]); next += 1 }
                }
            }
            guard !Task.isCancelled else { return }
            guard revision == listRevision else { refresh(); return }
            removeDiscardedDrafts()
            inbox = mergeReadFlags(results,since:flags).sorted { ($0.sentAt ?? .distantPast,$0.id) > ($1.sentAt ?? .distantPast,$1.id) }
            total = criteria == nil ? totals.values.reduce(0,+) : inbox.count
            hasMoreMessages = !moreAccounts.isEmpty || localSearchMore
            loadedTotals = totals; limit = count
            if selected != nil && !inbox.contains(where:{ $0.id == selected }) { cancelRead(); selected = nil; raw = nil }
            if selected != nil { conversationRevision += 1 }
            collecting = false
            collectionNote = issues.isEmpty ? "" : "Risultati parziali · " + issues.joined(separator:"\n")
        }
    }
}
