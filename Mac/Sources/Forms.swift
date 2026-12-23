import SwiftUI
import AppKit

struct ProfilesForm: View {
    @ObservedObject var store: Store
    let edit: (Profile?) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Profili di posta").font(.title2.bold())
            List(store.profiles) { p in
                Button { edit(p) } label: {
                    HStack {
                        Image(systemName: p.isDraft ? "pencil" : "envelope")
                        Text(p.displayName)
                        Spacer()
                        Text(p.isDraft ? "Bozza" : "Modifica").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            HStack {
                Button("Nuovo profilo…") { edit(nil) }
                Spacer()
                Button("Chiudi") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 440,height: 335)
    }
}

struct ProfileForm: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState var p: Profile
    private enum Tab: String, CaseIterable {
        case incoming = "Ricezione", smtp = "Invio SMTP", signature = "Firma", verification = "Verifica e inviati"
    }
    @ViewState private var tab = Tab.incoming
    @ViewState private var confirmRemoval = false
    @ViewState private var secret = Secrets()
    @ViewState private var sessionOnly = false
    @ViewState private var manageSignatures = false
    @ViewState private var checking = false
    @ViewState private var incomingIssue = ""
    @ViewState private var smtpIssue = ""
    @ViewState private var boxes = [IMAPFolder]()
    @ViewState private var original: Secrets?
    @ViewState private var loaded = false
    @ViewState private var keychainIssue = ""
    @ViewState private var problem = ""
    init(store: Store, p: Profile) {
        self.store = store; self._p = State(initialValue: p.normalizedInput)
    }
    private func verifyAccount() {
        let config = p.normalizedInput, passwords = secret
        incomingIssue = "Verifica in corso…"; smtpIssue = "Verifica in corso…"; checking = true
        p.incomingCheckedAt = nil; p.smtpCheckedAt = nil
        Task {
            async let incoming = Task.detached { Result { try checkIncoming(config,secret:passwords) } }.value
            async let outgoing = Task.detached { Result { try smtpRequest(config,secret:passwords) } }.value
            switch await incoming {
            case .success(let folders): boxes = folders; p.incomingCheckedAt = Date(); incomingIssue = ""
            case .failure(let error): incomingIssue = error.localizedDescription
            }
            switch await outgoing {
            case .success: p.smtpCheckedAt = Date(); smtpIssue = ""
            case .failure(let error): smtpIssue = error.localizedDescription
            }
            checking = false
        }
    }
    private func resultText(_ issue: String, _ date: Date?) -> String {
        if !issue.isEmpty { return issue }
        return date.map { "Verificata · " + $0.formatted() } ?? "Da verificare"
    }
    private var verification: some View {
        Form {
            LabeledContent("Ricezione",value:resultText(incomingIssue,p.incomingCheckedAt))
            LabeledContent("Connessione SMTP",value:resultText(smtpIssue,p.smtpCheckedAt))
            Button("Verifica account") { verifyAccount() }
            if p.usesIMAP {
                Picker("Copia degli inviati",selection:sentCopy) {
                    Text(automaticSentTitle).tag(SentCopy.automatic)
                    Text("Nessuna copia: la conserva il provider").tag(SentCopy.provider)
                    if let saved = p.sentMailbox, !boxes.contains(where:{ $0.name == saved }) {
                        Text(IMAPFolder(name:saved).title).tag(SentCopy.folder(saved))
                    }
                    ForEach(boxes) { box in Text(box.title).tag(SentCopy.folder(box.name)) }
                }
                specialFolder("Spam",selection:$p.junkMailbox)
                specialFolder("Cestino",selection:$p.trashMailbox)
                specialFolder("Archivio",selection:$p.archiveMailbox)
                if boxes.isEmpty { Text("Verifica l’account per caricare le cartelle IMAP.").font(.caption) }
            }
        }.padding()
    }
    // Tre scelte distinte: rilevamento automatico, nessuna copia, oppure una cartella precisa.
    private enum SentCopy: Hashable { case automatic, provider, folder(String) }
    private var sentCopy: Binding<SentCopy> {
        Binding(get: {
            if let saved = p.sentMailbox { return .folder(saved) }
            return p.providerKeepsSent == true ? .provider : .automatic
        }, set: { choice in
            switch choice {
            case .automatic: p.sentMailbox = nil; p.providerKeepsSent = nil
            case .provider: p.sentMailbox = nil; p.providerKeepsSent = true
            case .folder(let name): p.sentMailbox = name; p.providerKeepsSent = nil
            }
        })
    }
    private var automaticSentTitle: String {
        if p.providerSavesSentMail { return "Automatica: la conserva il provider" }
        if let box = MailboxNode.primaryFolders(boxes).first(where:{ $0.kind == .sent }) {
            return "Automatica: " + IMAPFolder(name:box.id).title
        }
        return "Automatica: cartella Inviati del server"
    }
    private func specialFolder(_ title: String, selection: Binding<String?>) -> some View {
        Picker(title,selection:selection) {
            Text("Rilevamento automatico").tag(nil as String?)
            if let saved = selection.wrappedValue, !boxes.contains(where:{ $0.name == saved }) {
                Text(IMAPFolder(name:saved).title).tag(Optional(saved))
            }
            ForEach(boxes.filter { $0.name.uppercased() != "INBOX" }) { box in Text(box.title).tag(Optional(box.name)) }
        }
    }
    private func save(asDraft: Bool) {
        do { try store.store(p, secrets: secret, previous: original, asDraft: asDraft, sessionOnly: sessionOnly); dismiss() }
        catch { problem = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(p.isDraft ? "Bozza del profilo" : "Profilo di posta").font(.title2.bold())
            Form {
                TextField("Nome del profilo", text: $p.name)
                TextField("Indirizzo email", text: $p.address)
                TextField("Nome del mittente", text: Binding(get: { p.senderName ?? "" }, set: { p.senderName = $0.isEmpty ? nil : $0 }),
                          prompt: Text("Come appare ai destinatari, per esempio Mario Rossi"))
            }
            VStack(spacing: 0) {
                Picker("Impostazioni del profilo", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                switch tab {
                case .incoming:
                    Form {
                        Picker("Protocollo", selection: Binding(get: { p.usesIMAP }, set: { useIMAP in
                            p.imap = useIMAP
                            if [993,995].contains(p.popPort) { p.popPort = useIMAP ? 993 : 995 }
                        })) { Text("IMAP").tag(true); Text("POP3").tag(false) }
                        TextField(p.usesIMAP ? "Server IMAP" : "Server POP3", text: $p.popHost)
                        TextField("Porta TLS", value: $p.popPort, format: .number.grouping(.never))
                        Text("Ricezione con TLS diretto: normalmente IMAP 993 o POP3 995. STARTTLS e OAuth2 non sono supportati.")
                            .font(.caption).foregroundStyle(.secondary)
                        TextField("Nome utente", text: $p.popUser)
                        SecureField("Password", text: Binding(get: { secret.pop }, set: {
                            secret.pop = $0; p.incomingCheckedAt = nil; incomingIssue = ""; boxes = []
                        })).disabled(original == nil && !sessionOnly)
                    }.padding()
                case .smtp:
                    Form {
                        TextField("Server SMTP", text: $p.smtpHost)
                        Picker("Sicurezza", selection: $p.smtpStartTLS) { Text("TLS diretto").tag(false); Text("STARTTLS").tag(true) }
                            .onChange(of: p.smtpStartTLS) { tls in p.smtpPort = tls ? 587 : 465 }
                        TextField("Porta", value: $p.smtpPort, format: .number.grouping(.never))
                        Toggle("Usa autenticazione SMTP", isOn: $p.smtpAuth)
                        TextField("Nome utente", text: $p.smtpUser).disabled(!p.smtpAuth)
                        SecureField("Password", text: Binding(get: { secret.smtp }, set: {
                            secret.smtp = $0; p.smtpCheckedAt = nil; smtpIssue = ""
                        })).disabled(!p.smtpAuth || (original == nil && !sessionOnly))
                    }.padding()
                case .signature:
                    Form {
                        Picker("Firma predefinita",selection:Binding(get:{p.signatureID},set:{ id in
                            p.signatureID = id
                            if p.signatureBelowQuote == nil { p.signatureBelowQuote = false }
                        })) {
                            Text("Nessuna").tag(nil as UUID?)
                            ForEach(store.signatures) { Text($0.name).tag(Optional($0.id)) }
                        }
                        Toggle("Firma dopo il testo citato",isOn:Binding(get:{p.signatureBelowQuote == true},set:{p.signatureBelowQuote = $0}))
                            .disabled(p.signatureID == nil)
                        Button("Gestisci firme…") { manageSignatures = true }
                    }.padding()
                case .verification:
                    verification
                }
                Spacer(minLength: 0)
            }.frame(height: 250)
            if !keychainIssue.isEmpty && !sessionOnly { Text(keychainIssue).font(.caption).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Usa le password solo per questa sessione", isOn: $sessionOnly)
                Text(sessionOnly ? "Il profilo viene salvato. Alla riapertura, reinserisci le password dalla matita." : "Le password vengono custodite nel Portachiavi del Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            if confirmRemoval {
                Text("Eliminare il profilo «\(p.displayName)» e le sue password? La posta archiviata e le firme resteranno disponibili.")
                HStack {
                    Button("Annulla") { confirmRemoval = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Elimina") {
                        do { try store.deleteProfile(p.id); dismiss() }
                        catch { problem = error.localizedDescription; confirmRemoval = false }
                    }.foregroundStyle(.red)
                }
            } else {
                HStack {
                    if store.profiles.contains(where: { $0.id == p.id }) {
                        Button("Elimina profilo…") { confirmRemoval = true }
                    }
                    Button("Salva bozza") { save(asDraft: true) }
                    Spacer()
                    Button("Annulla") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(p.isDraft ? "Attiva profilo" : "Salva") { save(asDraft: false) }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(24).frame(width: 535).disabled(checking)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            boxes = store.mailboxes[p.id] ?? []
            sessionOnly = p.sessionPasswordsOnly == true
            do {
                if sessionOnly {
                    secret = store.sessionPasswords[p.id] ?? Secrets()
                    if secret.pop.isEmpty { p.incomingCheckedAt = nil }
                    if p.smtpAuth && secret.smtp.isEmpty { p.smtpCheckedAt = nil }
                }
                else if p.hasStoredPasswords != false && store.profiles.contains(where:{ $0.id == p.id }) { secret = try Secrets.read(p.id) }
                original = secret
            } catch {
                keychainIssue = error.localizedDescription
            }
        }
        .onChange(of:[p.popHost,String(p.popPort),p.popUser,String(p.usesIMAP)]) { _ in
            p.incomingCheckedAt = nil; incomingIssue = ""; boxes = []
        }
        .onChange(of:[p.popHost,p.popUser,String(p.usesIMAP)]) { _ in
            p.sentMailbox = nil; p.junkMailbox = nil; p.trashMailbox = nil; p.archiveMailbox = nil
        }
        .onChange(of:[p.smtpHost,String(p.smtpPort),String(p.smtpAuth),String(p.smtpStartTLS),p.smtpUser.isEmpty ? p.popUser : p.smtpUser]) { _ in
            p.smtpCheckedAt = nil; smtpIssue = ""
        }
        .sheet(isPresented:$manageSignatures) { SignaturesForm(store:store) }
        .onChange(of:store.signatures) { values in
            if let id = p.signatureID, !values.contains(where:{ $0.id == id }) {
                p.signatureID = nil
                p.signatureBelowQuote = false
            }
        }
    }
}

struct ContactsForm: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("contacts") private var saved = ""
    @ViewState private var address = ""
    @ViewState private var problem = ""
    var contacts: [String] { saved.components(separatedBy: "\n").filter { !$0.isEmpty } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rubrica").font(.title2.bold())
            HStack {
                TextField("Indirizzo email", text: $address)
                Button("Aggiungi") {
                    do {
                        let value = try mailbox(address)
                        if !contacts.contains(value) { saved = (contacts + [value]).sorted().joined(separator: "\n") }
                        address = ""; problem = ""
                    } catch { problem = error.localizedDescription }
                }.disabled(address.isEmpty)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            List(contacts, id: \.self) { value in
                HStack { Text(value); Spacer(); Button { saved = contacts.filter { $0 != value }.joined(separator: "\n") } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("Rimuovi dalla rubrica") }
            }
            HStack { Spacer(); Button("Chiudi") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 420,height: 380)
    }
}

// Impostazione della pagina esterna usata dal codice [allegato].
struct UploadServiceForm: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState private var address = ""
    @ViewState private var secret = ""
    @ViewState private var problem = ""
    @ViewState private var loaded = false
    @ViewState private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Richiesta di file").font(.title2.bold())
            Text("Scrivi [allegato] nel testo di un messaggio. All’invio diventa la scritta «carica il file», con il link a una pagina dove il destinatario carica il file e ottiene un indirizzo da incollare nella risposta: il file non passa dalla posta.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Pagina di caricamento", text: $address, prompt: Text("https://esempio.it/carica/"))
                SecureField("Segreto dei link", text: $secret, prompt: Text("Facoltativo"))
            }
            Text("Lascia vuoto l’indirizzo per disattivare la funzione. Il segreto serve solo se la pagina accetta esclusivamente link firmati: in quel caso ogni link vale 30 giorni. Viene custodito nel Portachiavi.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !problem.isEmpty { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Apri la pagina") {
                    do {
                        let link = try UploadService(address: address, secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)).link()
                        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                        problem = ""
                    } catch { problem = error.localizedDescription }
                }.disabled(address.trimmingCharacters(in: .whitespaces).isEmpty).help("Apre nel browser il link che riceverebbe il destinatario")
                Button(copied ? "Copiato" : "Copia link") {
                    do {
                        UploadService.copy(try UploadService(address: address, secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)).link())
                        problem = ""; copied = true
                    } catch { problem = error.localizedDescription }
                }.disabled(address.trimmingCharacters(in: .whitespaces).isEmpty).help("Copia negli appunti un link da incollare in un altro programma di posta o in un messaggio")
                Spacer()
                Button("Annulla") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salva") {
                    do { try store.saveUploadService(address: address, secret: secret); dismiss() }
                    catch { problem = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 500)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            address = store.uploadAddress
            guard store.uploadSigned else { return }
            do { secret = try store.readUploadSecret() }
            catch { problem = error.localizedDescription }
        }
        // Dopo una modifica il link copiato non corrisponde più ai campi.
        .onChange(of: address) { _ in copied = false }
        .onChange(of: secret) { _ in copied = false }
    }
}

