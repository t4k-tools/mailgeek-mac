import SwiftUI
import AppKit

// Use the property wrapper available in standalone Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct MailGeekApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        Window("MailGeek", id: "posta") { Reader(store: store) }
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
    case profile(Profile), draft(Draft), profiles, contacts, signatures
    var id: String {
        switch self { case .profile(let p): return p.id.uuidString; case .draft(let d): return d.id.uuidString; case .profiles: return "profiles"; case .contacts: return "contacts"; case .signatures: return "signatures" }
    }
}

struct Reader: View {
    @ObservedObject var store: Store
    @ViewState private var editor: Editor?
    @AppStorage("reader.geekAppearance") private var geek = false
    @ViewState private var source = false
    @ViewState private var confirmDelete = false
    @ViewState private var confirmForwardAttachments = false
    @ViewState private var forwardDraft: Draft?
    @ViewState private var forwardFiles = [MailFile]()
    @ViewState private var forwarding = false
    @AppStorage("reader.sidebarWidth") private var sidebarWidth = 238.0
    @AppStorage("reader.listWidth") private var listWidth = ReaderLayout.listRange.lowerBound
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
        if store.folder == .globalSearch && store.appliedQuery == nil { return "Inserisci un testo o scegli un filtro." }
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
        guard let p = store.profile else { return "Sposta nel Cestino del Mac" }
        return p.usesIMAP && !store.inTrash ? "Sposta nel Cestino" : "Elimina definitivamente dal server"
    }
    private func editProfile(_ p: Profile?) {
        editor = .profile(p ?? .newIMAP)
    }
    private func compose(_ mode: String = "", message: Letter? = nil) {
        var d = Draft()
        if !mode.isEmpty, let m = message ?? store.raw.map(Letter.init) {
            store.prepareReplySender(&d)
            let reply = mode == "Re"
            if reply {
                d.linkReply(to: m)
                do { d.to = try replyRecipients(to:m,ownAddress:store.profile?.address).joined(separator:", ") }
                catch { store.error = error.localizedDescription; return }
            }
            d.subject = m["subject"].lowercased().hasPrefix(mode.lowercased()+":") ? m["subject"] : mode + ": " + m["subject"]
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
                List(store.visible, selection: $store.selected) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if row.unread == true { Circle().fill(Color.accentColor).frame(width: 7,height: 7).accessibilityLabel("Non letto") }
                            if row.hasAttachments { Image(systemName:"paperclip").accessibilityLabel("Allegati") }
                            Text(row.subject).fontWeight(row.unread == false ? .regular : .semibold).lineLimit(2)
                        }
                        if store.folder.combinesMail {
                            Text(originLabel(row)).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if !row.from.isEmpty { Text(row.from).lineLimit(1) }
                        if !row.date.isEmpty { Text(row.date).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }.padding(.vertical,4).tag(row.id)
                }.listStyle(.inset)
            }
            if (store.folder == .unified || store.profile != nil) && store.total > store.inbox.count {
                Button(store.folder == .unified ? "Carica altri 50 per account" : "Carica altri 50") { store.refresh(more: true) }.padding(8).disabled(store.busy || store.collecting)
            }
        }
    }
    @ViewBuilder private var detail: some View {
        if let draft = store.selectedDraft {
            VStack(alignment:.leading,spacing:12) {
                Text(draft.subject.isEmpty ? "(Senza oggetto)" : draft.subject).font(.title2.bold())
                Text(draft.to)
                Button(draft.submitted ? "Completa archiviazione…" : "Riprendi bozza…") { editor = .draft(draft) }
                ScrollView { Text(draft.outgoingBody).frame(maxWidth:.infinity,alignment:.leading) }
            }.padding()
        } else if let data = store.raw {
            let mail = Letter(data)
            let files = store.receivedFiles
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mail["subject"].isEmpty ? "(Senza oggetto)" : mail["subject"]).font(.title2.bold()).textSelection(.enabled)
                    ForEach([("from","Da"),("to","A"),("cc","Cc"),("date","Data")], id: \.0) { field in
                        if !mail[field.0].isEmpty {
                            HStack(alignment: .top) { Text(field.1).foregroundStyle(.secondary).frame(width: 38, alignment: .leading); Text(mail[field.0]).textSelection(.enabled) }
                        }
                    }
                }.padding(18)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !source, let formatted = store.formattedBody {
                            HTMLMailView(content:formatted).id(store.selected).padding(18)
                        } else {
                            Text(verbatim: source ? legacyText(data) : mail.body)
                            .font(source ? .system(.body, design: .monospaced) : .body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                        }
                        if !source, let p = store.profile, p.usesIMAP, let id = store.selectedKey {
                            ConversationView(store: store, profile: p, mail: mail, folder: store.mailboxName, rowID: id) { linked in
                                compose("Re", message: linked)
                            }
                            .id(ConversationSelection(profile: p.id, folder: store.mailboxName, row: id))
                        }
                    }
                }
                Spacer(minLength: 0)
                Divider()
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
                    Spacer()
                    if let p = store.profile, p.usesIMAP, let row = store.inbox.first(where: { $0.id == store.selected }) {
                        Menu("Messaggio") {
                            Button(row.unread == true ? "Segna come letto" : "Segna come non letto") { store.toggleRead() }
                            Menu("Sposta in") {
                                ForEach((store.mailboxes[p.id] ?? []).filter { $0.name != store.mailboxName }) { box in
                                    Button(box.title) { store.move(to: box.name) }
                                }
                            }
                        }.fixedSize().disabled(store.busy || store.moving || store.collecting)
                    }
                    Button("Salva .eml…") { store.export() }
                }.padding(10)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "envelope.open").font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                Text(store.busy ? "Lettura della posta…" : "Seleziona un messaggio").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
    var body: some View {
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
                Spacer()
                if store.lastMove != nil {
                    Button("Annulla spostamento") { store.undoMove() }.disabled(store.moving)
                }
            }.padding(.horizontal,12).padding(.vertical,5).font(.caption).foregroundStyle(.secondary)
        }.frame(minWidth: 790, minHeight: 450)
        .onChange(of: store.selected) { id in source = false; store.read(id) }
        .onChange(of: store.search) { _ in
            if !store.visible.contains(where: { $0.id == store.selected }) { store.selected = nil }
        }
        .preferredColorScheme(geek ? .light : .dark)
        .toolbar {
            AppearanceSwitch(geek:$geek)
            if !geek { Button { compose() } label: { Label("Scrivi",systemImage:"square.and.pencil") }.help("Scrivi un messaggio").keyboardShortcut("n") }
            Button { store.refresh() } label: { Label("Aggiorna",systemImage:"arrow.clockwise") }.disabled(store.busy || store.scanning || (!store.folder.combinesMail && store.folder != .drafts && store.root == nil && store.profile == nil)).keyboardShortcut("r")
            Button { store.select(.globalSearch) } label: { Label("Cerca in tutta la posta",systemImage:"magnifyingglass") }
                .help("Cerca in tutta la posta").keyboardShortcut("f",modifiers:[.command,.shift])
            Button { compose("Re") } label: { Label("Rispondi",systemImage:"arrowshape.turn.up.left") }.disabled(store.raw == nil)
            Button { compose("Fwd") } label: { Label("Inoltra",systemImage:"arrowshape.turn.up.right") }.disabled(store.raw == nil || forwarding)
            if let archive = store.primaryMailbox(.archive), archive != store.mailboxName {
                Button { store.move(to: archive) } label: { Label("Archivia", systemImage: "archivebox") }
                    .help("Sposta in Archivio").disabled(store.selected == nil || store.busy || store.moving || store.collecting)
            }
            Button {
                if store.profile?.usesIMAP == true && !store.inTrash {
                    if let trash = store.primaryMailbox(.trash) { store.move(to: trash) }
                    else { store.error = "Cestino IMAP non individuato. Scegli la cartella con Messaggio → Sposta in." }
                } else { confirmDelete = true }
            } label: {
                Label(trashTitle, systemImage:"trash")
            }.help(trashTitle).disabled(store.selected == nil || store.busy || store.moving || store.collecting || store.folder == .drafts || store.selectedDraft != nil || (store.profile == nil && store.scanning))
            Menu {
                Button("Apri archivio…") { store.openArchive() }
                Button("Importa profili da INI…") { store.importINI() }
                Button("Gestisci profili…") { editor = .profiles }
                Button("Nuovo profilo…") { editProfile(nil) }
                if let p = store.profile { Button("Modifica profilo…") { editProfile(p) } }
                Button("Gestisci firme…") { editor = .signatures }
                Button("Rubrica…") { editor = .contacts }
            } label: { Label("Archivio e profili",systemImage:"ellipsis.circle") }
        }
        .sheet(item: $editor) { item in
            switch item {
            case .profile(let p): ProfileForm(store:store,p:p)
            case .draft(let d): ComposeForm(store:store,draft:d)
            case .profiles: ProfilesForm(store:store,edit:editProfile)
            case .contacts: ContactsForm()
            case .signatures: SignaturesForm(store:store)
            }
        }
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
        .alert("MailGeek", isPresented: Binding(get: {store.error != nil}, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(store.error ?? "") }
    }
}
