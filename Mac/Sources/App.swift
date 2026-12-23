import SwiftUI
import AppKit

// Use the property wrapper available in standalone Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor final class MailAppDelegate: NSObject, NSApplicationDelegate {
    var flush: () -> Bool = { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        flush() ? .terminateNow : .terminateCancel
    }
}

@main struct MailGeekApp: App {
    @NSApplicationDelegateAdaptor(MailAppDelegate.self) private var delegate
    @StateObject private var store = Store()
    var body: some Scene {
        Window("MailGeek", id: "posta") {
            Reader(store:store).onAppear {
                delegate.flush = {
                    do { try store.flushScheduledDrafts(); return true }
                    catch { store.error = "Salvataggio delle bozze prima dell’uscita: " + error.localizedDescription; return false }
                }
            }
        }
            .defaultSize(width: 1120, height: 690)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Apri archivio…") { store.openArchive() }.keyboardShortcut("o")
                    Button("Importa profili da INI…") { store.importINI() }
                }
            }
    }
}

enum Editor: Identifiable {
    case profile(Profile), draft(Draft), profiles, contacts, signatures, spamRules, uploadService
    var id: String {
        switch self { case .profile(let p): return p.id.uuidString; case .draft(let d): return d.id.uuidString; case .profiles: return "profiles"; case .contacts: return "contacts"; case .signatures: return "signatures"; case .spamRules: return "spamRules"; case .uploadService: return "uploadService" }
    }
}