struct ComposeForm: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState var draft: Draft
    @ViewState private var senders = [Profile]()
    @ViewState private var senderWarning = ""
    @ViewState private var sending = false
    @ViewState private var importing = false
    @ViewState private var finished = false
    @ViewState private var problem = ""
    @ViewState private var discard = false
    @ViewState private var confirmRetry = false
    @ViewState private var confirmMissingAttachment = false
    @ViewState private var setup: Editor?
    @ViewState private var showCopies = false
    @AppStorage("contacts") private var saved = ""
    // Cc e Ccn sono facoltativi nella bozza: un campo vuoto non viene salvato.
    private func optional(_ field: WritableKeyPath<Draft, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: field] ?? "" }, set: { draft[keyPath: field] = $0.isEmpty ? nil : $0 })
    }
    init(store: Store, draft: Draft) {
        self.store = store
        _draft = State(initialValue:draft)
    }
    var p: Profile? {
        if draft.submitted { return store.profiles.first { $0.id == draft.senderID } }
        return senders.first { $0.id == draft.senderID }
    }
    private func loadSenders() {
        do {
            senders = try store.senders()
            senderWarning = store.senderIssues.joined(separator:"\n")
            if !draft.submitted && !draft.transmitting && draft.senderID == nil,
               let sender = senders.first(where:{ $0.id == store.profile?.id }) ?? senders.first {
                chooseSender(sender.id)
            }
        } catch { problem = error.localizedDescription }
    }
    private func chooseSender(_ id: UUID?) {
        guard id != draft.senderID else { return }
        draft.senderID = id
        draft.useSignature(of:p,from:store.signatures)
    }
    private func editProfile(_ profile: Profile?) {
        setup = .profile(profile ?? .newIMAP)
    }
    private func persist() throws {
        if draft.hasContent || store.drafts.contains(where:{ $0.id == draft.id }) { try store.saveDraft(draft) }
    }
    private func close() {
        do { try persist(); finished = true; dismiss() }
        catch { problem = error.localizedDescription }
    }
    private func attach(_ urls: [URL]) {
        guard !urls.isEmpty, !importing, !sending, !draft.submitted else { return }
        importing = true
        let shelf = store.shelf, id = draft.id
        Task {
            for url in urls {
                do {
                    let file = try await Task.detached { try shelf.attach(url,to:id) }.value
                    draft.attachments.append(file)
                } catch { problem = error.localizedDescription }
            }
            importing = false
        }
    }
    private func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { attach(panel.urls) }
    }
    private func send(allowMissingAttachment: Bool = false) {
        guard !sending, !importing else { return }
        guard let p else {
            if draft.submitted { problem = "Il profilo originale serve per completare la copia."; return }
            if let original = store.profiles.first(where:{ $0.id == draft.senderID }) { editProfile(original) }
            else if store.profiles.count <= 1 { editProfile(store.profiles.first) } else { setup = .profiles }
            return
        }
        if !allowMissingAttachment && draft.likelyMissingAttachment {
            confirmMissingAttachment = true
            return
        }
        do { try persist() } catch { problem = error.localizedDescription; return }
        let message = draft
        problem = ""; sending = true
        Task {
            do {
                try await store.deliver(message,profile:p)
                finished = true; dismiss()
            } catch {
                if let saved = store.drafts.first(where:{ $0.id == message.id }) { draft = saved }
                problem = error.localizedDescription
            }
            sending = false
        }
    }
    @ViewState private var showQuote = false
    @ViewBuilder private var quoteEditor: some View {
        if !draft.quote.isEmpty || showQuote {
            DisclosureGroup("Testo citato",isExpanded:$showQuote) {
                TextEditor(text:$draft.quote).frame(height:85).font(.body)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.submitted ? "Messaggio inviato" : "Scrivi").font(.title2.bold())
            Group {
                Form {
                    if senders.isEmpty {
                        LabeledContent("Da",value:"Nessun mittente configurato")
                    } else {
                        Picker("Da",selection:Binding(get:{draft.senderID},set:chooseSender)) {
                            if p == nil { Text("Scegli un mittente").tag(draft.senderID) }
                            ForEach(senders) { Text($0.displayName + " · " + $0.address).tag(Optional($0.id)) }
                        }
                    }
                    HStack {
                        TextField("A", text: $draft.to, prompt: Text("Indirizzi separati da virgole"))
                        Menu {
                            ForEach(saved.split(separator: "\n").map(String.init), id: \.self) { contact in
                                Button(contact) { draft.to += (draft.to.isEmpty ? "" : ", ") + contact }
                            }
                        } label: { Image(systemName: "person.crop.circle") }.fixedSize().disabled(saved.isEmpty).help("Inserisci dalla rubrica")
                        if !showCopies { Button("Cc, Ccn") { showCopies = true }.help("Aggiungi destinatari in copia o in copia nascosta") }
                    }
                    if showCopies {
                        TextField("Cc", text: optional(\.cc), prompt: Text("In copia, visibili a tutti"))
                        TextField("Ccn", text: optional(\.bcc), prompt: Text("In copia nascosta"))
                    }
                    TextField("Oggetto", text: $draft.subject)
                }
                TextEditor(text: $draft.body).font(.body).border(Color.secondary.opacity(0.35))
                if UploadService.contains(draft.body) {
                    Text(store.uploadAddress.isEmpty
                         ? "«[allegato]» resterà scritto così: per trasformarlo in un link imposta la pagina in Archivio e profili → Richiesta di file…"
                         : "All’invio «[allegato]» diventa la scritta «carica il file», in blu, con il link alla pagina dove il destinatario carica il file.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if draft.signatureBelowQuote { quoteEditor }
                if !draft.signature.isEmpty {
                    HStack(alignment:.top) {
                        Text("Firma").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text:$draft.signature).font(.body).frame(height:60)
                    }
                }
                if !draft.signatureBelowQuote { quoteEditor }
                if !draft.attachments.isEmpty {
                    ScrollView(.horizontal) {
                        HStack { ForEach(draft.attachments) { file in
                            HStack {
                                Label(file.name,systemImage:"paperclip")
                                Button { draft.attachments.removeAll { $0.id == file.id } } label: { Image(systemName:"xmark.circle") }
                                    .buttonStyle(.borderless).help("Rimuovi allegato")
                            }.padding(4)
                        } }
                    }.fixedSize(horizontal:false,vertical:true)
                }
            }.disabled(draft.submitted || draft.transmitting)
            if !senderWarning.isEmpty { Text(senderWarning).font(.caption).foregroundStyle(.secondary) }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if draft.submitted {
                    Button("Salva messaggio inviato…") { store.exportSentMessage(draft) }
                }
                Menu("Firma") {
                    Button("Nessuna") { draft.signature = "" }
                    ForEach(store.signatures) { value in Button(value.name) { draft.signature = value.text } }
                    Divider()
                    Button("Inserisci da file…") {
                        guard let url = chooseSignatureFile() else { return }
                        do { draft.signature = try MailSignature.text(from:url) }
                        catch { problem = error.localizedDescription }
                    }
                }.fixedSize().disabled(draft.submitted || draft.transmitting)
                Button(action: chooseAttachments) { Label("Allega…",systemImage:"paperclip") }.disabled(draft.submitted || draft.transmitting)
                Spacer()
                if sending || importing { ProgressView().controlSize(.small) }
                Button("Scarta…") { discard = true }
                Button("Chiudi") { close() }.keyboardShortcut(.cancelAction)
                Button(draft.submitted ? "Completa copia" : "Invia") {
                    if draft.transmitting { confirmRetry = true } else { send() }
                }.keyboardShortcut(.return,modifiers:.command)
                 .disabled(!draft.submitted && p != nil && draft.to.isEmpty)
            }
        }.padding(22).frame(minWidth:610,minHeight:470).disabled(sending || importing)
        .onAppear { showCopies = draft.cc?.isEmpty == false || draft.bcc?.isEmpty == false; loadSenders(); if draft.transmitting { problem = "Invio interrotto. Verifica la consegna prima di riprovare." } }
        .onChange(of:draft) { _ in
            guard !finished && !sending else { return }
            store.scheduleDraft(draft) { problem = $0.localizedDescription }
        }
        .dropDestination(for:URL.self) { urls,_ in
            guard !urls.isEmpty && !draft.submitted && !draft.transmitting && !sending && !importing else { return false }
            attach(urls); return true
        }
        .sheet(item:$setup,onDismiss:loadSenders) { item in
            switch item {
            case .profile(let p): ProfileForm(store:store,p:p)
            case .profiles: ProfilesForm(store:store,edit:editProfile)
            default: EmptyView()
            }
        }
        .confirmationDialog("La consegna precedente è incerta. Inviare di nuovo?",isPresented:$confirmRetry,titleVisibility:.visible) {
            Button("Invia di nuovo") { draft.transmitting = false; send(allowMissingAttachment: true) }
        }
        .confirmationDialog("Manca un allegato?", isPresented: $confirmMissingAttachment, titleVisibility: .visible) {
            Button("Allega…", action: chooseAttachments)
            Button("Invia senza allegato") { send(allowMissingAttachment: true) }
            Button("Continua a scrivere", role: .cancel) {}
        } message: { Text("L’oggetto o il testo cita un allegato, ma non hai aggiunto file.") }
        .interactiveDismissDisabled()
        .confirmationDialog("Scartare il messaggio?", isPresented: $discard, titleVisibility: .visible) {
            Button("Scarta",role:.destructive) {
                do { try store.removeDraft(draft.id); finished = true; dismiss() }
                catch { problem = error.localizedDescription }
            }
            Button("Continua a scrivere", role: .cancel) {}
        }
    }
}
