import Foundation
import AppKit

private enum Packet { case line(String), bytes(Data) }
private final class Fixture: LiteralWire {
    let packets: [Packet]
    var position = 0, commands = [String]()
    init(_ packets: [Packet]) { self.packets = packets }
    func write(_ command: String) throws { commands.append(command) }
    func line() throws -> Data {
        guard position < packets.count, case .line(let s) = packets[position] else { throw MailError("Fixture: riga inattesa") }
        position += 1; return Data(s.utf8)
    }
    func bytes(_ count: Int) throws -> Data {
        guard position < packets.count, case .bytes(let d) = packets[position], d.count == count else { throw MailError("Fixture: dimensione inattesa") }
        position += 1; return d
    }
}
private func check(_ condition: @autoclosure () throws -> Bool, _ why: String) throws {
    guard try condition() else { throw MailError("Test fallito · " + why) }
}
@main struct Checks {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    static var testShelf: DraftShelf { DraftShelf(root:directory.appendingPathComponent("Bozze")) }
    @MainActor static func checkReaderLayout() throws {
        let compact = ReaderLayout(width: 1280, sidebar: 165, list: 235)
        try check(compact.sidebar == 165 && compact.list == 235, "proporzioni dello screenshot")
        let small = ReaderLayout(width: 790, sidebar: 260, list: 400)
        try check(small.sidebar + small.list + 302 <= 790, "spazio minimo per il messaggio")
        try check(small.resizingList(to: 490) == small.list, "limite divisore nella finestra stretta")
        let wide = ReaderLayout(width: 1280, sidebar: 260, list: 400)
        try check(wide.sidebar == 260 && wide.list == 400, "ripristino dopo ridimensionamento")

        let handle = ReaderDivider.Handle()
        var savedWidths = [Double]()
        handle.width = 315
        handle.resize = { savedWidths.append(compact.resizingList(to: $0)) }
        func event(_ type: NSEvent.EventType, _ x: Double) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 30), modifierFlags: [],
                               timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: 0)!
        }
        handle.mouseDown(with: event(.leftMouseDown, 600))
        handle.mouseDragged(with: event(.leftMouseDragged, 560))
        handle.width = 275 // SwiftUI publishes the intermediate width during the same drag.
        handle.mouseDragged(with: event(.leftMouseDragged, 520))
        handle.mouseUp(with: event(.leftMouseUp, 520))
        handle.width = 235
        handle.mouseDown(with: event(.leftMouseDown, 520))
        handle.mouseUp(with: event(.leftMouseUp, 520))
        try check(savedWidths == [275,235], "larghezza stabile dopo trascinamento, rilascio e clic")
        print("OK · dimensioni colonne e trascinamento dei divisori")
    }
    @MainActor static func checkSidebar() throws {
        let suite = "geek.sidebar.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        let root = URL(fileURLWithPath:"/example/Save",isDirectory:true)
        store.root = root
        store.archived = ["Uno/lettera.txt","Uno/PopcornAutoSave - prova.txt","Uno/MailGeekAutoSave - prova.txt","Uno/Sent/inviato.eml","Due/altro.txt"].map {
            let url = root.appendingPathComponent($0)
            return Row(url.path,Letter(Data()),url:url)
        }
        try check(store.groups == ["Due","Uno"],"gruppi locali")
        store.toggleGroup("Uno")
        try check(store.expandedGroups == ["Uno"] && store.visible.count == 4,"clic sul gruppo locale")
        store.select(.local("Uno",.drafts))
        try check(store.visible.count == 2 && store.visible.allSatisfy { $0.id.contains("AutoSave") },"bozze attuali e storiche nel gruppo")
        store.select(.local("Uno",.sent))
        try check(store.visible.count == 1 && store.visible[0].id.hasSuffix("inviato.eml"),"sottocartella inviata")
        store.select(.local("Uno",.inbox))
        try check(store.visible.isEmpty,"file senza classificazione esclusi da Posta in arrivo")
        store.toggleGroup("Uno")
        try check(store.expandedGroups.isEmpty,"richiusura gruppo")

        let c = Fixture([.line("* PREAUTH pronto"),.line(#"* LIST () "." INBOX"#),
                         .line(#"* LIST (\Sent) "." "[Gmail].Gesendet""#),
                         .line(#"* LIST (\Noselect) "." "Categorie""#),
                         .line(#"* LIST () "." "Categorie.Acquisti""#),
                         .line(#"* LIST () NIL "Una/sola""#),.line("M1 OK")])
        let boxes = try IMAP(c,user:"",password:"").folders()
        let sections = MailboxNode.sections(boxes)
        let tree = sections.personal
        try check(sections.primary.map(\.id) == ["INBOX","[Gmail].Gesendet"] && sections.primary.last?.title == "Posta inviata","ruoli IMAP e namespace")
        let categories = tree.first { $0.title == "Categorie" }
        try check(categories?.selectable == false && categories?.children.first?.id == "Categorie.Acquisti","categorie espandibili con percorso originale")
        try check(tree.contains(where: { $0.id == "Una/sola" }),"cartella senza delimitatore")
        let additional = [
            IMAPFolder(name:"spam", delimiter:"."),
            IMAPFolder(name:"[Gmail].Indesiderate", delimiter:".", specialUse:.junk),
            IMAPFolder(name:"INBOX.Clienti", delimiter:"."),
            IMAPFolder(name:"Preferite", specialUse:.starred),
            IMAPFolder(name:"Drafts"), IMAPFolder(name:"Trash"), IMAPFolder(name:"Archive")
        ]
        let all = MailboxNode.sections(boxes + additional)
        try check(all.primary.map(\.kind) == MailboxKind.primaryIMAP, "ordine delle sette cartelle principali")
        try check(all.primary.first { $0.kind == .junk }?.id == "[Gmail].Indesiderate" &&
                  all.personal.contains { $0.id == "spam" && $0.title == "spam" }, "precedenza del ruolo dichiarato e cartella omonima raggiungibile")
        let inboxBranch = all.personal.first { $0.id == "INBOX" }
        try check(inboxBranch?.selectable == false && inboxBranch?.children.first?.id == "INBOX.Clienti","sottocartella personale di INBOX")
        func selectableIDs(_ nodes: [MailboxNode]) -> [String] {
            nodes.flatMap { ($0.selectable ? [$0.id] : []) + selectableIDs($0.children) }
        }
        try check(selectableIDs(all.primary + all.personal).sorted() == (boxes + additional).map(\.id).sorted(), "ogni cartella del provider selezionabile una sola volta")
        try check(MailboxNode.sections([IMAPFolder(name:"INBOX")]).personal.isEmpty,"nessuna sezione personale vuota")
        print("OK · apertura dei gruppi, filtri locali e sottocartelle IMAP")
    }
    @MainActor static func checkArchiveTrash() throws {
        let suite = "geek.trash.test." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let store = Store(defaults:prefs,shelf:testShelf,appDirectory:directory)
        let fm = FileManager.default
        let root = directory.appendingPathComponent("Archivio")
        let group = root.appendingPathComponent("Gruppo")
        try fm.createDirectory(at:group,withIntermediateDirectories:true)
        let first = group.appendingPathComponent("a.eml"), second = group.appendingPathComponent("b.txt")
        let mail = Data("Subject: Prova\r\n\r\nTesto".utf8)
        try mail.write(to:first)
        try mail.write(to:second)
        store.root = root
        store.archived = try archiveRows(root)
        store.select(.archive("Gruppo"))
        store.selected = store.visible.first { $0.url?.lastPathComponent == "a.eml" }?.id
        store.raw = mail
        do {
            try store.trashArchivedMessage { _ in throw MailError("Cestino non disponibile") }
            throw MailError("Errore di spostamento ignorato")
        } catch { try check(error.localizedDescription == "Cestino non disponibile" && store.visible.count == 2, "archivio conservato dopo errore") }
        let trash = directory.appendingPathComponent("Cestino-di-prova.eml")
        try store.trashArchivedMessage { try fm.moveItem(at:$0,to:trash) }
        try check(store.visible.count == 1 && store.selected == nil && store.raw == nil, "elenco e anteprima dopo rimozione")
        try check(try Data(contentsOf:trash) == mail && archiveRows(root).map { $0.url?.lastPathComponent } == ["b.txt"], "spostamento del solo file selezionato")
        print("OK · messaggio archiviato in Cestino simulato e archivio riletto")
    }
    @MainActor static func checkSessionPasswords() throws {
        let suite = "geek.session.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        var p = Profile.newIMAP
        p.name = "Sessione"; p.address = "mittente@example.test"
        p.smtpHost = "smtp.example.test"; p.smtpUser = p.address
        let passwords = Secrets(pop:"incoming-session-fixture",smtp:"outgoing-session-fixture")
        let failWrite: (Secrets, UUID) throws -> Void = { _,_ in throw MailError("Portachiavi simulato -67049") }
        do {
            try store.store(p,secrets:passwords,previous:Secrets(),asDraft:false,writeSecrets:failWrite)
            throw MailError("Scrittura rifiutata ignorata")
        } catch { try check(error.localizedDescription.contains("-67049") && store.profiles.isEmpty,"nessun salvataggio implicito dopo un rifiuto") }
        try store.store(p,secrets:passwords,previous:Secrets(),asDraft:false,sessionOnly:true,writeSecrets:failWrite)
        let saved = store.profiles[0]
        try check(try store.senders().map(\.id) == [p.id], "mittente autenticato in sessione")
        let available = try Secrets.forProfile(saved,session:store.sessionPasswords[p.id])
        try check(available.smtp == passwords.smtp && available.pop == passwords.pop,"credenziali di invio e ricezione disponibili in memoria")
        let json = String(decoding:defaults.data(forKey:"profiles")!,as:UTF8.self)
        try check(!json.contains(passwords.pop) && !json.contains(passwords.smtp),"preferenze prive di password")
        let reopened = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        try check(try reopened.profiles == [saved] && reopened.senders(readSecrets:{ _ in throw MailError("Portachiavi inatteso") }).isEmpty,"profilo persistente e mittente in attesa di password dopo riavvio")
        try check(try Secrets.forProfile(saved,session:reopened.sessionPasswords[p.id]).pop.isEmpty,"ricezione in attesa di password dopo riavvio")
        var wrote = false
        try store.store(saved,secrets:passwords,previous:passwords,asDraft:false) { s,id in
            wrote = id == p.id && s.smtp == passwords.smtp
        }
        try check(wrote && store.sessionPasswords[p.id] == nil && store.profiles[0].sessionPasswordsOnly != true,"ritorno esplicito al Portachiavi")
        for (host,port,user,field) in [("",993,"utente","server IMAP"),("https://example.test",993,"utente","solo il nome"),("imap.example.test",0,"utente","porta TLS"),("imap.example.test",993,"","nome utente")] {
            p.popHost = host; p.popPort = port; p.popUser = user
            do { _ = try checkIncoming(p,secret:Secrets()); throw MailError("Convalida mancante") }
            catch { try check(error.localizedDescription.contains(field),"campo di ricezione indicato prima della connessione") }
        }
        print("OK · rifiuto Portachiavi, password di sessione, riapertura e diagnosi ricezione")
    }

    @MainActor static func checkEditableProfiles() throws {
        let suite = "geek.profiles.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        let empty = Secrets()
        var p = Profile.newIMAP
        p.address = "mittente@example.test"
        try store.store(p,secrets:empty,previous:empty,asDraft:true)
        try check(store.profiles.count == 1 && store.profiles[0].isDraft && !store.busy, "bozza salvata offline")
        let reopened = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        try check(reopened.profiles.first?.id == p.id && reopened.profiles.first?.displayName == p.address, "ripresa dopo riavvio")
        try check(try reopened.senders().isEmpty, "bozza esclusa da Scrivi")
        var saved = reopened.profiles[0]
        saved.name = "Lavoro"
        do {
            try reopened.store(saved,secrets:empty,previous:empty,asDraft:false)
            throw MailError("Profilo incompleto attivato")
        } catch { try check(reopened.profiles[0].isDraft && error.localizedDescription.contains("Completa"), "bozza conservata dopo attivazione incompleta") }
        saved.smtpHost = "smtp.example.test"; saved.smtpAuth = false
        try reopened.store(saved,secrets:empty,previous:empty,asDraft:false)
        saved.name = "Lavoro aggiornato"
        try reopened.store(saved,secrets:empty,previous:empty,asDraft:false)
        try check(try reopened.senders().map(\.id) == [p.id] && reopened.profiles[0].name == saved.name, "attivazione e modifica senza duplicati")
        var legacy = saved
        legacy.smtpConfigured = nil; legacy.draft = nil; legacy.smtpAuth = true; legacy.smtpUser = "utente"
        reopened.profiles = [try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(legacy))]
        try check(try reopened.senders(readSecrets:{ _ in empty }).isEmpty, "vecchio profilo senza password")
        try check(try reopened.senders(readSecrets:{ _ in Secrets(smtp:"test") }).count == 1, "vecchio profilo configurato")
        print("OK · salvataggio, ripresa, attivazione e modifica dei profili")
    }
    @MainActor static func checkSignatures() throws {
        let suite = "geek.signatures.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let dir = root.appendingPathComponent("Save/Sign",isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        try Data("Firma A\r\nSeconda riga".utf8).write(to:dir.appendingPathComponent("SIGN.TXT"))
        let common = "POPServer=pop.example.test\nUserName=utente\nTagFile=C:\\old\\Save\\Sign\\sign.txt\n"
        let ini = "[Profile1]\nProfileName=Primo\nUseTagFile=TRUE\n" + common +
            "[Profile2]\nProfileName=Secondo\nUseTagFile=TRUE\nTagAboveBelow=FALSE\n" + common +
            "[Profile3]\nProfileName=Terzo\nUseTagFile=FALSE\n" + common
        let file = root.appendingPathComponent("POPCORN.INI")
        try Data(ini.utf8).write(to:file)
        // Simulate profiles already imported by the version without signature support.
        try store.saveProfiles(Profile.imported(Data(ini.utf8)))
        try store.importProfiles(from:file)
        try store.importProfiles(from:file)
        try check(store.profiles.count == 3 && store.signatures.count == 1,"reimportazione senza duplicati")
        var signature = store.signatures[0]
        try check(store.profiles.compactMap(\.signatureID) == [signature.id,signature.id],"associazioni storiche condivise")
        signature.text = "Aggiornata"; try store.saveSignature(signature)
        let reopened = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        var message = Draft()
        message.body = "Risposta"; message.quote = "> Citazione"
        message.useSignature(of:reopened.profiles[0],from:reopened.signatures)
        try check(message.outgoingBody == "Risposta\n\nAggiornata\n\n> Citazione","firma sopra la citazione")
        message.useSignature(of:reopened.profiles[1],from:reopened.signatures)
        try check(message.outgoingBody == "Risposta\n\n> Citazione\n\nAggiornata","firma sotto la citazione")
        message.useSignature(of:reopened.profiles[2],from:reopened.signatures)
        try check(message.outgoingBody == "Risposta\n\n> Citazione","cambio mittente senza firma")
        var different = MailSignature(name:"Personale",text:"Firma B")
        try reopened.saveSignature(different)
        var p = reopened.profiles[0]; p.signatureID = different.id
        try reopened.store(p,secrets:Secrets(),previous:Secrets(),asDraft:true)
        message.quote = ""
        message.useSignature(of:reopened.profiles[0],from:reopened.signatures)
        try check(message.outgoingBody == "Risposta\n\nFirma B","nuovo messaggio con firma del profilo")
        different.text = "Firma aggiornata"; try reopened.saveSignature(different)
        try reopened.deleteSignature(signature.id)
        try reopened.importProfiles(from:file)
        try check(reopened.profiles[0].signatureID == different.id && reopened.profiles[1].signatureID == nil && reopened.signatures.count == 1,"preferenze esplicite dopo eliminazione e reimportazione")
        print("OK · firme condivise e distinte, persistenza, cambio mittente, citazioni e migrazione INI")
    }
    @MainActor static func checkPartialDraftLoad() throws {
        let suite = "geek.drafts.partial." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let root = directory.appendingPathComponent("Bozze parziali")
        let shelf = DraftShelf(root:root)
        var good = Draft(), broken = Draft(), mismatched = Draft()
        good.subject = "Leggibile"
        broken.modified = good.modified.addingTimeInterval(1)
        mismatched.submitted = true
        for draft in [good, broken, mismatched] { try shelf.save(draft) }
        func metadata(_ id: UUID) -> URL {
            root.appendingPathComponent(id.uuidString).appendingPathComponent("draft.json")
        }
        let truncated = Data("{".utf8)
        try truncated.write(to:metadata(broken.id))
        try Data(contentsOf:metadata(good.id)).write(to:metadata(mismatched.id))
        // A directory can already contain an attachment before its metadata exists.
        try FileManager.default.createDirectory(at:root.appendingPathComponent(UUID().uuidString),withIntermediateDirectories:true)
        let store = Store(defaults:prefs,shelf:shelf,appDirectory:directory)
        store.select(.drafts)
        try check(store.visible.map(\.id) == [good.id.uuidString] && store.unreadableDraftCount == 2 && store.error == nil,"avvio con bozze danneggiate")
        try check(try Data(contentsOf:metadata(broken.id)) == truncated,"file danneggiato conservato")
        store.selected = good.id.uuidString
        try shelf.save(broken)
        store.refresh()
        try check(store.drafts == [broken,good] && store.selected == good.id.uuidString && store.unreadableDraftCount == 1,"aggiornamento parziale e ordine delle bozze")
        try truncated.write(to:metadata(good.id))
        store.refresh()
        try check(store.selected == nil && store.drafts == [broken],"selezione rimossa quando la bozza diventa illeggibile")
        try shelf.save(good)
        try shelf.save(mismatched)
        store.refresh()
        try check(store.unreadableDraftCount == 0 && store.drafts.count == 3 && store.drafts.contains(mismatched),"elenco ripristinato dopo la riparazione")
        print("OK · bozze leggibili disponibili al riavvio e dopo Aggiorna, con conteggio delle bozze illeggibili")
    }

    @MainActor static func checkDraftDelivery() async throws {
        let suite = "geek.delivery.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shelf = DraftShelf(root:root.appendingPathComponent("Bozze"))
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let original = root.appendingPathComponent("città e note.bin"), bytes = Data([0,10,13,255,42])
        try bytes.write(to:original)
        let store = Store(defaults:defaults,shelf:shelf)
        var draft = Draft()
        draft.body = "Testo prima della configurazione"
        draft.signature = "Firma personalizzata"
        draft.to = "dest@example.test"
        draft.attachments = [try shelf.attach(original,to:draft.id)]
        try store.saveDraft(draft)
        try FileManager.default.removeItem(at:original)
        let reopened = Store(defaults:defaults,shelf:shelf)
        reopened.select(.drafts)
        try check(reopened.visible.count == 1 && reopened.visible[0].hasAttachments, "bozza offline con graffetta")
        try check(reopened.drafts[0].id == draft.id && reopened.drafts[0].signature == draft.signature, "contenuto dopo il riavvio")
        var p = Profile.newIMAP
        p.address = "mitt@example.test"; p.sentMailbox = "INBOX.Inviata"
        var submissions = 0, delivered = ""
        do {
            try await reopened.deliver(draft,profile:p,smtp:{ _,recipients,message in
                try check(recipients == [draft.to],"destinatari SMTP")
                submissions += 1; delivered = message
            },copy:{ _,folder,message,retry in
                try check(folder == p.sentMailbox && message == delivered && !retry,"copia identica")
                throw MailError("archivio offline")
            })
            throw MailError("Mancato errore di archiviazione")
        } catch { try check(error.localizedDescription.contains("già inviato"),"esito separato della copia") }
        let mime = Letter(Data(delivered.utf8)), files = mime.attachments()
        try check(mime.body == draft.outgoingBody && files.count == 1 && files[0].name == original.lastPathComponent && files[0].bytes == bytes,"allegato MIME nome Unicode e byte originali")
        let retryStore = Store(defaults:defaults,shelf:shelf)
        try check(retryStore.drafts[0].submitted,"consegna SMTP registrata prima del nuovo avvio")
        try await retryStore.deliver(retryStore.drafts[0],profile:p,smtp:{ _,_,_ in submissions += 1 },copy:{ _,_,m,retry in
            try check(retry && m == delivered,"ripetizione della sola copia")
        })
        try check(submissions == 1 && (try shelf.load()).drafts.isEmpty,"nessun reinvio SMTP")
        var plain = Draft()
        plain.subject = "Senza copia"; plain.to = draft.to; p.sentMailbox = nil
        try await retryStore.deliver(plain,profile:p,smtp:{ _,_,_ in submissions += 1 },copy:{ _,_,_,_ in throw MailError("Copia non richiesta") })
        try check(submissions == 2 && retryStore.drafts.isEmpty,"archiviazione delegata al provider")

        let session = Fixture([.line("* PREAUTH pronto"),.line("+ dati"),.line("M1 OK salvato")])
        try IMAP(session,user:"",password:"").appendSent(delivered,to:"Archivio invii")
        try check(session.commands == ["M1 APPEND \"Archivio invii\" (\\Seen) {\(delivered.utf8.count)}",delivered],"APPEND sincronizzato con lunghezza in byte")
        let existing = Fixture([.line("* PREAUTH"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 1]"),.line("M1 OK"),.line("* SEARCH 46"),.line("M2 OK")])
        try IMAP(existing,user:"",password:"").appendSent(delivered,to:"Archivio",retry:true)
        try check(existing.commands.count == 2 && existing.commands.last!.contains(mime["message-id"]),"rilevamento copia già presente")
        let longHeader = "X-Note: " + String(repeating:"header\r\n ", count:1200) + "\r\n" + delivered
        let longRetry = Fixture([.line("* PREAUTH"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 1]"),.line("M1 OK"),.line("* SEARCH 46"),.line("M2 OK")])
        try IMAP(longRetry,user:"",password:"").appendSent(longHeader,to:"Archivio",retry:true)
        try check(longRetry.commands.count == 2 && longRetry.commands.last!.contains(mime["message-id"]),"riferimenti lunghi e nessuna seconda copia")
        let quoted = Data("Content-Type: multipart/mixed; boundary=X\r\n\r\n--X\r\nContent-Disposition: attachment; filename=\"../nota.txt\"\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\na=00b\r\n--X--\r\n".utf8)
        let received = Letter(quoted).attachments()
        try check(received.first?.name == "nota.txt" && received.first?.bytes == Data([97,0,98]),"esportazione MIME con nome sicuro")
        p.smtpHost = "smtp.example.test"; p.smtpUser = "utente"; p.popUser = "utente"; p.popHost = "imap.example.test"
        do { try smtpRequest(p,secret:Secrets()); throw MailError("Controllo SMTP inatteso") }
        catch { try check(error.localizedDescription == "Password SMTP mancante.","diagnosi SMTP indipendente") }
        do { _ = try checkIncoming(p,secret:Secrets()); throw MailError("Controllo ricezione inatteso") }
        catch { try check(error.localizedDescription == "Password di ricezione mancante.","diagnosi ricezione indipendente") }
        print("OK · bozze senza account, allegati MIME, verifica separata, consegna SMTP e recupero copia IMAP")
    }
    @MainActor static func checkFirstLaunchAccounts() throws {
        let suite = "geek.legacy.edit." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let file = directory.appendingPathComponent("POPCORN.INI")
        let renamed = directory.appendingPathComponent("mailgeek.ini")
        let sign = directory.appendingPathComponent("Save/Sign")
        try FileManager.default.createDirectory(at:sign,withIntermediateDirectories:true)
        try Data("Firma di prova".utf8).write(to:sign.appendingPathComponent("test.txt"))
        let ini = """
        [Profile1]
        ProfileName=Principale
        POPServer=pop.example.test
        UserName=utente
        AutoSaveDraftPath=C:\\Save\\GRUPPO
        UseSMTPAuth=FALSE
        UseTagFile=TRUE
        TagFile=test.txt
        """
        try Data(ini.utf8).write(to:file)
        let shelf = DraftShelf(root:directory.appendingPathComponent("Bozze"))
        let store = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        try check(store.profiles.count == 1 && !store.busy && store.profiles[0].isDraft, "recupero dal vecchio nome")
        var p = store.profiles[0]
        try check(store.profiles(forArchiveGroup:"gruppo").map(\.id) == [p.id] && p.hasStoredPasswords == false && !p.smtpAuth, "apertura della scheda dall’archivio")
        p.name = "Nuovo nome"; p.popUser = "nuovo"; p.popHost = "altro.example.test"
        p.imap = true; p.popPort = 993
        p.smtpHost = "smtp.example.test"; p.smtpUser = "invio"; p.smtpPort = 587; p.smtpStartTLS = true
        try store.store(p,secrets:Secrets(),previous:Secrets(),asDraft:true)
        try FileManager.default.moveItem(at:file,to:renamed)
        let next = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        guard let signature = next.signatures.first(where:{ $0.id == p.signatureID }), signature.text == "Firma di prova" else {
            throw MailError("Firma della bozza non recuperata")
        }
        try check(next.profiles == store.profiles, "modifiche a ricezione e SMTP dopo la riapertura")
        try next.importProfiles(from:renamed)
        try check(next.profiles.count == 1 && next.profiles[0].id == p.id && next.profiles[0].popUser == "nuovo","modifica persistente senza duplicati dopo la rinomina dell’INI")
        try check(next.profiles[0].signatureID == signature.id && next.profiles(forArchiveGroup:"GRUPPO").first?.name == "Nuovo nome","matita e firma collegate al profilo rinominato")

        try Data("[Profile1]\nProfileName=Vecchio".utf8).write(to:file)
        try next.saveProfiles([])
        defaults.set(true,forKey:"recoveredAdjacentProfiles")
        let preferred = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        try check(preferred.profiles.map(\.name) == ["Principale"] && preferred.profiles.allSatisfy(\.isDraft),"nuovo nome prioritario anche con vecchio indicatore")
        try preferred.saveProfiles([])
        defaults.set(sign.deletingLastPathComponent().path,forKey:"archive")
        let elsewhere = directory.appendingPathComponent("Altra app")
        let byArchive = Store(defaults:defaults,shelf:shelf,appDirectory:elsewhere)
        try check(byArchive.profiles.map(\.name) == ["Principale"],"recupero accanto a Save selezionata")
        let last = byArchive.profiles[0]
        var extra = Profile.newIMAP
        extra.name = "Da eliminare"
        extra.hasStoredPasswords = true
        try byArchive.saveProfiles([last, extra])
        byArchive.folder = .inbox(extra.id)
        byArchive.expandedAccounts.insert(extra.id)
        byArchive.mailboxes[extra.id] = []
        do {
            try byArchive.deleteProfile(extra.id) { _ in throw MailError("Portachiavi bloccato") }
            throw MailError("Rimozione inattesa")
        } catch { try check(error.localizedDescription == "Portachiavi bloccato" && byArchive.profiles.count == 2, "rimozione ripetibile dopo errore del Portachiavi") }
        try byArchive.deleteProfile(extra.id) { id in try check(id == extra.id,"password del singolo account") }
        try check(byArchive.folder == .archive(nil) && byArchive.mailboxes[extra.id] == nil && !byArchive.expandedAccounts.contains(extra.id),"chiusura dell’account selezionato")
        let afterOne = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        try check(afterOne.profiles == [last],"solo il profilo scelto scompare")
        try afterOne.deleteProfile(last.id) { _ in throw MailError("Accesso al Portachiavi per bozza priva di password") }
        let empty = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        try check(empty.profiles.isEmpty && empty.signatures.contains(where:{ $0.id == last.signatureID }),"ultimo profilo assente al riavvio e firma conservata")
        try empty.importProfiles(from:renamed)
        try check(empty.profiles.count == 1 && empty.profiles[0].signatureID == last.signatureID,"recupero esplicito dall’INI")
        print("OK · eliminazione singola e ultimo account, riavvio e recupero manuale")
        print("OK · recupero dei profili al primo avvio, modifica da archivio e riapertura")
    }
    @MainActor static func checkConversations() async throws {
        let suite = "geek.threads.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let shelf = DraftShelf(root:directory.appendingPathComponent("ThreadDrafts"))
        let store = Store(defaults:defaults, shelf:shelf, appDirectory:directory)
        var profile = Profile.newIMAP
        profile.address = "me@example.test"; profile.sentMailbox = "Inviata"
        try store.saveProfiles([profile])
        let original = Data("Subject: prova\r\nMessage-ID: <a@example.test>\r\n\r\noriginale".utf8)
        let answer = Data("Subject: Re: prova\r\nMessage-ID: <b@example.test>\r\nReferences:\r\n <a@example.test>\r\nIn-Reply-To: <a@example.test>\r\n\r\narrivata".utf8)
        let unrelated = Data("Subject: prova\r\nMessage-ID: <x@example.test>\r\n\r\naltro".utf8)
        var draft = Draft()
        draft.linkReply(to: Letter(answer))
        draft.to = "dest@example.test"; draft.subject = "Re: prova"; draft.body = "Risposta dal Geek"
        try store.saveDraft(draft)
        let reopened = Store(defaults:defaults, shelf:shelf, appDirectory:directory)
        var sent = ""
        try await reopened.deliver(reopened.drafts[0], profile:profile, smtp:{ _,_,text in sent = text },
                                   copy:{ _,box,text,_ in try check(box == "Inviata" && text == sent,"copia della risposta") })
        let outgoing = Letter(Data(sent.utf8)), sentID = outgoing["message-id"]
        try check(outgoing["in-reply-to"] == "<b@example.test>" && outgoing["references"] == "<a@example.test> <b@example.test>", "riferimenti nella bozza riaperta e nel MIME")
        let fresh = Store(defaults:defaults, shelf:shelf, appDirectory:directory)
        fresh.folder = .inbox(profile.id)
        let boxes = fresh.conversationFolders(for: fresh.profiles[0])
        try check(boxes == ["INBOX", "Inviata"], "ricerca anche nella cartella inviata configurata al riavvio")
        var packets: [Packet] = [.line("* PREAUTH pronto")]
        var serial = 0
        func ok() { serial += 1; packets.append(.line("M\(serial) OK")) }
        func results(_ hits: [(Int,Data)]) {
            packets += [.line("* 160 EXISTS"), .line("* OK [UIDVALIDITY 72]")]; ok()
            packets.append(.line("* SEARCH " + hits.map { String($0.0) }.joined(separator:" "))); ok()
            for (uid, data) in hits {
                packets += [.line("* 1 FETCH (UID \(uid) BODY[HEADER.FIELDS (MESSAGE-ID REFERENCES)] {\(data.count)}"),.bytes(data),.line(")")]
            }
            if !hits.isEmpty { ok() }
        }
        results([(2,answer),(3,unrelated)])
        results([(1,original),(4,Data(sent.utf8))])
        results([])
        results([(4,Data(sent.utf8))])
        let wire = Fixture(packets)
        let client = try IMAP(wire,user:"",password:"")
        let items = try client.related(to: Letter(answer), folders: boxes, sourceFolder:"INBOX", sourceID:"72/2")
        try check(Set(items.map(\.row.id)) == ["72/1","72/4"] && items.allSatisfy { $0.folder == "Inviata" }, "originale e nuova risposta, omonimo separato")
        try check(wire.commands.contains(where: { $0.contains("UID SEARCH") && $0.contains(sentID) }) && wire.position == packets.count, "ricerca transitiva sul server oltre la pagina visibile")
        print("OK · conversazione arrivo/inviati, risposta SMTP simulata, bozza riaperta e ricerca dopo il riavvio")
    }

    @MainActor static func checkUndoIMAP() async throws {
        let suite = "geek.undo.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        func move(_ validity: Int, _ receipt: String) -> Fixture {
            Fixture([.line("* PREAUTH pronto"), .line("* 3 EXISTS"), .line("* OK [UIDVALIDITY \(validity)]"), .line("M1 OK"),
                     .line("* CAPABILITY MOVE UIDPLUS"), .line("M2 OK"), .line("* OK [COPYUID \(receipt)]"), .line("M3 OK")])
        }
        let trash = move(5, "23 9 44"), undo = move(23, "5 44 12")
        let stale = Fixture([.line("* PREAUTH"), .line("* 1 EXISTS"), .line("* OK [UIDVALIDITY 24]"), .line("M1 OK")])
        var sessions = [trash,stale,undo]
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(sessions.removeFirst(),user:"",password:"")
        })
        let profile = Profile.newIMAP
        store.profiles = [profile]; store.folder = .inbox(profile.id)
        store.mailboxes[profile.id] = [IMAPFolder(name:"Papierkorb", specialUse:.trash)]
        store.selected = "5/9"; store.inbox = [Row("5/9",Letter(Data()))]; store.total = 1
        store.deleteRemote()
        try check(!store.busy && store.selected == "5/9", "eliminazione definitiva esclusa dalla posta in arrivo IMAP")
        let destination = store.primaryMailbox(.trash)!
        store.move(to:destination)
        while store.moving { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.lastMove?.movedID == "23/44" && store.inbox.isEmpty && trash.commands.contains("M3 UID MOVE 9 \"Papierkorb\""),"cestino speciale e UID assegnato alla copia")
        store.folder = .mailbox(profile.id,destination)
        store.undoMove()
        while store.moving { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.lastMove != nil && stale.commands.allSatisfy { !$0.contains("UID MOVE") }, "Annulla rifiuta UIDVALIDITY obsoleto")
        store.undoMove()
        while store.moving { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.lastMove == nil && undo.commands.contains("M3 UID MOVE 44 \"INBOX\"") && sessions.isEmpty,"ripristino nella cartella di origine")
        print("OK · Cestino IMAP e Annulla dalla barra, protezione UIDVALIDITY")
    }

    static func checkHTMLAndSearch() throws {
        let html = """
        <html><head><title>Metadati</title></head><body><h1>Ricevuta</h1><table><tr><td>città e caffè</td></tr></table>
        <img src="https://images.example.test/banner.jpg" alt="Logo"><img src="cid:local" alt="Locale">
        <script>unwanted()</script><a href="https://example.test/receipt">Apri</a></body></html>
        """
        let mail = Letter(Data(("Content-Type: text/html; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + Data(html.utf8).base64EncodedString()).utf8))
        guard let formatted = mail.formattedBody else { throw MailError("HTML non decodificato") }
        let hidden = formatted.document(showImages:false), shown = formatted.document(showImages:true)
        try check(formatted.hasRemoteImages && hidden.contains("<table>") && !hidden.contains("unwanted") && !hidden.contains("Metadati"),"HTML semantico e contenuti attivi esclusi")
        try check(hidden.contains("img-src data:;") && !hidden.contains("src=\"https://images.") && shown.contains("src=\"https://images."),"consenso per le immagini del singolo messaggio")
        try check(mail.body.contains("città e caffè") && !mail.body.contains("<html>"),"testo per risposte e ricerca nelle email solo HTML")
        let alternative = Letter(Data("Content-Type: multipart/alternative; boundary=a\r\n\r\n--a\r\nContent-Type: text/plain\r\n\r\navviso\r\n--a\r\nContent-Type: text/html\r\n\r\n<p>Ricevuta dettagliata</p>\r\n--a--".utf8))
        try check(alternative.searchableBody.contains("Ricevuta dettagliata") && alternative.body == "avviso","ricerca nella parte HTML di un messaggio alternativo")
        let part = "Content-Type: multipart/related; boundary=m\r\n\r\n--m\r\nContent-Type: text/html\r\n\r\n<img src='cid:local'>\r\n--m\r\nContent-Type: image/png\r\nContent-ID: <local>\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID\r\n--m--"
        try check(Letter(Data(part.utf8)).formattedBody?.document(showImages:false).contains("src=\"data:image/png;base64,AQID\"") == true,"immagine MIME incorporata")
        let save = directory.appendingPathComponent("SearchArchive")
        try FileManager.default.createDirectory(at:save,withIntermediateDirectories:true)
        let file = save.appendingPathComponent("archiviata.eml")
        try Data(("Subject: acquisto\r\nFrom: shop@example.test\r\nDate: Mon, 7 Dec 2026 10:00:00 +0100\r\nContent-Type: text/html; charset=UTF-8\r\n\r\n" + html).utf8).write(to:file)
        var query = MailSearch(text:"città e caffè",sender:"shop",since:MailDate.parse("Sun, 6 Dec 2026 10:00:00 +0100"),through:MailDate.parse("Tue, 8 Dec 2026 10:00:00 +0100"))
        let local = try MailSearch.localResults(query,root:save,drafts:[],profiles:[])
        try check(local.rows.compactMap { $0.url?.lastPathComponent } == [file.lastPathComponent] && local.issues.isEmpty,"testo HTML, mittente e date nell’archivio")
        query.attachmentsOnly = true
        try check(try MailSearch.localResults(query,root:save,drafts:[],profiles:[]).rows.isEmpty,"filtro allegati archivio")
        var account = Profile(); account.name = "Negozio"; account.address = "shop@example.test"
        let group = save.appendingPathComponent(account.name)
        try FileManager.default.createDirectory(at:group,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:file,to:group.appendingPathComponent("account.eml"))
        var draft = Draft(); draft.senderID = account.id; draft.body = "città e caffè"
        let scoped = try MailSearch.localResults(MailSearch(text:"città",account:account.id),root:save,drafts:[draft],profiles:[account])
        try check(scoped.rows.count == 2 && scoped.rows.contains { $0.draftID == draft.id } && scoped.rows.contains { $0.url?.lastPathComponent == "account.eml" },"filtro account per gruppi locali e bozze")
        let lines = ["+OK","+OK","+OK","+OK","1 uid1","2 uid2",".","+OK","Subject: altro","","altro",".","+OK","Subject: uguale","","testo del corpo",".","+OK"]
        let popWire = Fixture(lines.map(Packet.line))
        let hits = try POP(popWire,user:"test",password:"test").search(MailSearch(text:"testo del corpo"))
        try check(hits.map(\.messageKey) == ["uid2"] && popWire.commands == ["USER test","PASS test","UIDL","RETR 1","RETR 2","QUIT"],"ricerca POP3 sul corpo")
        print("OK · HTML, consenso immagini, MIME inline, filtri locali e ricerca POP3")
    }

    @MainActor static func checkCombinedMail() async throws {
        let suite = "geek.combined." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let root = directory.appendingPathComponent("Combined")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var first = Profile.newIMAP
        first.name = "Prima"; first.address = "prima@example.test"; first.popUser = "first"; first.popHost = "one.example.test"
        var second = first; second.id = UUID(); second.name = "Seconda"; second.address = "seconda@example.test"; second.popUser = "second"
        var signature = MailSignature(); signature.name = "Seconda"; signature.text = "Firma seconda"
        second.signatureID = signature.id
        var offline = first; offline.id = UUID(); offline.name = "Offline"
        var draftProfile = first; draftProfile.id = UUID(); draftProfile.draft = true
        func header(_ subject: String, _ day: Int) -> Data {
            Data("Subject: \(subject)\r\nFrom: shop@example.test\r\nDate: \(day) Dec 2026 10:00:00 +0000\r\n\r\n".utf8)
        }
        let older = header("Prima",5), newer = header("Seconda",7)
        func list(_ data: Data) -> Fixture {
            Fixture([.line("* PREAUTH"),.line("M1 OK"),.line("* 200 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M2 OK"),
                     .line("* 200 FETCH (UID 97 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(data.count)}"),.bytes(data),.line(")"),.line("M3 OK")])
        }
        let raw = Data("Subject: Seconda\r\nContent-Type: text/html\r\n\r\n<p>corpo secondo</p>".utf8)
        let read = Fixture([.line("* PREAUTH"),.line("* 200 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M1 OK"),
                            .line("* 200 FETCH (UID 97 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M2 OK")])
        let search = Fixture([.line("* PREAUTH"),.line("* LIST () \"/\" \"Archivio\""),.line("M1 OK"),
                              .line("* 200 EXISTS"),.line("* OK [UIDVALIDITY 18]"),.line("M2 OK"),.line("+ testo"),.line("* SEARCH 1 2"),.line("M3 OK"),
                              .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(older.count)}"),.bytes(older),.line(" BODYSTRUCTURE (\"APPLICATION\" \"PDF\" (\"NAME\" \"ricevuta.pdf\")))"),
                              .line("* 2 FETCH (UID 2 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(newer.count)}"),.bytes(newer),.line(" BODYSTRUCTURE (\"TEXT\" \"PLAIN\"))"),.line("M4 OK"),
                              .line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M5 OK")])
        var channels = [first.id:[list(older)],second.id:[list(newer),read,search]]
        let store = Store(defaults:defaults,shelf:DraftShelf(root:root.appendingPathComponent("Drafts")),appDirectory:root,openIMAP:{ profile,_ in
            guard channels[profile.id]?.isEmpty == false else { throw MailError("Casella offline simulata") }
            return try IMAP(channels[profile.id]!.removeFirst(),user:"",password:"")
        })
        try store.saveSignature(signature)
        try store.saveProfiles([first,second,offline,draftProfile])
        store.select(.unified)
        while store.collecting { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.total == 400 && store.inbox.map(\.subject) == ["Seconda","Prima"] && Set(store.inbox.map(\.id)).count == 2,"arrivo ordinato e UID uguali su due account")
        try check(store.collectionNote.contains("Offline") && !store.collectionNote.contains(draftProfile.id.uuidString),"risultati disponibili con una casella offline")
        store.selected = store.inbox[0].id
        store.read(store.selected)
        let deadline = Date().addingTimeInterval(3)
        while store.raw == nil && store.error == nil && Date() < deadline {
            try await Task.sleep(nanoseconds:1_000_000)
        }
        try check(store.raw == raw && store.formattedBody?.text == "corpo secondo","lettura dal secondo account")
        var draft = Draft()
        store.prepareReplySender(&draft)
        try check(draft.senderID == second.id && draft.signature == signature.text,"risposta con il profilo e la firma di ricezione")
        store.query = MailSearch(text:"città",account:second.id,sender:"shop",since:MailDate.parse("6 Dec 2026 12:00:00 +0000"),attachmentsOnly:true)
        store.submitSearch()
        while store.collecting { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.inbox.count == 1 && store.inbox.first?.origin == RemoteMailbox(account:second.id,name:"Archivio") && store.inbox.first?.messageKey == "18/1","ricerca oltre i primi 50, tutti i filtri e cartella di provenienza")
        try check(search.commands.contains("M3 UID SEARCH CHARSET UTF-8 ALL SENTSINCE 06-Dec-2026 FROM \"shop\" TEXT {6}") && search.commands.contains("città") && store.collectionNote.isEmpty,"ricerca IMAP UTF-8 per letterale")
        print("OK · arrivo unificato multiaccount, lettura, firma, casella offline e ricerca IMAP globale")
    }

    static func checkAddressListsAndNames() throws {
        let invalid = ["a..b@example.test", ".a@example.test", "a.@example.test", "a@-example.test", "a@example-.test", "a@ex..test", String(repeating:"a",count:65)+"@example.test", "a@"+String(repeating:"b",count:64)+".test", "a@example.test\r\nBcc: other@example.test"]
        for address in invalid {
            do { _ = try mailbox(address); throw MailError("Indirizzo non valido accettato: " + address) }
            catch { try check(error.localizedDescription.contains("indirizzi email validi"),"validazione di local-part e dominio") }
        }
        try check(try mailbox("first.last+tag@sub.example.test") == "first.last+tag@sub.example.test","indirizzo valido con tag")
        let addresses = try mailboxList("\"Rossi, <Mario>\" <mario@example.test>, Anna (ufficio) <anna@example.test>; mario@example.test")
        try check(addresses == ["mario@example.test","anna@example.test"],"nomi con virgole, parentesi angolari quotate, commenti e deduplicazione")
        let original = Letter(Data("From: autore@example.test\r\nReply-To: \"Rossi, Mario\" <mario@example.test>, Anna <anna@example.test>\r\nTo: me@example.test, team@example.test\r\n\r\nTesto".utf8))
        try check(try replyRecipients(to:original,ownAddress:"me@example.test") == addresses,"tutti gli indirizzi Reply-To")
        try check(try replyRecipients(to:original,ownAddress:"autore@example.test") == ["me@example.test","team@example.test"],"risposta a propria email")
        let quoted = Letter(Data("From: a@example.test\r\nReply-To: a@example.test, invalid..name@example.test\r\n\r\nText".utf8))
        do { _ = try replyRecipients(to:quoted,ownAddress:nil); throw MailError("Destinatario errato scartato silenziosamente") }
        catch { try check(error.localizedDescription.contains("indirizzi email validi"),"nessuna risposta parziale silenziosa") }
        let names = [
            ("filename*=ISO-8859-1''caf%E9.pdf","café.pdf"),
            ("filename*=UTF-8'it'citt%C3%A0.pdf","città.pdf"),
            ("filename*0=\"nome molto \"; filename*1=\"lungo.pdf\"","nome molto lungo.pdf"),
            ("filename*0*=UTF-8''citt%C3; filename*1*=%A0; filename*2=.pdf","città.pdf"),
            ("filename*0*=ISO-8859-1''caf; filename*1*=%E9.pdf","café.pdf")
        ]
        for (parameters,expected) in names {
            let letter = Letter(Data(("Content-Type: application/pdf\r\nContent-Disposition: attachment; " + parameters + "\r\n\r\nbytes").utf8))
            try check(letter.attachments().first?.name == expected,"nome MIME esteso e continuazioni: " + expected)
        }
        print("OK · indirizzi validi, risposte multiple e nomi MIME con charset e continuazioni")
    }

    static func nestedMail() -> String {
        "Content-Type: multipart/alternative; boundary=a\r\n\r\n--a\r\nContent-Type: text/plain\r\n\r\n" + String(repeating:"x",count:140_000) + "\r\n--a\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/html\r\n\r\n<p>Testo</p>\r\n--b\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=report.pdf\r\n\r\nPDF\r\n--b--\r\n--a--"
    }
    static func checkAttachmentClassification() throws {
        let inline = "Content-Type: multipart/related; boundary=r\r\n\r\n--r\r\nContent-Type: text/html\r\n\r\n<img src='cid:logo'>\r\n--r\r\nContent-Type: image/png; name=logo.png\r\nContent-ID: <logo>\r\nContent-Disposition: inline; filename=logo.png\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID\r\n--r--"
        let letter = Letter(Data(inline.utf8))
        try check(!letter.containsAttachment() && letter.attachments().isEmpty && !Row("1",letter).hasAttachments,"immagini HTML escluse da allegati e graffetta")
        try check(letter.formattedBody?.document(showImages:false).contains("data:image/png;base64,AQID") == true,"immagini inline ancora leggibili nel corpo HTML")
        let explicit = inline.replacingOccurrences(of:"Content-Disposition: inline;",with:"Content-Disposition: attachment;")
        try check(Letter(Data(explicit.utf8)).attachments().count == 1,"immagine allegata esplicitamente conservata")
        var row = Row("1",letter)
        try check(!MailSearch(attachmentsOnly:true).localMatch(letter,row:&row),"filtro allegati esclude loghi inline")
        let dir = directory.appendingPathComponent("Nested")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try Data(nestedMail().utf8).write(to:dir.appendingPathComponent("nested.eml"))
        try check(try archiveRows(dir).first?.hasAttachments == true,"allegato annidato oltre 128 KiB presente prima di aprire il file")
        let plain = #"("TEXT" "PLAIN" NIL NIL NIL "7BIT" 12 1)"#
        let graphic = #"("IMAGE" "PNG" ("NAME" "logo.png") "<logo>" NIL "BASE64" 4 NIL ("INLINE" ("FILENAME" "logo.png")))"#
        let pdf = #"("APPLICATION" "PDF" NIL NIL NIL "BASE64" 4 NIL ("ATTACHMENT" ("FILENAME*0*" "UTF-8''report.pdf")))"#
        try check(BodyStructure.hasAttachments("("+plain+graphic+" \"RELATED\")") == false,"BODYSTRUCTURE immagine incorporata")
        try check(BodyStructure.hasAttachments(graphic.replacingOccurrences(of:"INLINE",with:"ATTACHMENT")) == true,"BODYSTRUCTURE immagine allegata esplicitamente")
        try check(BodyStructure.hasAttachments("("+plain+"("+graphic+pdf+" \"MIXED\") \"ALTERNATIVE\")") == true,"BODYSTRUCTURE allegato annidato")
        try check(BodyStructure.hasAttachments(#"("TEXT" "PLAIN" ("CHARSET" "NAME") NIL NIL "7BIT" 10 1)"#) == false,"valore NAME non scambiato per parametro nome")
        try check(BodyStructure.hasAttachments(#"("APPLICATION" "PDF" ("NAME" {10}) NIL NIL "BASE64" 3)"#,literals:[Data("report.pdf".utf8)]) == true,"nome BODYSTRUCTURE literal")
        let literalHeader = Data("Subject: literal\r\n\r\n".utf8)
        let literalWire = Fixture([.line("* PREAUTH"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 1]"),.line("M1 OK"),
            .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(literalHeader.count)}"),.bytes(literalHeader),
            .line(#" BODYSTRUCTURE ("IMAGE" "PNG" ("NAME" {8}"#),.bytes(Data("logo.png".utf8)),
            .line(#") "<logo>" NIL "BASE64" 4 NIL ("INLINE" ("FILENAME" "logo.png"))))"#),.line("M2 OK")])
        try check(try IMAP(literalWire,user:"",password:"").list("INBOX",limit:50).rows.first?.hasAttachments == false,"FETCH con literal intestazione e nome immagine senza graffetta")
        let header = Data("Subject: inline\r\nContent-Type: multipart/related; boundary=r\r\n\r\n".utf8)
        let fixture = Fixture([.line("* PREAUTH"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 1]"),.line("M1 OK"),
            .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT CONTENT-TYPE)] {\(header.count)}"),.bytes(header),
            .line(" BODYSTRUCTURE ("+plain+graphic+" \"RELATED\"))"),.line("M2 OK")])
        try check(try IMAP(fixture,user:"",password:"").list("INBOX",limit:50).rows.first?.hasAttachments == false,"elenco IMAP non segnala logo inline")
        let popHeader = ["Content-Type: multipart/alternative; boundary=a", "", "."]
        let pop = Fixture((["+OK", "+OK", "+OK", "+OK", "1 uid", ".", "+OK"] + popHeader + ["+OK"] + nestedMail().components(separatedBy:"\r\n") + [".", "+OK"]).map(Packet.line))
        try check(try POP(pop,user:"u",password:"p").list(limit:50).rows.first?.hasAttachments == true,"elenco POP rileva allegati annidati con RETR")
        print("OK · allegati annidati locali, IMAP e POP; loghi HTML esclusi da filtro e inoltro")
    }

    @MainActor static func checkAccountIsolationAndForward() async throws {
        let suite = "mailgeek.fixes." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let root = directory.appendingPathComponent("Fixes")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let shelf = DraftShelf(root:root.appendingPathComponent("drafts"))
        let store = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        var ready = Profile(); ready.name = "Pronto"; ready.address = "a@example.test"; ready.smtpHost = "smtp.example.test"; ready.smtpAuth = false
        var locked = ready; locked.id = UUID(); locked.name = "Bloccato"; locked.smtpAuth = true; locked.smtpUser = "u"
        store.profiles = [ready,locked]
        try check(try store.senders(readSecrets:{ _ in throw MailError("locked") }).map(\.id) == [ready.id] && store.senderIssues.count == 1,"un account bloccato non nasconde gli altri mittenti")
        let ini = root.appendingPathComponent("mailgeek.ini")
        try Data("[Profile1]\nProfileName=Pronto\nPOPServer=\nUserName=\nAddress=a@example.test\n[Profile2]\nProfileName=Pronto\nPOPServer=\nUserName=\nAddress=b@example.test\n".utf8).write(to:ini)
        store.profiles = [ready]
        try store.importProfiles(from:ini)
        let ids = store.profiles.map(\.id)
        try check(ids.count == 2 && ids[0] == ready.id,"due sezioni INI distinte e vecchio profilo preservato")
        try store.importProfiles(from:ini)
        try check(store.profiles.map(\.id) == ids && store.profiles.map(\.legacyID).allSatisfy { $0 != nil },"reimportazione senza duplicati")
        let original = Data([0,255,42])
        let forward = Draft()
        let withFiles = try await store.prepareForward(forward,files:[MailFile(name:"report.pdf",type:"application/pdf",bytes:original)])
        let withoutFiles = try await store.prepareForward(Draft(),files:[])
        let reopened = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        try check(reopened.drafts.count == 2 && withFiles.attachments.count == 1 && withoutFiles.attachments.isEmpty,"scelta inoltro con e senza allegati persistente")
        try check(try shelf.files(withFiles).first?.bytes == original && shelf.files(withoutFiles).isEmpty,"byte originali conservati soltanto quando scelti")
        let outgoing = try makeMessage(from:"a@example.test",to:["b@example.test"],subject:"Inoltro",body:"testo",attachments:shelf.files(withFiles))
        try check(!outgoing.contains("Content-ID:") && Letter(Data(outgoing.utf8)).attachments().count == 1,"inoltro di testo senza immagini incorporate")
        var p = Profile.newIMAP; p.address = "a@example.test"; p.popHost = "old.example.test"; p.popUser = "u"; p.sentMailbox = "Sent"
        var pending = Draft(); pending.to = "b@example.test"
        var sent = 0, copied = 0
        do { try await store.deliver(pending,profile:p,smtp:{ _,_,_ in sent += 1 },copy:{ _,_,_,_ in throw MailError("offline") }) }
        catch { try check(error.localizedDescription.contains("già inviato"),"copia fallita dopo consegna") }
        let retryStore = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        let saved = retryStore.drafts.first { $0.id == pending.id }!
        try check(saved.submitted && saved.copyAccount == SentCopyAccount(p),"server originale persistito prima dell'invio")
        var changed = p; changed.popHost = "other.example.test"
        do { try await retryStore.deliver(saved,profile:changed,smtp:{ _,_,_ in sent += 1 },copy:{ _,_,_,_ in copied += 1 }); throw MailError("Server diverso accettato") }
        catch { try check(error.localizedDescription.contains("è cambiato"),"copia bloccata su altro server") }
        try check(sent == 1 && copied == 0 && retryStore.drafts.contains { $0.id == saved.id },"nessun reinvio né perdita della copia pendente")
        try await retryStore.deliver(saved,profile:p,smtp:{ _,_,_ in sent += 1 },copy:{ _,_,_,_ in copied += 1 })
        try check(sent == 1 && copied == 1,"ripristino profilo e recupero della sola copia")
        pending.id = UUID(); pending.submitted = true; pending.senderID = p.id; pending.copyFolder = "Sent"
        try shelf.keepMessage(outgoing,id:pending.id); try retryStore.saveDraft(pending)
        do { try await retryStore.deliver(pending,profile:p,smtp:{ _,_,_ in sent += 1 },copy:{ _,_,_,_ in copied += 1 }); throw MailError("Vecchia copia non verificabile accettata") }
        catch { try check(error.localizedDescription.contains("vecchia bozza"),"vecchie copie prive di destinazione conservate per recupero manuale") }
        try check(try shelf.message(pending.id) == outgoing,"messaggio inviato storico esportabile senza modifiche")
        print("OK · isolamento Portachiavi, sezioni INI, inoltri opzionali e destinazione originale degli inviati")
    }

    @MainActor static func main() async throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        try checkAddressListsAndNames()
        try checkAttachmentClassification()
        try await checkAccountIsolationAndForward()
        try checkFirstLaunchAccounts()
        try checkArchiveTrash()
        try checkPartialDraftLoad()
        try await checkDraftDelivery()
        try await checkConversations()
        try checkHTMLAndSearch()
        try await checkCombinedMail()
        try await checkUndoIMAP()
        try checkSignatures()
        try checkEditableProfiles()
        try checkSessionPasswords()
        try checkReaderLayout()
        try checkSidebar()
        let header = Data("Subject: Prova\r\nFrom: a@example.test\r\n\r\n".utf8)
        let raw = Data("Subject: Prova\r\n\r\nTest\r\n.\r\n".utf8)
        let selected: [Packet] = [.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 72] stabile")]
        let wire = Fixture([.line("* OK pronto"),.line("M1 OK login"),
            .line(#"* LIST (\HasNoChildren) "/" "INBOX""#),
            .line(#"* LIST (\Noselect) "/" "gruppo""#),
            .line(#"* LIST () "/" {10}"#),.bytes(Data("Citt&AOA-!".utf8)),.line(""),
            .line("M2 OK list")] + selected + [.line("M3 OK esamina"),
            .line("* 2 FETCH (FLAGS (\\Seen) BODY[HEADER.FIELDS (DATE FROM TO SUBJECT)] {\(header.count)}"),
            .bytes(header),.line(" UID 97)"),.line("M4 OK fetch")] + selected + [
            .line("M5 OK esamina"),.line("* 2 FETCH (UID 97 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M6 OK fetch")
        ])
        let imap = try IMAP(wire, user: "utente", password: "p\"ass")
        try check(wire.commands.first == #"M1 LOGIN "utente" "p\"ass""#, "escape LOGIN")
        try check(try imap.folders().map(\.title).sorted() == ["Città!","Posta in arrivo"].sorted(), "cartelle IMAP, letterale e UTF-7")
        let page = try imap.list("INBOX",limit: 50)
        try check(page.total == 2 && page.rows.count == 1 && page.rows[0].id == "72/97" && page.rows[0].unread == false && page.rows[0].subject == "Prova","intestazione IMAP")
        try check(try imap.read("72/97", folder: "INBOX") == raw, "corpo IMAP inalterato")
        for (operation,expected) in [("mark","M2 UID STORE 97 +FLAGS.SILENT (\\Seen)"),("unread","M2 UID STORE 97 -FLAGS.SILENT (\\Seen)"),("move","M3 UID MOVE 97 \"Cestino\""),("delete","M4 UID EXPUNGE 97")] {
            let channel = Fixture([.line("* PREAUTH pronto")] + selected + [.line("M1 OK selezione")] + (operation == "move" || operation == "delete" ? [.line("* CAPABILITY IMAP4rev1 MOVE UIDPLUS"),.line("M2 OK capacità"),.line("M3 OK operazione"),.line("M4 OK eliminato")] : [.line("M2 OK stato")]))
            let client = try IMAP(channel,user:"",password:"")
            switch operation {
            case "move": try check(try client.move("72/97",folder:"INBOX",to:"Cestino") == nil, "spostamento senza identificativo di ripristino")
            case "delete": try client.delete("72/97",folder:"INBOX")
            default: try client.mark("72/97",folder:"INBOX",seen:operation == "mark")
            }
            try check(channel.commands.last == expected,"comando " + operation)
        }
        let stale = Fixture([.line("* PREAUTH pronto")] + selected + [.line("M1 OK selezione")])
        let old = try IMAP(stale,user:"",password:"")
        do { try old.delete("71/97",folder:"INBOX"); throw MailError("Accettato UID obsoleto") }
        catch { try check(error.localizedDescription.contains("cartella è cambiata") && stale.commands.count == 1,"UIDVALIDITY prima delle modifiche") }
        let noPlus = Fixture([.line("* PREAUTH pronto")] + selected + [.line("M1 OK"),.line("* CAPABILITY IMAP4rev1"),.line("M2 OK")])
        do { try IMAP(noPlus,user:"",password:"").delete("72/97",folder:"INBOX"); throw MailError("Accettata eliminazione generale") }
        catch { try check(error.localizedDescription.contains("UIDPLUS") && noPlus.commands.count == 2,"nessuna cancellazione generale") }

        let popWire = Fixture(["+OK pronto","+OK","+OK","+OK","3 other","7 target",".","+OK","Subject: test","","..test",".","+OK"].map(Packet.line))
        let pop = try POP(popWire,user:"utente",password:"password")
        try check(try pop.act(uid:"target",delete:false) == Data("Subject: test\r\n\r\n.test\r\n".utf8) && popWire.commands.contains("RETR 7"),"UIDL POP3 e dot-stuffing")
        let deleteWire = Fixture(["+OK","+OK","+OK","+OK","5 target",".","+OK","+OK"].map(Packet.line))
        _ = try POP(deleteWire,user:"utente",password:"password").act(uid:"target",delete:true)
        try check(deleteWire.commands.suffix(2) == ["DELE 5","QUIT"], "cancellazione POP3 per UID")
        let subject = String(repeating:"È la città ",count:10)
        let message = try makeMessage(from:"a@example.test",to:["b@example.test","c@example.test"],subject:subject,body:"Prima\n.\nCaffè")
        let parsed = Letter(Data(message.utf8))
        try check(parsed["subject"] == subject && parsed.body == "Prima\n.\nCaffè", "andata e ritorno MIME UTF-8")
        let multipart = "Content-Type: multipart/alternative; boundary=\"abc\"\r\n\r\n--abc\r\nContent-Type: text/html\r\n\r\n<b>HTML</b>\r\n--abc\r\nContent-Type: text/plain; charset=iso-8859-1\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\ncaff=E8\r\n--abc--\r\n"
        try check(Letter(Data(multipart.utf8)).body.trimmingCharacters(in:.newlines) == "caffè","MIME multipart")
        let ini = Data("[Profile1]\r\nProfileName=Test\r\nPOPServer=pop.example.test\r\nPOPPort=110\r\nSMTPPort=25\r\nPassword=ignoredPassword\r\n".utf8)
        let imported = Profile.imported(ini)
        try check(imported.count == 1 && !imported[0].usesIMAP && imported[0].popPort == 995 && imported[0].smtpStartTLS,"migrazione profilo storico")
        try check(!(String(decoding: try JSONEncoder().encode(imported),as:UTF8.self).contains("ignoredPassword")),"segreti esclusi")
        try check(Profile.newIMAP.usesIMAP && Profile.newIMAP.popPort == 993,"nuovo profilo IMAP")
        print("OK · IMAP, POP3, messaggio SMTP/MIME e migrazione INI")
        if CommandLine.arguments.count == 3 {
            let records = Profile.imported(try Data(contentsOf: URL(fileURLWithPath:CommandLine.arguments[1])))
            let rows = try archiveRows(URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true))
            try check(rows.allSatisfy { row in
                guard let url = row.url else { return false }
                let m = Letter(try Data(contentsOf:url))
                return !m.headers.isEmpty && !m.body.isEmpty
            }, "lettura dei messaggi storici")
            let suite = "geek.legacy.test." + UUID().uuidString
            let defaults = UserDefaults(suiteName:suite)!
            defer { defaults.removePersistentDomain(forName:suite) }
            let imported = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
            let ini = URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
            try imported.importProfiles(from:ini)
            let firstSuite = "geek.firstlaunch." + UUID().uuidString
            let startupDefaults = UserDefaults(suiteName:firstSuite)!
            defer { startupDefaults.removePersistentDomain(forName:firstSuite) }
            let startup = Store(defaults:startupDefaults,shelf:testShelf,appDirectory:ini.deletingLastPathComponent())
            if ["mailgeek.ini","popcorn.ini"].contains(ini.lastPathComponent.lowercased()) {
                try check(startup.profiles.count == records.count && startup.profiles.allSatisfy(\.isDraft),"primo avvio con INI reale")
                let groups = Set(rows.compactMap { row -> String? in
                    guard let url = row.url else { return nil }
                    let dir = url.deletingLastPathComponent()
                    return dir.lastPathComponent == "Save" ? nil : dir.lastPathComponent
                })
                print("Primo avvio verificato · \(startup.profiles.count) bozze account · \(groups.filter { !startup.profiles(forArchiveGroup:$0).isEmpty }.count) gruppi archivio collegati")
            }
            print("INI verificato · \(imported.signatures.count) firme · \(imported.profiles.compactMap(\.signatureID).count) associazioni")
            print("Archivio locale verificato · \(rows.count) messaggi · \(records.count) profili riconosciuti")
        }
    }
}