struct Reader: View {
    @ObservedObject var store: Store
    @ViewState private var editor: Editor?
    @AppStorage("reader.geekAppearance") private var geek = false
    @ViewState private var source = false
    @ViewState private var openConversation: ConversationSelection?
    @ViewState private var confirmDelete = false
    @ViewState private var confirmBatch = false
    @ViewState private var pendingBatch: MessageBatch?
    @ViewState private var confirmForwardAttachments = false
    @ViewState private var forwardDraft: Draft?
    @ViewState private var forwardFiles = [MailFile]()
    @ViewState private var forwarding = false
    @AppStorage("reader.sidebarWidth") private var sidebarWidth = 238.0
    @AppStorage("reader.listWidth") private var listWidth = ReaderLayout.listRange.lowerBound
    private var isLocalArchive: Bool {
        store.folder.isLocalArchive
    }
    private var title: String {
        switch store.folder {
        case .unified: return "Arrivo unificato"
        case .globalSearch: return "Ricerca nella posta"
        case .drafts: return "Bozze locali"
        case .archive(let group): return group ?? "Archivio locale"
        case .local(_,let kind): return kind.rawValue
        case .inbox: return "Posta in arrivo"
        case .mailbox(let id,let name):
            let folders = store.mailboxes[id] ?? []
            if let primary = MailboxNode.primaryFolders(folders).first(where: { $0.id == name }) { return primary.title }
            if let kind = folders.first(where: { $0.name == name })?.kind, !MailboxKind.primaryIMAP.contains(kind) { return kind.rawValue }
            return IMAPFolder(name:name).title
        }
    }
    private var emptyListText: String {
        if store.collecting || store.busy { return "Caricamento…" }
        if isLocalArchive && store.archiveProblem != nil { return "Archivio locale non disponibile" }
        if store.folder == .globalSearch && store.appliedQuery == nil { return "Inserisci un testo o scegli un filtro." }
        if store.folder == .globalSearch && store.hasMoreMessages { return "Nessun risultato in questa pagina. Carica altri risultati per continuare." }
        if store.folder == .globalSearch || !store.search.isEmpty { return "Nessun risultato" }
        return "Nessun messaggio in questa cartella"
    }
    private func originLabel(_ row: Row) -> String {
        guard let origin = row.origin, let p = store.profiles.first(where:{ $0.id == origin.account }) else {
            return row.draftID == nil ? "Archivio locale" : "Bozze locali"
        }
        let name = p.displayName == p.address || p.address.isEmpty ? p.displayName : p.displayName + " · " + p.address
        return store.folder == .globalSearch ? name + " · " + IMAPFolder(name:origin.name).title : name
    }
    private var trashTitle: String {
        if !store.multipleSelection.isEmpty { return store.messageBatch(.trash)?.title ?? "Cestino" }
        guard let p = store.profile else { return "Sposta nel Cestino del Mac" }
        return p.usesIMAP && !store.inTrash ? "Sposta nel Cestino" : "Elimina definitivamente dal server"
    }
    private var trashDisabled: Bool {
        if !store.multipleSelection.isEmpty { return store.messageBatch(.trash) == nil }
        return store.selected == nil || store.busy || store.moving || store.folder == .drafts ||
            store.selectedDraft != nil || (store.profile == nil && store.scanning)
    }
    private func trashSelection() {
        if !store.multipleSelection.isEmpty {
            if let batch = store.messageBatch(.trash) { startBatch(batch) }
        } else if store.profile?.usesIMAP == true && !store.inTrash {
            if let trash = store.primaryMailbox(.trash) { store.move(to: trash) }
            else { store.error = "Cestino IMAP non individuato. Scegli la cartella con Messaggio → Sposta in." }
        } else { confirmDelete = true }
    }
    @ViewBuilder private var archiveButton: some View {
        if let batch = store.messageBatch(.archive) {
            Button { startBatch(batch) } label: { Label(batch.title, systemImage: "archivebox") }
                .help("Sposta i messaggi selezionati in Archivio")
        } else if store.multipleSelection.isEmpty, let archive = store.primaryMailbox(.archive), archive != store.mailboxName {
            Button { store.move(to: archive) } label: { Label("Archivia", systemImage: "archivebox") }
                .help("Sposta in Archivio").disabled(store.selected == nil || store.busy || store.moving)
        }
    }
    private func editProfile(_ p: Profile?) {
        editor = .profile(p ?? .newIMAP)
    }
    private func compose(_ mode: String = "", message: Letter? = nil, all: Bool = false) {
        var d = Draft()
        if !mode.isEmpty, let m = message ?? store.displayedMail ?? store.raw.map(Letter.init) {
            store.prepareReplySender(&d)
            let reply = mode == "Re"
            if reply {
                d.linkReply(to: m)
                do {
                    if all {
                        let lists = try replyAllRecipients(to:m,ownAddress:store.profile?.address)
                        d.to = lists.to.joined(separator:", ")
                        if !lists.cc.isEmpty { d.cc = lists.cc.joined(separator:", ") }
                    } else {
                        d.to = try replyRecipients(to:m,ownAddress:store.profile?.address).joined(separator:", ")
                    }
                }
                catch { store.error = error.localizedDescription; return }
            }
            let subject = store.subject(m["subject"],from:m["from"],profile:store.profile)
            d.subject = subject.lowercased().hasPrefix(mode.lowercased()+":") ? subject : mode + ": " + subject
            d.quote = (reply ? m.body.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") : "----- Messaggio originale -----\nDa: " + m["from"] + "\nData: " + m["date"] + "\n\n" + m.body)
            if !reply {
                let files = m.attachments()
                if !files.isEmpty {
                    forwardDraft = d; forwardFiles = files; confirmForwardAttachments = true
                    return
                }
            }
        }
        editor = .draft(d)
    }
    // Chiede la scelta prima di copiare gli allegati nella nuova bozza.
    private func finishForward(includeAttachments: Bool) {
        guard let draft = forwardDraft else { return }
        let files = includeAttachments ? forwardFiles : []
        forwardDraft = nil; forwardFiles = []; forwarding = true
        Task {
            defer { forwarding = false }
            do { editor = .draft(try await store.prepareForward(draft,files:files)) }
            catch { store.error = "Preparazione dell’inoltro: " + error.localizedDescription }
        }
    }
    private var sidebar: some View {
        MailSidebar(store:store, geek:geek, compose:{ compose() }, edit:editProfile,manage:{ editor = .profiles })
    }
    private var mailList: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title2.bold()).lineLimit(1)
                if isLocalArchive, let issue = store.archiveProblem {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                    if let root = store.root {
                        Text(root.path).font(.caption).foregroundStyle(.secondary).lineLimit(3).help(root.path).textSelection(.enabled)
                    }
                    HStack {
                        Button("Apri archivio…") { store.openArchive() }
                        Button("Riprova") { store.refresh() }.disabled(store.scanning)
                    }
                }
                if store.folder == .drafts && store.unreadableDraftCount > 0 {
                    let count = store.unreadableDraftCount
                    Label(count == 1 ? "1 bozza illeggibile" : "\(count) bozze illeggibili", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                }
                if store.folder == .globalSearch {
                    SearchControls(store:store)
                } else {
                    TextField("Filtra questa lista", text: $store.search).textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if !store.search.isEmpty {
                                store.query = MailSearch(text:store.search); store.submitSearch()
                            }
                        }.help("Premi Invio per cercare in tutta la posta")
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if store.visible.isEmpty {
                VStack(spacing: 12) {
                    Text(emptyListText).foregroundStyle(.secondary)
                    if store.search.isEmpty && store.folder != .globalSearch {
                        if store.profile != nil || store.folder == .unified { Button("Controlla posta") { store.refresh() }.disabled(store.busy) }
                        else if store.folder == .drafts { Button("Scrivi") { compose() } }
                        else if store.root == nil { Button("Apri archivio…") { store.openArchive() } }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.visible, selection: Binding(get: { store.listSelection }, set: store.setListSelection)) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if row.unread == true { Circle().fill(Color.accentColor).frame(width: 7,height: 7).accessibilityLabel("Non letto") }
                            if row.hasAttachments { Image(systemName:"paperclip").accessibilityLabel("Allegati") }
                            else if !row.attachmentStatusKnown { Image(systemName:"ellipsis.circle").foregroundStyle(.secondary).help("Gli allegati saranno verificati all’apertura") }
                            Text(store.subject(for:row)).fontWeight(row.unread == false ? .regular : .semibold).lineLimit(2)
                        }
                        if store.folder.combinesMail {
                            Text(originLabel(row)).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if !row.from.isEmpty { Text(row.from).lineLimit(1) }
                        if !row.date.isEmpty { Text(row.date).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }.padding(.vertical,4).tag(row.id)
                }.listStyle(.inset)
            }
            if (store.folder.combinesMail || store.profile != nil) && store.hasMoreMessages {
                Button(store.folder == .globalSearch ? "Carica altri risultati" : store.folder == .unified ? "Carica altri 50 per account" : "Carica altri 50") { store.refresh(more: true) }.padding(8).disabled(store.busy || store.collecting)
            }
        }
    }
    private func startBatch(_ batch: MessageBatch) {
        if batch.requiresConfirmation {
            pendingBatch = batch
            confirmBatch = true
        } else { store.runMessageBatch(batch) }
    }
    private var batchDetail: some View {
        VStack(spacing: 12) {
            Text("\(store.multipleSelection.count) messaggi selezionati").font(.title2.bold())
            if store.moving {
                ProgressView("Operazione in corso…").controlSize(.small)
            } else {
                if let read = store.messageBatch(.mark(seen: true)), let unread = store.messageBatch(.mark(seen: false)) {
                    HStack {
                        Button(read.title) { startBatch(read) }
                        Button(unread.title) { startBatch(unread) }
                    }
                }
                if let archive = store.messageBatch(.archive) { Button(archive.title) { startBatch(archive) } }
                let destinations = store.batchDestinations
                if !destinations.isEmpty {
                    Menu("Sposta in") {
                        ForEach(destinations) { box in
                            Button(box.title) {
                                if let batch = store.messageBatch(.move(box.name)) { startBatch(batch) }
                            }
                        }
                    }.fixedSize().disabled(store.busy)
                }
                if let trash = store.messageBatch(.trash) { Button(trash.title) { startBatch(trash) } }
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var detail: some View {
        if !store.multipleSelection.isEmpty {
            batchDetail
        } else if let draft = store.selectedDraft {
            VStack(alignment:.leading,spacing:12) {
                Text(draft.subject.isEmpty ? "(Senza oggetto)" : draft.subject).font(.title2.bold())
                Text(draft.to)
                if let cc = draft.cc, !cc.isEmpty { Text("Cc: " + cc).foregroundStyle(.secondary) }
                if let bcc = draft.bcc, !bcc.isEmpty { Text("Ccn: " + bcc).foregroundStyle(.secondary) }
                Button(draft.submitted ? "Completa archiviazione…" : "Riprendi bozza…") { editor = .draft(draft) }
                ScrollView { Text(draft.outgoingBody).frame(maxWidth:.infinity,alignment:.leading) }
            }.padding()
        } else if let data = store.raw {
            let mail = store.displayedMail ?? Letter(data)
            let files = store.receivedFiles
            let subject = mail["subject"].isEmpty ? "(Senza oggetto)" : store.subject(mail["subject"],from:mail["from"],profile:store.profile)
            let conversation = conversationSelection(for: mail)
            let showsConversation = conversation != nil && conversation == openConversation && !source
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    MailMessageView(mail: mail, subject: subject, text: source ? legacyText(data) : store.displayedText,
                                    formatted: store.formattedBody, linkedText: store.displayedLinkedText, source: source)
                        .id(store.selected)
                        .opacity(showsConversation ? 0 : 1)
                        .allowsHitTesting(!showsConversation)
                        .accessibilityHidden(showsConversation)
                    if showsConversation, let conversation, let profile = store.profile {
                        ConversationView(store: store, profile: profile, mail: mail, folder: conversation.folder, rowID: conversation.row) { linked in
                            compose("Re", message: linked)
                        }.id(conversation)
                    }
                }.frame(maxHeight: .infinity)
                Divider()
                if let conversation, !source {
                    Button(showsConversation ? "Torna al messaggio" : "Mostra conversazione") {
                        openConversation = showsConversation ? nil : conversation
                    }.padding(.horizontal, 10).padding(.vertical, 5)
                    Divider()
                }
                if !files.isEmpty {
                    HStack {
                        Image(systemName:"paperclip")
                        Text("\(files.count) " + (files.count == 1 ? "allegato" : "allegati"))
                        Spacer()
                        Menu("Salva allegato…") {
                            ForEach(files.indices,id:\.self) { i in Button(files[i].name) { store.exportAttachment(files[i]) } }
                        }.fixedSize()
                    }.padding(.horizontal,10).padding(.vertical,5)
                    Divider()
                }
                HStack {
                    Toggle("Sorgente", isOn: $source).toggleStyle(.checkbox)
                        .onChange(of: source) { value in if value { openConversation = nil } }
                    Spacer(minLength: 0)
                    if let p = store.profile, p.usesIMAP, let row = store.inbox.first(where: { $0.id == store.selected }) {
                        Menu("Messaggio") {
                            Button(row.unread == true ? "Segna come letto" : "Segna come non letto") { store.toggleRead() }
                            Menu("Sposta in") {
                                ForEach((store.mailboxes[p.id] ?? []).filter { $0.name != store.mailboxName }) { box in
                                    Button(box.title) { store.move(to: box.name) }
                                }
                            }
                        }.fixedSize().disabled(store.busy || store.moving)
                    }
                    Button("Salva .eml…") { store.export() }
                }.padding(10)
            }.onChange(of: store.selected) { _ in openConversation = nil }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "envelope.open").font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                Text(store.busy ? "Lettura della posta…" : "Seleziona un messaggio").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func conversationSelection(for mail: Letter) -> ConversationSelection? {
        guard let profile = store.profile, profile.usesIMAP, let id = store.selectedKey,
              !MessageLinks(mail).all.isEmpty else { return nil }
        return ConversationSelection(profile: profile.id, folder: store.mailboxName, row: id)
    }
    private func divider(at x: Double, width: Double, label: String, resize: @escaping (Double) -> Void) -> some View {
        ReaderDivider(width: width, resize: resize)
            .frame(width: 9)
            .frame(maxHeight: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(width)) punti")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(width + 8)
                case .decrement: resize(width - 8)
                @unknown default: break
                }
            }
            .offset(x: x - 4)
    }
    private var columns: some View {
        GeometryReader { area in
            let layout = ReaderLayout(width: area.size.width, sidebar: sidebarWidth, list: listWidth)
            let rule = ReaderLayout.divider
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    sidebar.frame(width: layout.sidebar).clipped()
                    Color(nsColor: .separatorColor).frame(width: rule)
                    mailList.frame(width: layout.list).clipped()
                    Color(nsColor: .separatorColor).frame(width: rule)
                    detail.frame(width: max(0, area.size.width - layout.sidebar - layout.list - 2 * rule),
                                 height: area.size.height).clipped()
                }
                divider(at: layout.sidebar, width: layout.sidebar, label: "Larghezza barra laterale") { width in
                    sidebarWidth = layout.resizingSidebar(to: width)
                }
                divider(at: layout.sidebar + rule + layout.list, width: layout.list, label: "Larghezza elenco messaggi") { width in
                    listWidth = layout.resizingList(to: width)
                }
            }
        }
    }
    private var readerContent: some View {
        VStack(spacing: 0) {
            columns
            Divider()
            HStack {
                if store.collecting || store.busy || store.scanning || store.moving { ProgressView().controlSize(.small) }
                if !store.collectionNote.isEmpty {
                    if store.collecting { Text(store.collectionNote).lineLimit(1) }
                    else { Button("Risultati parziali · Dettagli") { store.error = store.collectionNote } }
                }
                Text(store.status.isEmpty ? (store.scanning ? "Apertura archivio…" : "\(store.visible.count) messaggi") : store.status).lineLimit(2)
                if !store.filteringSpam.isEmpty { Text("Filtro antispam…") }
                if !store.spamIssues.isEmpty {
                    Menu("Antispam: attenzione") {
                        Button("Dettagli…") {
                            store.error = store.spamIssues.map { id,issue in
                                (store.profiles.first(where:{ $0.id == id })?.displayName ?? "Account") + " · " + issue
                            }.sorted().joined(separator:"\n")
                        }
                        Button("Riprova filtro") { store.retrySpamFilters() }
                    }.fixedSize()
                }
                Spacer()
                if store.lastMove != nil {
                    Button("Annulla spostamento") { store.undoMove() }.disabled(store.moving)
                }
            }.padding(.horizontal,12).padding(.vertical,5).font(.caption).foregroundStyle(.secondary)
        }.frame(minWidth: 790, minHeight: 450)
        .onChange(of: store.selected) { id in source = false; store.read(id) }
        .onChange(of: store.search) { _ in store.restrictListSelectionToVisibleRows() }
        .onChange(of: store.inbox) { _ in if !store.multipleSelection.isEmpty { store.restrictListSelectionToVisibleRows() } }
        .onChange(of: store.archived) { _ in if !store.multipleSelection.isEmpty { store.restrictListSelectionToVisibleRows() } }
        .preferredColorScheme(geek ? .light : .dark)
    }

    @ToolbarContentBuilder private var readerToolbar: some ToolbarContent {
        ToolbarItemGroup {
            AppearanceSwitch(geek:$geek)
            if !geek { Button { compose() } label: { Label("Scrivi",systemImage:"square.and.pencil") }.help("Scrivi un messaggio").keyboardShortcut("n") }
            Button { store.refresh() } label: { Label("Aggiorna",systemImage:"arrow.clockwise") }.disabled(store.busy || store.scanning || (!store.folder.combinesMail && store.folder != .drafts && store.root == nil && store.profile == nil)).keyboardShortcut("r")
            Button { store.select(.globalSearch) } label: { Label("Cerca in tutta la posta",systemImage:"magnifyingglass") }
                .help("Cerca in tutta la posta").keyboardShortcut("f",modifiers:[.command,.shift])
        }
        ToolbarItemGroup {
            Button { compose("Re") } label: { Label("Rispondi",systemImage:"arrowshape.turn.up.left") }.disabled(store.raw == nil)
            Button { compose("Re", all: true) } label: { Label("Rispondi a tutti",systemImage:"arrowshape.turn.up.left.2") }
                .help("Rispondi al mittente e agli altri destinatari").disabled(store.raw == nil)
            Button { compose("Fwd") } label: { Label("Inoltra",systemImage:"arrowshape.turn.up.right") }.disabled(store.raw == nil || forwarding)
            Button { store.confirmSpam = true } label: { Label("Spam",systemImage:"exclamationmark.octagon") }
                .help("Sposta in Spam e blocca il mittente o il dominio").disabled(!store.canClassifySpam || store.spamSender == nil)
            Button { store.classifySpam(false) } label: { Label("Non è spam",systemImage:"checkmark.shield") }
                .help("Consenti il mittente e recupera il messaggio dalla cartella Spam").disabled(!store.canClassifySpam || store.spamSender == nil)
        }
        ToolbarItemGroup {
            archiveButton
            Button(action: trashSelection) {
                Label(trashTitle, systemImage:"trash")
            }.help(trashTitle).disabled(trashDisabled)
            Menu {
                Button("Apri archivio…") { store.openArchive() }
                Button("Importa profili da INI…") { store.importINI() }
                Button("Gestisci profili…") { editor = .profiles }
                Button("Nuovo profilo…") { editProfile(nil) }
                if let p = store.profile { Button("Modifica profilo…") { editProfile(p) } }
                Button("Gestisci firme…") { editor = .signatures }
                Button("Rubrica…") { editor = .contacts }
                Button("Regole antispam…") { editor = .spamRules }
                Button("Richiesta di file…") { editor = .uploadService }
                if !store.uploadAddress.isEmpty {
                    Button("Copia link per richiesta di file") {
                        Task {
                            do { UploadService.copy(try await store.uploadLink()); store.status = "Link di caricamento copiato negli appunti: vale 30 giorni." }
                            catch { store.status = error.localizedDescription }
                        }
                    }
                }
            } label: { Label("Archivio e profili",systemImage:"ellipsis.circle") }
        }
    }

    var body: some View {
        readerContent.toolbar { readerToolbar }
        .sheet(item: $editor) { item in
            switch item {
            case .profile(let p): ProfileForm(store:store,p:p)
            case .draft(let d): ComposeForm(store:store,draft:d)
            case .profiles: ProfilesForm(store:store,edit:editProfile)
            case .contacts: ContactsForm()
            case .signatures: SignaturesForm(store:store)
            case .spamRules: SpamRulesForm(store:store)
            case .uploadService: UploadServiceForm(store:store)
            }
        }
        .confirmationDialog("Segna come spam",isPresented:$store.confirmSpam,titleVisibility:.visible) {
            if let sender = store.spamSender {
                Button("Solo il mittente: " + sender) { store.classifySpam(true,scope:.sender) }
                Button("Tutto il dominio: " + String(sender.split(separator:"@").last ?? "")) { store.classifySpam(true,scope:.domain) }
            }
            Button("Annulla",role:.cancel) {}
        } message: { Text("Il messaggio verrà spostato nella cartella Spam. La regola vale per questo account in MailGeek e si applica alla posta in arrivo durante l’aggiornamento.") }
        .confirmationDialog("Inoltrare anche gli allegati?",isPresented:$confirmForwardAttachments,titleVisibility:.visible) {
            Button("Con allegati") { finishForward(includeAttachments:true) }
            Button("Senza allegati") { finishForward(includeAttachments:false) }
            Button("Annulla",role:.cancel) { forwardDraft = nil; forwardFiles = [] }
        } message: { Text("L’email contiene \(forwardFiles.count) allegati. Le immagini incorporate nel corpo HTML sono escluse dall’inoltro di testo.") }
        .confirmationDialog(store.profile == nil ? "Spostare il messaggio archiviato nel Cestino del Mac?" : "Eliminare definitivamente il messaggio dal server?", isPresented: $confirmDelete, titleVisibility: .visible) {
            if store.profile != nil {
                Button("Elimina dal server", role: .destructive) { store.deleteRemote() }
            } else {
                Button("Sposta nel Cestino", role: .destructive) {
                    do { try store.trashArchivedMessage() }
                    catch { store.error = error.localizedDescription }
                }
            }
            Button("Annulla", role: .cancel) {}
        } message: { Text(store.visible.first(where: { $0.id == store.selected })?.subject ?? "") }
        .confirmationDialog("Operazione sui messaggi selezionati", isPresented: $confirmBatch, titleVisibility: .visible, presenting: pendingBatch) { batch in
            Button(batch.title, role: .destructive) { store.runMessageBatch(batch) }
            Button("Annulla", role: .cancel) {}
        } message: { batch in
            if batch.permanentCount > 0 {
                Text("\(batch.permanentCount) di \(batch.count) messaggi saranno eliminati definitivamente dal server.")
            } else {
                Text("\(batch.count) messaggi saranno spostati nel Cestino. Quelli dell’archivio locale andranno nel Cestino del Mac.")
            }
        }
        .alert("MailGeek", isPresented: Binding(get: {store.error != nil}, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(store.error ?? "") }
    }
}

struct SpamRulesForm: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Regole antispam").font(.title2.bold())
            Text("Le regole valgono in MailGeek per l’account indicato. Un mittente consentito prevale sul blocco del suo dominio. Le regole vengono applicate alla posta in arrivo quando aggiorni la posta.").foregroundStyle(.secondary)
            if store.spamRules.isEmpty { Text("Nessuna regola salvata.").frame(maxHeight:.infinity) }
            else {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        ForEach(store.spamRules) { rule in
                            HStack {
                                VStack(alignment:.leading,spacing:3) {
                                    Text((rule.blocked ? "Blocca " : "Consenti ") + (rule.scope == .domain ? "dominio " : "mittente ") + rule.value)
                                    Text(store.profiles.first(where:{ rule.belongs(to:$0) })?.displayName ?? "Account non più disponibile")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Rimuovi") { store.removeSpamRule(rule.id) }
                                    .disabled(store.busy || store.moving)
                            }
                            Divider()
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Chiudi") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width:580,height:420)
    }
}
