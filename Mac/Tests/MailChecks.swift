import Foundation
import AppKit

enum Packet { case line(String), bytes(Data) }
final class Fixture: LiteralWire {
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
func check(_ condition: @autoclosure () throws -> Bool, _ why: String) throws {
    guard try condition() else { throw MailError("Test fallito · " + why) }
}
func waitForFixture(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout:.now() + 5) == .success
}
final class FixtureGate: LiteralWire {
    let base: Fixture
    let trigger: String
    let entered = DispatchSemaphore(value:0), resume = DispatchSemaphore(value:0)
    private(set) var cancelled = false
    init(_ base: Fixture, trigger: String) { self.base = base; self.trigger = trigger }
    func write(_ command: String) throws {
        try base.write(command)
        if command.contains(trigger) {
            let control = MailOperation.current
            let registration = control?.onCancel { self.cancelled = true; self.resume.signal() }
            defer { if let registration { control?.removeHandler(registration) } }
            entered.signal()
            guard waitForFixture(resume) else { throw MailError("Timeout test rete sospesa") }
            try control?.check()
        }
    }
    func line() throws -> Data { try base.line() }
    func bytes(_ count: Int) throws -> Data { try base.bytes(count) }
    func waitUntilEntered() async throws {
        let started = await Task.detached { waitForFixture(self.entered) }.value
        try check(started,"comando sospeso raggiunto")
    }
}
@MainActor func eventually(_ condition: () -> Bool) async throws {
    let end = Date().addingTimeInterval(5)
    while !condition() && Date() < end { try await Task.sleep(nanoseconds:1_000_000) }
    try check(condition(),"operazione asincrona completata entro il limite")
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
    @MainActor static func checkProfileOrder() throws {
        let suite = "geek.order.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        func profile(_ name: String) -> Profile { var p = Profile(); p.name = name; return p }
        let unsorted = ["T4K - info","ACIIEF - Info","1nota.eu - info","aciief - aciief","ISM - Istituto","ACIIEF - Uff St"].map(profile)
        defaults.set(try JSONEncoder().encode(unsorted), forKey:"profiles")
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        let expected = ["1nota.eu - info","aciief - aciief","ACIIEF - Info","ACIIEF - Uff St","ISM - Istituto","T4K - info"]
        try check(store.profiles.map(\.name) == expected, "profili in ordine alfabetico alla riapertura")
        let saved = try JSONDecoder().decode([Profile].self,from:defaults.data(forKey:"profiles")!)
        try check(saved.map(\.name) == expected, "ordine alfabetico conservato nei profili salvati")
        print("OK · profili in ordine alfabetico a ogni riavvio")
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
        try check(store.visible.count == 1 && store.selected == store.visible.first?.id && store.raw == nil, "selezione del messaggio rimasto dopo rimozione")
        try check(try Data(contentsOf:trash) == mail && archiveRows(root).map { $0.url?.lastPathComponent } == ["b.txt"], "spostamento del solo file selezionato")
        print("OK · messaggio archiviato in Cestino simulato e archivio riletto")
    }
    @MainActor static func checkSessionPasswords() throws {
        let invalidCode = Secrets.keychainFailure(-67049, action:"Accesso al Portachiavi non riuscito").localizedDescription
        try check(invalidCode.contains("-67049") && invalidCode.contains("⌘Q") && invalidCode.contains("firma"), "errore di codice eseguibile distinto dal blocco del Portachiavi")
        let denied = Secrets.keychainFailure(-128, action:"Accesso al Portachiavi non riuscito").localizedDescription
        try check(denied.contains("-128") && denied.contains("sessione") && !denied.contains("⌘Q"), "rifiuto di accesso distinto dall’app aggiornata")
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
        legacy.name = "Lavoro\n\nLavoro"
        legacy.popHost = "imap.example.test\n\n"; legacy.smtpHost = " smtp.example.test\t"
        legacy.popUser = "mittente@example.test"; legacy.popPort = 993
        defaults.set(try JSONEncoder().encode([legacy]), forKey:"profiles")
        let repaired = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        let persisted = try JSONDecoder().decode([Profile].self,from:defaults.data(forKey:"profiles")!)
        guard let recovered = persisted.first else { throw MailError("Profilo recuperato assente") }
        try check(repaired.profiles == persisted && recovered.name == "Lavoro" &&
                  recovered.popHost == "imap.example.test" && recovered.smtpHost == "smtp.example.test" &&
                  recovered.hasIncomingSettings && recovered.id == legacy.id && recovered.popPort == 993 && recovered.popUser == legacy.popUser,
                  "profili già salvati riparati senza cambiare identità, porta o nome utente")
        var pasted = recovered
        pasted.name = "Ufficio\r\nAcquisti"; pasted.popHost = " imap.nuovo.example.test\n"
        try repaired.store(pasted,secrets:empty,previous:empty,asDraft:true)
        try check(repaired.profiles.first?.name == "Ufficio Acquisti" && repaired.profiles.first?.popHost == "imap.nuovo.example.test",
                  "nuovo incolla normalizzato durante il salvataggio")
        pasted.popHost = " imap://imap.example.test:993\n"
        try check(pasted.normalizedInput.incomingSettingsIssue != nil,"URL e porte incorporate nel server restano non validi")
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
        let signedURL = "https://verify.example.test/?Context=123&Identity.IdentityName=reader%40example.test&X-Amz-Date=20261212T221703Z&X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=synthetic%2F20261212%2Feu-north-1%2Fses%2Faws4_request&Operation=ConfirmVerification&X-Amz-Signature=" + String(repeating:"a",count:64)
        let plain = "Apri (\(signedURL)). Ignora file:///etc/hosts."
        let linked = HTMLMail.linkedText(plain)
        try check(linked.map { String($0.characters) } == plain && linked?.runs.compactMap { $0.link?.absoluteString } == [signedURL],
                  "link HTTPS nel testo semplice con query firmata intatta e senza rendere cliccabili i file locali")
        try check(HTMLMail(plainText:plain).document(showImages:false).contains("href=\"" + signedURL.replacingOccurrences(of:"&",with:"&amp;") + "\""),
                  "link firmato intatto nella sezione semplice di un messaggio HTML")
        let html = """
        <html><head><title>Metadati</title></head><body><h1>Ricevuta</h1><table><tr><td>città e caffè</td></tr></table>
        <img src="https://images.example.test/banner.jpg" alt="Logo"><img src="cid:local" alt="Locale">
        <script>unwanted()</script><a href="https://example.test/receipt">Apri</a></body></html>
        """
        let mail = Letter(Data(("Content-Type: text/html; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + Data(html.utf8).base64EncodedString()).utf8))
        guard let formatted = mail.formattedBody else { throw MailError("HTML non decodificato") }
        let reader = formatted.document(showImages: false, subject: "<script>alert(1)</script>", fields: [("Da", "Mario <mario@example.test>")])
        try check(reader.contains("<header>") && reader.contains("&lt;script&gt;") && !reader.contains("<script>") && reader.contains("Mario &lt;mario@example.test&gt;"), "intestazioni email visualizzate come testo nel lettore HTML")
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
                            .line("* 200 FETCH (UID 97 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M2 OK"),
                            .line("* 200 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M3 OK"),.line("M4 OK")])
        // La ricerca interroga prima Posta in arrivo, poi le cartelle personali.
        let search = Fixture([.line("* PREAUTH"),.line("* LIST () \"/\" \"Archivio\""),.line("M1 OK"),
                              .line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M2 OK"),
                              .line("* 200 EXISTS"),.line("* OK [UIDVALIDITY 18]"),.line("M3 OK"),.line("+ testo"),.line("* SEARCH 1 2"),.line("M4 OK"),
                              .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(older.count)}"),.bytes(older),.line(" BODYSTRUCTURE (\"APPLICATION\" \"PDF\" (\"NAME\" \"ricevuta.pdf\")))"),
                              .line("* 2 FETCH (UID 2 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(newer.count)}"),.bytes(newer),.line(" BODYSTRUCTURE (\"TEXT\" \"PLAIN\"))"),.line("M5 OK")])
        var channels = [first.id:[list(older)],second.id:[list(newer),read,search]]
        let channelLock = NSLock()
        let store = Store(defaults:defaults,shelf:DraftShelf(root:root.appendingPathComponent("Drafts")),appDirectory:root,openIMAP:{ profile,_ in
            channelLock.lock(); defer { channelLock.unlock() }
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
        while store.markingRead && Date() < deadline { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.raw == raw && store.formattedBody?.text == "corpo secondo","lettura dal secondo account")
        try check(store.selectedRow?.unread == false && store.inbox[1].unread == true &&
                  read.commands.contains("M4 UID STORE 97 +FLAGS.SILENT (\\Seen)"),"apertura nell’arrivo unificato segna letto solo l’account selezionato")
        var draft = Draft()
        store.prepareReplySender(&draft)
        try check(draft.senderID == second.id && draft.signature == signature.text,"risposta con il profilo e la firma di ricezione")
        store.query = MailSearch(text:"città",account:second.id,sender:"shop",since:MailDate.parse("6 Dec 2026 12:00:00 +0000"),attachmentsOnly:true)
        store.submitSearch()
        while store.collecting { try await Task.sleep(nanoseconds:1_000_000) }
        try check(store.inbox.count == 1 && store.inbox.first?.origin == RemoteMailbox(account:second.id,name:"Archivio") && store.inbox.first?.messageKey == "18/1","ricerca oltre i primi 50, tutti i filtri e cartella di provenienza")
        try check(search.commands.first(where:{ $0.contains("EXAMINE") }) == "M2 EXAMINE \"INBOX\"" && search.commands.contains("M4 UID SEARCH CHARSET UTF-8 ALL SENTSINCE 06-Dec-2026 FROM \"shop\" TEXT {6}") && search.commands.contains("città") && store.collectionNote.isEmpty,"ricerca IMAP UTF-8 per letterale")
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

    // Difetti emersi dall'analisi del 14 dicembre 2026.
    @MainActor static func checkReportedDefects() async throws {
        func letter(_ text: String) -> Letter { Letter(Data(text.replacingOccurrences(of:"\n",with:"\r\n").utf8)) }
        let comma = letter("From: =?UTF-8?Q?Rossi=2C_Mario?= <mario@example.test>\nTo: me@example.test\n\nTesto")
        try check(try replyRecipients(to:comma,ownAddress:"me@example.test") == ["mario@example.test"],"risposta a un nome codificato con virgola")
        let broken = letter("From: =?UTF-8?B?Um9zc2ksIE1hcmlv?= mario@@example.test\nReply-To: ok@example.test\n\nTesto")
        try check(try replyRecipients(to:broken,ownAddress:nil) == ["ok@example.test"],"Reply-To valido con mittente non interpretabile")
        let own = letter("From: me@example.test\nTo: =?UTF-8?Q?Bianchi=3B_Luca?= <luca@example.test>\n\nTesto")
        try check(try replyRecipients(to:own,ownAddress:"ME@example.test") == ["luca@example.test"],"risposta a propria mail con nome codificato")
        try check(SpamRule.sender(comma["from"]) == "mario@example.test","mittente antispam con virgola nel nome decodificato")
        try check(SpamRule.sender("Uno <a@example.test>, Due <b@example.test>") == nil &&
                  SpamRule.sender("Finto, <buono@example.test> <cattivo@example.test>") == nil,"mittenti multipli o ambigui restano esclusi")

        let photo = letter("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/plain\n\nEcco la foto.\n--B\nContent-Type: image/jpeg; name=\"IMG_0001.jpeg\"\nContent-Disposition: inline; filename=\"IMG_0001.jpeg\"\nContent-Transfer-Encoding: base64\n\nAQID\n--B--")
        let files = photo.attachments()
        try check(photo.containsAttachment() && files.count == 1 && files[0].name == "IMG_0001.jpeg" && files[0].bytes == Data([1,2,3]),"foto inline con nome file disponibile come allegato")
        let mixed = letter("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/html\n\n<img src=\"cid:logo%40x\">\n--B\nContent-Type: image/png; name=logo.png\nContent-ID: <logo@x>\nContent-Disposition: inline; filename=logo.png\nContent-Transfer-Encoding: base64\n\nAQID\n--B--")
        try check(!mixed.containsAttachment() && mixed.attachments().isEmpty,"immagine richiamata dall’HTML ancora esclusa fuori da multipart/related")
        let text = #"("TEXT" "PLAIN" NIL NIL NIL "7BIT" 12 1)"#
        let apple = #"("IMAGE" "JPEG" ("NAME" "IMG_0001.jpeg") NIL NIL "BASE64" 4 NIL ("INLINE" ("FILENAME" "IMG_0001.jpeg")))"#
        try check(BodyStructure.hasAttachments("("+text+apple+" \"MIXED\")") == true &&
                  BodyStructure.hasAttachments("("+text+apple+" \"RELATED\")") == false,"BODYSTRUCTURE: foto inline con nome fuori da multipart/related")

        let boxes = ["Clienti","Trash","Junk","Sent","INBOX","Archive"].map { IMAPFolder(name:$0) }
        try check(IMAPFolder.searchOrder(boxes).map(\.name) == ["INBOX","Sent","Archive","Clienti","Junk","Trash"],"ordine delle cartelle nella ricerca globale")

        let reference = MailDate.parse("Sun, 21 Mar 2004 18:08:00 +0100")
        try check(reference != nil && MailDate.parse("Sun, 21 Mar 04 18:08:00 +0100") == reference &&
                  MailDate.parse("21 Mar 04 18:08 +0100") == reference && MailDate.parse("Sun,  21 Mar 2004 17:08:00 GMT") == reference &&
                  MailDate.parse("Sun, 21 Mar 2004 12:08:00 EST") == reference && MailDate.parse("Sun, 21 Mar 2004 17:08:00") == reference &&
                  MailDate.parse("Mon, 4 Jan 99 10:00:00 +0000") == MailDate.parse("Mon, 4 Jan 1999 10:00:00 +0000"),"anni a due cifre e fusi orari con nome")
        try check(decodeHeader("=?UTF-8?B?UGVyY2jD?= =?UTF-8?B?qQ==?= no") == "Perché no" &&
                  decodeHeader("=?ISO-8859-1?Q?caf=E9?= =?UTF-8?Q?_s=C3=AC?=") == "café sì","parole codificate spezzate a metà carattere")
        let imported = Profile.imported(Data("[Profile1]\nProfileName=Vecchio\nPopServer=pop.example.test\nSmtpServer=smtp.example.test\n".utf8))
        try check(imported.first?.smtpPort == 587 && imported.first?.smtpStartTLS == true,"INI senza porta SMTP proposto come 587 STARTTLS")

        let suite = "mailgeek.defects." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:DraftShelf(root:directory.appendingPathComponent("BozzeDifetti")),appDirectory:directory,
                          openIMAP:{ _,_ in throw MailError("Connessione imprevista") })
        var p = Profile.newIMAP
        p.name = "Automatico"; p.address = "mitt@example.test"; p.popHost = "mail.example.test"; p.popUser = "u"; p.smtpHost = "mail.example.test"
        store.profiles = [p]
        store.mailboxes[p.id] = [IMAPFolder(name:"INBOX"),IMAPFolder(name:"INBOX.Sent",delimiter:"."),IMAPFolder(name:"INBOX.Trash",delimiter:".")]
        try check(store.sentCopyFolder(for:p) == "INBOX.Sent","cartella Inviati rilevata senza scelta esplicita")
        var chosen = p; chosen.sentMailbox = "Archivio invii"
        var disabled = p; disabled.providerKeepsSent = true
        var gmail = p; gmail.smtpHost = "smtp.gmail.com"
        var pop = p; pop.imap = false
        try check(store.sentCopyFolder(for:chosen) == "Archivio invii" && store.sentCopyFolder(for:disabled) == nil &&
                  store.sentCopyFolder(for:gmail) == nil && store.sentCopyFolder(for:pop) == nil,"scelta esplicita, copia disattivata, provider che salva da solo e POP3")
        var draft = Draft(); draft.to = "dest@example.test"; draft.subject = "Copia automatica"; draft.body = "Testo"
        var copies = [String]()
        try await store.deliver(draft,profile:p,smtp:{ _,_,_ in },copy:{ _,folder,_,retry in
            try check(!retry,"prima copia"); copies.append(folder)
        })
        try check(copies == ["INBOX.Sent"] && store.drafts.isEmpty,"invio senza scelta esplicita copiato nella cartella Inviati")
        draft = Draft(); draft.to = "dest@example.test"; draft.subject = "Senza copia"
        try await store.deliver(draft,profile:disabled,smtp:{ _,_,_ in },copy:{ _,_,_,_ in throw MailError("Copia non richiesta") })
        try check(copies.count == 1,"nessuna copia quando la conserva il provider")
        let restored = try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(disabled))
        try check(restored.providerKeepsSent == true && (try JSONDecoder().decode([Profile].self,from:Data(#"[{"id":"\#(UUID().uuidString)","name":"x","address":"","popHost":"","popUser":"","smtpHost":"","smtpUser":"","popPort":993,"smtpPort":465,"smtpStartTLS":false,"smtpAuth":true}]"#.utf8)))[0].providerKeepsSent == nil,"profili salvati prima della correzione ancora leggibili")
        print("OK · risposte con nomi codificati, foto inline, ordine di ricerca, date storiche e copia automatica degli inviati")
    }

    // Nome del mittente, Cc, Ccn e Rispondi a tutti.
    @MainActor static func checkCopiesAndSenderName() async throws {
        func letter(_ text: String) -> Letter { Letter(Data(text.replacingOccurrences(of:"\n",with:"\r\n").utf8)) }
        try check(senderHeader(name:nil,address:"a@example.test") == "a@example.test" &&
                  senderHeader(name:"  ",address:"a@example.test") == "a@example.test","senza nome parte il solo indirizzo")
        try check(senderHeader(name:"Mario Rossi",address:"a@example.test") == "Mario Rossi <a@example.test>","nome semplice in chiaro")
        try check(senderHeader(name:"Rossi, Mario \"Studio\"",address:"a@example.test") == "\"Rossi, Mario \\\"Studio\\\"\" <a@example.test>","nome con caratteri speciali tra virgolette")
        try check(senderHeader(name:"Mario\r\nBcc: x@example.test",address:"a@example.test") == "\"Mario Bcc: x@example.test\" <a@example.test>","ritorni a capo nel nome resi innocui")
        let accented = senderHeader(name:"Scuola Niccolò Tommaseo, segreteria didattica e amministrazione",address:"info@example.test")
        try check(accented.components(separatedBy:"\r\n").allSatisfy { $0.utf8.count <= 76 && $0.utf8.allSatisfy { (32...126).contains($0) } } &&
                  accented.hasSuffix("<info@example.test>"),"nome accentato codificato e ripiegato")
        for name in ["Mario Rossi","Rossi, Mario \"Studio\"","Scuola Niccolò Tommaseo, segreteria didattica e amministrazione","=?finto?="] {
            let text = try makeMessage(from:"info@example.test",senderName:name,to:["b@example.test"],subject:"Prova",body:"Testo")
            let parsed = Letter(Data(text.utf8))
            let expected = name.contains(",") || name.contains("=?") ? nil : name
            try check(try mailboxList(parsed.headers["from"] ?? "") == ["info@example.test"],"indirizzo del mittente riletto: " + name)
            if let expected { try check(parsed["from"] == expected + " <info@example.test>","nome del mittente riletto: " + name) }
            else { try check(parsed["from"].contains(name.replacingOccurrences(of:"\"",with:"\\\"")) || parsed["from"].contains(name),"nome particolare riletto: " + name) }
        }

        let lists = try deliveryRecipients(to:"a@example.test, B@example.test",cc:"b@example.test; c@example.test",bcc:"C@example.test, d@example.test, a@example.test")
        try check(lists.to == ["a@example.test","B@example.test"] && lists.cc == ["c@example.test"] && lists.bcc == ["d@example.test"],"stesso indirizzo una sola volta tra A, Cc e Ccn")
        let onlyTo = try deliveryRecipients(to:"a@example.test",cc:nil,bcc:"  ")
        try check(onlyTo.cc.isEmpty && onlyTo.bcc.isEmpty,"Cc e Ccn vuoti")
        do { _ = try deliveryRecipients(to:"a@example.test",cc:"non valido",bcc:nil); throw MailError("Cc non valido accettato") }
        catch let error as MailError { try check(error.localizedDescription != "Cc non valido accettato","Cc non valido rifiutato") }
        do { _ = try deliveryRecipients(to:"",cc:"c@example.test",bcc:nil); throw MailError("Invio senza A accettato") }
        catch let error as MailError { try check(error.localizedDescription != "Invio senza A accettato","campo A obbligatorio") }

        let message = try makeMessage(from:"info@example.test",to:["a@example.test"],cc:["c@example.test","e@example.test"],subject:"Con copia",body:"Testo")
        try check(message.contains("\r\nTo: a@example.test\r\nCc: c@example.test,\r\n e@example.test\r\nSubject: Con copia\r\n") && !message.lowercased().contains("bcc"),"Cc nelle intestazioni, nessun Ccn nel messaggio")
        let kept = sentCopy(of:message,bcc:["d@example.test","f@example.test"])
        try check(kept == message.replacingOccurrences(of:"\r\nSubject: ",with:"\r\nBcc: d@example.test,\r\n f@example.test\r\nSubject: ") &&
                  Letter(Data(kept.utf8))["bcc"].contains("f@example.test") && Letter(Data(kept.utf8)).body == Letter(Data(message.utf8)).body &&
                  sentCopy(of:message,bcc:[]) == message,"Ccn solo nella copia conservata")

        let group = letter("From: Capo <capo@example.test>\nTo: Io <me@example.test>, =?UTF-8?Q?Bianchi=2C_Luca?= <luca@example.test>\nCc: anna@example.test, CAPO@example.test, ME@example.test\n\nTesto")
        let all = try replyAllRecipients(to:group,ownAddress:"me@example.test")
        try check(all.to == ["capo@example.test"] && all.cc == ["luca@example.test","anna@example.test"],"rispondi a tutti senza sé stessi né doppioni")
        let replyTo = letter("From: lista@example.test\nReply-To: autore@example.test\nTo: undisclosed-recipients:;\nCc: anna@example.test\n\nTesto")
        let listed = try replyAllRecipients(to:replyTo,ownAddress:"me@example.test")
        try check(listed.to == ["autore@example.test"] && listed.cc == ["anna@example.test"],"rispondi a tutti con Reply-To e destinatari non dichiarati")
        let mine = letter("From: me@example.test\nTo: luca@example.test\nCc: anna@example.test\n\nTesto")
        let again = try replyAllRecipients(to:mine,ownAddress:"me@example.test")
        try check(again.to == ["luca@example.test"] && again.cc == ["anna@example.test"],"rispondi a tutti a una propria mail")
        let alone = try replyAllRecipients(to:letter("From: capo@example.test\nTo: me@example.test\n\nTesto"),ownAddress:"me@example.test")
        try check(alone.to == ["capo@example.test"] && alone.cc.isEmpty,"rispondi a tutti con un solo interlocutore")

        let old = try JSONDecoder().decode(Draft.self,from:Data(#"{"id":"\#(UUID().uuidString)","attachments":[],"transmitting":false,"submitted":false,"modified":0,"to":"a@example.test","subject":"s","body":"","quote":"","signature":"","signatureBelowQuote":false}"#.utf8))
        try check(old.cc == nil && old.bcc == nil && old.to == "a@example.test","bozze precedenti ancora leggibili")
        var copyOnly = Draft(); copyOnly.bcc = "d@example.test"
        try check(copyOnly.hasContent && !Draft().hasContent,"bozza con solo Ccn considerata non vuota")
        let imported = Profile.imported(Data("[Profile1]\nProfileName=Vecchio\nFullName=Mario Rossi\nPopServer=pop.example.test\nSmtpServer=smtp.example.test\n".utf8))
        try check(imported.first?.senderName == "Mario Rossi","nome completo importato dall'INI")
        var typed = Profile(); typed.senderName = "  Mario\nRossi  "
        try check(typed.normalizedInput.senderName == "Mario Rossi" && Profile().normalizedInput.senderName == nil,"nome del mittente ripulito")

        let suite = "mailgeek.copies." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:DraftShelf(root:directory.appendingPathComponent("BozzeCopie")),appDirectory:directory,
                          openIMAP:{ _,_ in throw MailError("Connessione imprevista") })
        var p = Profile.newIMAP
        p.name = "Copie"; p.address = "mitt@example.test"; p.senderName = "Segreteria Demo"
        p.popHost = "mail.example.test"; p.popUser = "u"; p.smtpHost = "mail.example.test"; p.sentMailbox = "Sent"
        store.profiles = [p]
        var draft = Draft(); draft.to = "a@example.test"; draft.cc = "c@example.test"; draft.bcc = "d@example.test"; draft.subject = "Tre campi"; draft.body = "Testo"
        var envelope = [String](), transmitted = "", copied = ""
        try await store.deliver(draft,profile:p,smtp:{ _,recipients,text in envelope = recipients; transmitted = text },copy:{ _,_,text,_ in copied = text })
        try check(envelope == ["a@example.test","c@example.test","d@example.test"],"busta SMTP con A, Cc e Ccn")
        try check(transmitted.hasPrefix("From: Segreteria Demo <mitt@example.test>\r\n") && transmitted.contains("\r\nCc: c@example.test\r\n") &&
                  !transmitted.contains("d@example.test"),"messaggio trasmesso con nome del mittente e senza destinatari nascosti")
        try check(copied.contains("\r\nBcc: d@example.test\r\n") && copied.replacingOccurrences(of:"Bcc: d@example.test\r\n",with:"") == transmitted,
                  "copia negli inviati identica al messaggio trasmesso, più il Ccn")
        print("OK · nome del mittente, Cc, Ccn e Rispondi a tutti")
    }

    // Richiesta di file: il codice [allegato] diventa il link alla pagina di caricamento.
    @MainActor static func checkUploadLink() async throws {
        let open = UploadService(address:" https://esempio.test/rac/ ")
        try check(try open.link() == "https://esempio.test/rac/","pagina senza segreto: link semplice")
        try check(try open.apply(to:"Carica qui: [allegato]\ne anche qui [ALLEGATO].") ==
                  "Carica qui: https://esempio.test/rac/\ne anche qui https://esempio.test/rac/.","codice sostituito in ogni punto, senza distinguere le maiuscole")
        try check(UploadService.contains("x [Allegato] y") && !UploadService.contains("allegato") && !UploadService.contains("[allegati]"),"riconoscimento del codice")
        // Valore di riferimento calcolato con il codice PHP della pagina (UploadToken::sign di Pico).
        let signed = UploadService(address:"https://esempio.test/rac/",secret:"segreto-di-prova")
        let moment = Date(timeIntervalSince1970:1_800_000_000)
        try check(try signed.link(now:moment) == "https://esempio.test/rac/?t=eyJleHAiOjE4MDI1OTIwMDB9.8f61db32f634a9ff126302acac6f270150afdcf2b64043b249ea7a8f92155004","link firmato identico a quello generato in PHP, valido 30 giorni")
        try check(try UploadService(address:"https://esempio.test/rac/?lang=it",secret:"segreto-di-prova").link(now:moment).contains("?lang=it&t=eyJ"),"token aggiunto a un indirizzo con parametri")
        for bad in ["http://esempio.test/rac/","esempio.test/rac","https://utente:pw@esempio.test/","https://esempio.test/a b","https://esempio.test/<x>","ftp://esempio.test/","https://esempio.test/#parte"] {
            do { _ = try UploadService(address:bad).link(); throw MailError("accettato " + bad) }
            catch let error as MailError { try check(!error.localizedDescription.hasPrefix("accettato"),"indirizzo rifiutato: " + bad) }
        }
        try check(try UploadService(address:"http://localhost:8082/").link() == "http://localhost:8082/","pagina locale di prova ammessa")

        let suite = "mailgeek.upload." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        func makeStore() -> Store {
            Store(defaults:defaults,shelf:DraftShelf(root:directory.appendingPathComponent("BozzeCaricamento")),appDirectory:directory,
                  openIMAP:{ _,_ in throw MailError("Connessione imprevista") })
        }
        let store = makeStore()
        var p = Profile.newIMAP
        p.name = "Richieste"; p.address = "mitt@example.test"; p.popHost = "mail.example.test"; p.popUser = "u"; p.smtpHost = "mail.example.test"; p.providerKeepsSent = true
        store.profiles = [p]
        var raw = ""
        func send(_ body: String, quote: String = "") async throws -> String {
            var draft = Draft(); draft.to = "a@example.test"; draft.subject = "Documenti"; draft.body = body; draft.quote = quote
            var text = ""
            try await store.deliver(draft,profile:p,smtp:{ _,_,message in text = message })
            raw = text
            return Letter(Data(text.utf8)).body
        }
        let untouched = try await send("Carica il file: [allegato]")
        try check(untouched.contains("[allegato]"),"senza pagina impostata il testo resta invariato")
        var kept = [String]()
        do { try store.saveUploadService(address:"non valido",secret:"",writeSecret:{ kept.append($0) }); throw MailError("indirizzo non valido salvato") }
        catch let error as MailError { try check(error.localizedDescription != "indirizzo non valido salvato" && kept.isEmpty && store.uploadAddress.isEmpty,"indirizzo non valido non salvato") }
        try store.saveUploadService(address:"https://esempio.test/rac/",secret:"",writeSecret:{ kept.append($0) })
        try check(kept == [""] && store.uploadAddress == "https://esempio.test/rac/" && !store.uploadSigned,"pagina salvata senza segreto")
        let plain = try await send("Carica il file: [allegato]\nGrazie",quote:"> testo citato con [allegato]")
        try check(plain.contains("Carica il file: https://esempio.test/rac/\n") && plain.contains("> testo citato con [allegato]"),"link nel testo scritto, citazione lasciata intatta")
        // Versione HTML: la scritta «carica il file» al posto dell'indirizzo; la citazione resta com'è.
        let rich = Letter(Data(raw.utf8)).formattedBody?.text ?? ""
        try check(raw.contains("Content-Type: multipart/alternative") && raw.contains("Content-Type: text/html; charset=UTF-8") &&
                  rich.contains("Carica il file: carica il file") && rich.contains("Grazie") && !rich.contains("esempio.test") &&
                  rich.contains("> testo citato con [allegato]"),"versione HTML con «carica il file» al posto dell’indirizzo")
        try check(raw.components(separatedBy:"\r\n").allSatisfy { $0.utf8.count <= 76 },"righe del messaggio entro 76 caratteri")
        let ordinary = try await send("Nessuna richiesta")
        try check(ordinary == "Nessuna richiesta\n" && !raw.contains("multipart/") && !raw.contains("text/html"),"messaggi senza codice invariati, solo testo")

        let link = "https://esempio.test/rac/?t=abc.def&x=1"
        let page = htmlAlternative(of:"Buongiorno,\r\nper il documento " + link + ".\r\n" + link + "\r\nFatto! " + link + "\r\n  Rientro & <saluti>\r\nSito: https://altro.test/a?b=1&c=2, grazie",uploadLink:link)
        let anchor = "<a href=\"https://esempio.test/rac/?t=abc.def&amp;x=1\" target=\"_blank\" rel=\"noopener\" style=\"color:#1155cc;text-decoration:underline\">"
        try check(page.contains("per il documento " + anchor + "carica il file</a>.<br>"),"scritta al posto del link, punteggiatura fuori dal link")
        try check(page.contains("<br>\r\n" + anchor + "Carica il file</a><br>") && page.contains("Fatto! " + anchor + "Carica il file</a>"),"maiuscola a inizio riga e dopo la fine di una frase")
        try check(page.contains("&nbsp;&nbsp;Rientro &amp; &lt;saluti&gt;<br>"),"spazi iniziali conservati e caratteri speciali neutralizzati")
        try check(page.contains("Sito: <a href=\"https://altro.test/a?b=1&amp;c=2\" target=\"_blank\" rel=\"noopener\">https://altro.test/a?b=1&amp;c=2</a>, grazie"),"altri indirizzi cliccabili e scritti per esteso")
        let bytes = Data([37,80,68,70])
        let mixed = Letter(Data(try makeMessage(from:"mitt@example.test",to:["a@example.test"],subject:"Documenti",body:"Qui: " + link,
                                                attachments:[MailFile(name:"modulo.pdf",type:"application/pdf",bytes:bytes)],uploadLink:link).utf8))
        try check(mixed.body == "Qui: " + link && mixed.formattedBody?.text.contains("Qui: carica il file") == true &&
                  mixed.attachments().count == 1 && mixed.attachments()[0].bytes == bytes,"versione HTML insieme a un allegato vero")
        let absent = try makeMessage(from:"mitt@example.test",to:["a@example.test"],subject:"Documenti",body:"Nessun link",uploadLink:link)
        try check(!absent.contains("multipart/"),"link non presente nel testo: solo testo semplice")

        try store.saveUploadService(address:"https://esempio.test/rac/",secret:" segreto-di-prova ",writeSecret:{ kept.append($0) })
        try check(kept.last == "segreto-di-prova" && store.uploadSigned,"segreto consegnato al Portachiavi, non alle preferenze")
        try check(defaults.dictionaryRepresentation().values.allSatisfy { !String(describing:$0).contains("segreto-di-prova") },"segreto assente dalle preferenze")
        store.readUploadSecret = { "segreto-di-prova" }
        let withToken = try await send("Carica: [allegato]")
        // Il testo semplice è ora una delle due alternative: non ha più l'a capo finale del messaggio.
        try check(withToken.range(of:#"^Carica: https://esempio\.test/rac/\?t=[A-Za-z0-9_-]+\.[0-9a-f]{64}$"#,options:.regularExpression) != nil,"link firmato nel messaggio spedito")
        try check(Letter(Data(raw.utf8)).formattedBody?.text.contains("Carica: carica il file") == true,"link firmato dietro la scritta nella versione HTML")
        let copied = try await store.uploadLink()
        try check(copied.range(of:#"^https://esempio\.test/rac/\?t=[A-Za-z0-9_-]+\.[0-9a-f]{64}$"#,options:.regularExpression) != nil,"link da copiare firmato come quello spedito")
        store.readUploadSecret = { "" }
        do { _ = try await store.uploadLink(); throw MailError("copiato senza firma") }
        catch let error as MailError { try check(error.localizedDescription != "copiato senza firma","segreto mancante: nessun link da copiare") }
        do { _ = try await send("Carica: [allegato]"); throw MailError("spedito senza firma") }
        catch let error as MailError { try check(error.localizedDescription != "spedito senza firma","segreto mancante: invio bloccato invece di spedire un link rifiutato") }
        let reopened = makeStore()
        try check(reopened.uploadAddress == "https://esempio.test/rac/" && reopened.uploadSigned,"impostazione riletta al riavvio")
        try reopened.saveUploadService(address:"",secret:"ignorato",writeSecret:{ kept.append($0) })
        try check(kept.last == "" && reopened.uploadAddress.isEmpty && !reopened.uploadSigned,"indirizzo vuoto: funzione disattivata e segreto rimosso")
        do { _ = try await reopened.uploadLink(); throw MailError("link senza pagina") }
        catch let error as MailError { try check(error.localizedDescription != "link senza pagina","senza pagina impostata nessun link da copiare") }
        print("OK · richiesta di file con [allegato], link firmato e impostazione della pagina")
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
        try check(try archiveRows(dir).first?.attachmentStatusKnown == false,"archivio indicizzato dalle intestazioni senza scaricare il corpo")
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
        let pop = Fixture((["+OK", "+OK", "+OK", "+OK", "1 uid", ".", "+OK"] + popHeader + ["+OK"]).map(Packet.line))
        try check(try POP(pop,user:"u",password:"p").list(limit:50).rows.first?.attachmentStatusKnown == false && !pop.commands.contains(where:{ $0.hasPrefix("RETR") }),"elenco POP non scarica il corpo per controllare gli allegati")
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

    @MainActor static func checkUnavailableArchive() async throws {
        let suite = "mailgeek.archive.recovery." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let fm = FileManager.default
        let root = directory.appendingPathComponent("ArchiveRecovery")
        let adjacent = root.appendingPathComponent("Save")
        let missing = root.appendingPathComponent("DiscoScollegato/Save")
        try fm.createDirectory(at:adjacent,withIntermediateDirectories:true)
        let bytes = Data("Subject: Archivio sintetico\r\n\r\nTesto".utf8)
        try bytes.write(to:adjacent.appendingPathComponent("locale.eml"))
        prefs.set(missing.path,forKey:"archive")
        prefs.set(true,forKey:"removedLastProfile")
        let shelf = DraftShelf(root:root.appendingPathComponent("Drafts"))
        func waitForScan(_ store: Store) async throws {
            let deadline = Date().addingTimeInterval(5)
            while store.scanning {
                guard Date() < deadline else { throw MailError("Timeout scansione archivio di test") }
                try await Task.sleep(nanoseconds:1_000_000)
            }
        }
        let store = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        try await waitForScan(store)
        try check(store.archiveProblem?.contains("disco esterno") == true && store.error == nil,"archivio assente con avviso recuperabile, senza errore modale")
        try check(store.root?.path == missing.path && prefs.string(forKey:"archive") == missing.path && store.archived.isEmpty,"percorso conservato senza sostituzione automatica con Save adiacente")
        let reopened = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        try await waitForScan(reopened)
        try check(reopened.root?.path == missing.path && reopened.archiveProblem != nil,"archivio mancante conservato dopo il riavvio")
        try fm.createDirectory(at:missing,withIntermediateDirectories:true)
        let original = missing.appendingPathComponent("lettera.eml")
        try bytes.write(to:original)
        store.refresh()
        try await waitForScan(store)
        try check(store.archiveProblem == nil && store.archived.count == 1 && store.status == "Archivio locale disponibile.","Riprova recupera archivio ricollegato e rimuove avviso")
        let previous = store.archived
        store.scan(root.appendingPathComponent("CartellaInesistente"))
        try await waitForScan(store)
        try check(store.error != nil && store.archiveProblem == nil && store.root?.path == missing.path && store.archived == previous && prefs.string(forKey:"archive") == missing.path,"nuova scelta fallita conserva archivio valido e impostazioni")
        store.error = nil
        store.scan(adjacent)
        try await waitForScan(store)
        try check(store.archiveProblem == nil && store.root?.path == adjacent.path && prefs.string(forKey:"archive") == adjacent.path && store.archived.first?.subject == "Archivio sintetico","nuovo archivio persistito solo dopo scansione riuscita")
        try check(try Data(contentsOf:original) == bytes,"vecchio archivio conservato dopo cambio esplicito")
        let invalid = root.appendingPathComponent("SaveFile")
        try bytes.write(to:invalid)
        prefs.set(invalid.path,forKey:"archive")
        let fileStore = Store(defaults:prefs,shelf:shelf,appDirectory:root)
        try await waitForScan(fileStore)
        try check(fileStore.archiveProblem != nil && fileStore.error == nil && prefs.string(forKey:"archive") == invalid.path,"percorso non cartella segnalato senza cancellarlo")
        try check(try Data(contentsOf:invalid) == bytes,"file al percorso non valido conservato")
        prefs.removeObject(forKey:"archive")
        let fresh = Store(defaults:prefs,shelf:shelf,appDirectory:root.appendingPathComponent("SenzaArchivio"))
        try check(fresh.root == nil && fresh.archiveProblem == nil && fresh.error == nil,"archivio facoltativo assente senza avviso")
        print("OK · archivio non disponibile, percorso conservato, ricollegamento e scelta esplicita")
    }

    @MainActor static func checkAccountFolders() async throws {
        let suite = "mailgeek.folders.test." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        var profile = Profile.newIMAP
        profile.popHost = "imap.example.test"; profile.popUser = "test@example.test"
        func listing(_ personal: String = "Progetti", inbox: Bool = false) -> Fixture {
            Fixture([.line("* PREAUTH pronto"),.line(#"* LIST () "/" INBOX"#),
                     .line(#"* LIST (\Sent) "/" Sent"#),
                     .line("* LIST () \"/\" \"" + personal + "\""),.line("M1 OK")] +
                    (inbox ? [.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 1]"),.line("M2 OK")] : []))
        }
        var sessions = [listing(inbox:true)]
        let store = Store(defaults:prefs,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            guard !sessions.isEmpty else { throw MailError("Server di test non disponibile") }
            return try IMAP(sessions.removeFirst(),user:"",password:"")
        })
        try store.saveProfiles([profile])
        store.select(.inbox(profile.id))
        store.select(.drafts)
        let deadline = Date().addingTimeInterval(5)
        while store.loadingMailboxes.contains(profile.id) {
            guard Date() < deadline else { throw MailError("Timeout caricamento cartelle") }
            try await Task.sleep(nanoseconds:1_000_000)
        }
        try check(store.mailboxes[profile.id]?.count == 3 && store.folder == .drafts && store.inbox.isEmpty,
                  "cartelle pubblicate anche dopo passaggio alle bozze, senza ripristinare la vecchia vista")
        let reopened = Store(defaults:prefs,shelf:testShelf,appDirectory:directory)
        try check(reopened.mailboxes[profile.id]?.count == 3 && reopened.expandedAccounts.contains(profile.id),
                  "cartelle e account aperti disponibili al riavvio senza accesso al server")
        await store.loadMailboxes(profile,force:true)
        try check(store.mailboxIssues[profile.id] != nil && store.mailboxes[profile.id]?.count == 3 && !store.loadingMailboxes.contains(profile.id),
                  "errore visibile, fine caricamento e conservazione dell'elenco precedente")
        sessions = [listing("Clienti")]
        await store.loadMailboxes(profile,force:true)
        try check(store.mailboxIssues[profile.id] == nil && store.mailboxes[profile.id]?.contains { $0.name == "Clienti" } == true && store.folder == .drafts,
                  "riprova aggiorna le cartelle senza cambiare selezione")
        profile.name = "Nuovo nome"
        try store.saveProfiles([profile])
        try check(store.mailboxes[profile.id]?.count == 3,"rinomina conserva cache dello stesso account")
        profile.popHost = "altro.example.test"
        try store.saveProfiles([profile])
        try check(store.mailboxes[profile.id] == nil,"cambio server invalida cache")
        let empty = Store(defaults:prefs,shelf:testShelf,appDirectory:directory)
        try check(empty.mailboxes.isEmpty,"cache invalidata anche su disco")
        sessions = [listing("Altro")]
        await store.loadSidebarMailboxes()
        try check(store.mailboxes[profile.id]?.contains { $0.name == "Altro" } == true,"caricamento dedicato all'avvio senza aprire Arrivo")
        try store.deleteProfile(profile.id,removeSecrets:{ _ in })
        try check(store.mailboxes.isEmpty && store.mailboxIssues.isEmpty,"rimozione account elimina solo la relativa cache")

        // Una risposta del vecchio server non deve ricomparire dopo la modifica del profilo.
        let entered = DispatchSemaphore(value:0), resume = DispatchSemaphore(value:0)
        let delayed = Store(defaults:prefs,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            entered.signal(); resume.wait()
            return try IMAP(listing("Vecchio"),user:"",password:"")
        })
        try delayed.saveProfiles([profile])
        let pending = Task { await delayed.loadMailboxes(profile) }
        let started = await Task.detached { waitForFixture(entered) }.value
        guard started else { resume.signal(); throw MailError("Timeout sessione ritardata") }
        var changed = profile; changed.popUser = "altro@example.test"
        try delayed.saveProfiles([changed]); resume.signal()
        await pending.value
        try check(delayed.mailboxes.isEmpty && delayed.loadingMailboxes.isEmpty,"risposta obsoleta scartata dopo cambio identita account")
        print("OK · cartelle account indipendenti dalla vista, cache, errore, riprova e risposte obsolete")
    }

    static func checkIdentityMigration() throws {
        let first = UUID(), second = UUID(), session = UUID(), noPassword = UUID()
        func encoded(_ records: [[String:Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject:records,options:.sortedKeys)
        }
        let source: [String:Any] = ["profiles":try encoded([
            ["id":first.uuidString,"name":"Originale"], ["id":second.uuidString,"name":"Secondo"],
            ["id":session.uuidString,"sessionPasswordsOnly":true], ["id":noPassword.uuidString,"hasStoredPasswords":false]
        ]), "signatures":try encoded([["id":first.uuidString,"text":"Firma"]]),
           "archive":"/example/Save", "contacts":"Contatti sintetici", "reader.sidebarWidth":238]
        let target: [String:Any] = ["profiles":try encoded([["id":first.uuidString,"name":"Aggiornato"]]),"reader.sidebarWidth":300]
        let plan = try MigrationPlan(source:source,destination:target)
        let profiles = try JSONSerialization.jsonObject(with:plan.settings["profiles"] as! Data) as! [[String:Any]]
        try check(profiles.count == 4 && profiles[0]["name"] as? String == "Aggiornato","migrazione preserva identita, record mancanti e modifiche recenti")
        try check(plan.settings["archive"] as? String == "/example/Save" && plan.settings["contacts"] as? String == "Contatti sintetici" && plan.settings["reader.sidebarWidth"] as? Int == 300,"percorso archivio e contatti copiati, preferenze recenti preservate")
        try check(Set(plan.accounts) == [first,second],"password di sessione e profili senza credenziali esclusi dal trasferimento")
        let changedEndpoint = try MigrationPlan(source:source,destination:["profiles":try encoded([["id":first.uuidString,"popHost":"altro.example.test"]])])
        try check(Set(changedEndpoint.accounts) == [second] && changedEndpoint.credentialsToReview == 1,"vecchie password mai assegnate a un server modificato")
        let bytes = try encoded([[:]]) // Un dato non segreto, usato solo per verificare la validazione.
        let secret = Data(#"{"pop":"synthetic-pop","smtp":"synthetic-smtp"}"#.utf8)
        var saved = [first:secret], reads = [UUID]()
        let copied = try plan.transferPasswords(existing:{ saved[$0] != nil },read:{ id in reads.append(id); return secret },insert:{ saved[$0] = $1 })
        try check(copied == 1 && reads == [second] && saved[second] == secret,"copie credenziali senza sovrascrivere voci gia presenti")
        let again = try plan.transferPasswords(existing:{ saved[$0] != nil },read:{ _ in throw MailError("Lettura inattesa") },insert:{ _,_ in throw MailError("Scrittura inattesa") })
        try check(again == 0,"migrazione ripetibile senza rileggere i vecchi segreti")
        do {
            _ = try plan.transferPasswords(existing:{ _ in false },read:{ _ in throw MailError("Consenso negato") },insert:{ _,_ in throw MailError("Scrittura inattesa") })
            throw MailError("Errore ignorato")
        } catch { try check(error.localizedDescription == "Consenso negato","rifiuto Portachiavi interrompe il trasferimento") }
        do {
            _ = try plan.transferPasswords(existing:{ _ in false },read:{ _ in bytes },insert:{ _,_ in throw MailError("Scrittura inattesa") })
            throw MailError("Formato ignorato")
        } catch { try check(error is MigrationIssue,"credenziali malformate non copiate") }
        do {
            _ = try MigrationPlan(source:["profiles":Data("corrotto".utf8)],destination:[:])
            throw MailError("Preferenze corrotte accettate")
        } catch { try check(!(error is MailError),"preferenze corrotte rifiutate") }
        try check(Secrets.query(first)[kSecAttrService as String] as? String == "local.gm.MailGeek","app usa soltanto il servizio MailGeek")
        let repeated = try MigrationPlan(source:source,destination:plan.settings)
        let repeatedProfiles = try JSONSerialization.jsonObject(with:repeated.settings["profiles"] as! Data) as! [[String:Any]]
        try check(repeatedProfiles.count == 4 && repeatedProfiles[0]["name"] as? String == "Aggiornato","riavvio migrazione senza duplicazioni dei profili")
        let completed = try MigrationPlan(source:source,destination:[MigrationPlan.completionKey:true,"profiles":try encoded([])])
        try check(completed.accounts.isEmpty && (try JSONSerialization.jsonObject(with:completed.settings["profiles"] as! Data) as! [[String:Any]]).isEmpty,"migrazione completata non ripristina account eliminati successivamente")
        print("OK · nuova identita MailGeek e migrazione esterna senza sovrascrivere password o dati")
    }

    @MainActor static func checkSpam() async throws {
        var p = Profile.newIMAP
        p.popHost = "imap.example.test"; p.popUser = "me"; p.name = "Spam test"
        let block = SpamRule(profile:p,sender:"bad@example.test",scope:.domain,blocked:true)
        let allow = SpamRule(profile:p,sender:"good@example.test",scope:.sender,blocked:false)
        try check(SpamRule.decision("Bad <bad@example.test>",profile:p,rules:[block,allow]) == true,"dominio bloccato")
        try check(SpamRule.decision("Good <GOOD@example.test>",profile:p,rules:[block,allow]) == false,"eccezione del mittente")
        for from in ["bad@otherexample.test","bad@sub.example.test","bad@example.test.evil","bad@example.test, good@example.test"] {
            try check(SpamRule.decision(from,profile:p,rules:[block,allow]) == nil,"nessun blocco per sottostringhe o mittenti ambigui")
        }
        var changed = p; changed.popHost = "other.example.test"
        try check(SpamRule.decision("bad@example.test",profile:changed,rules:[block]) == nil,"regole isolate dal server originale")
        let subject = "***SPAM***  Verifica l’indirizzo"
        try check(SpamRule.cleanSubject(subject) == "Verifica l’indirizzo","rimozione prefisso completo")
        try check(SpamRule.cleanSubject("Re: ***SPAM*** testo") == "Re: ***SPAM*** testo","solo prefisso iniziale")
        func selection(_ validity: Int) -> [Packet] {
            [.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY \(validity)]"),
             .line(#"* OK [PERMANENTFLAGS (\Seen \*)]"#)]
        }
        func operation(_ validity: Int, _ uid: Int, _ newValidity: Int, _ newUID: Int) -> Fixture {
            Fixture([.line("* PREAUTH ready")] + selection(validity) + [
                .line("M1 OK"),.line("M2 OK"),.line("M3 OK")
            ] + selection(validity) + [.line("M4 OK"),.line("* CAPABILITY IMAP4rev1 MOVE"),.line("M5 OK"),
                .line("M6 OK [COPYUID \(newValidity) \(uid) \(newUID)]")])
        }
        let spam = operation(72,97,73,5), ham = operation(73,5,72,100)
        var wires = [spam,ham]
        let suite = "mailgeek.spam." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        try store.saveProfiles([p])
        store.mailboxes[p.id] = [IMAPFolder(name:"INBOX"),IMAPFolder(name:"Junk",specialUse:.junk)]
        let raw = Data("From: Bad <bad@example.test>\r\nSubject: \(subject)\r\n\r\nTest".utf8)
        store.folder = .inbox(p.id); store.inbox = [Row("72/97",Letter(raw))]
        store.selected = "72/97"; store.raw = raw; store.total = 1
        store.classifySpam(true,scope:.domain)
        for _ in 0..<500 where store.moving { try await Task.sleep(nanoseconds:10_000_000) }
        try check(!store.moving && store.error == nil && store.inbox.isEmpty && store.spamRules.count == 1,"spostamento e regola dopo successo")
        try check(spam.commands.contains("M2 UID STORE 97 -FLAGS.SILENT ($NotJunk)") && spam.commands.contains("M3 UID STORE 97 +FLAGS.SILENT ($Junk)"),"segnalazione spam esclusiva")
        store.folder = .mailbox(p.id,"Junk"); store.inbox = [Row("73/5",Letter(raw))]
        store.selected = "73/5"; store.raw = raw; store.total = 1
        store.classifySpam(false)
        for _ in 0..<500 where store.moving { try await Task.sleep(nanoseconds:10_000_000) }
        try check(!store.moving && store.error == nil && store.spamRules.count == 2 && store.inbox.isEmpty,"ripristino e eccezione sul dominio")
        try check(ham.commands.contains("M3 UID STORE 5 +FLAGS.SILENT ($NotJunk)") && ham.commands.contains("M6 UID MOVE 5 \"INBOX\""),"non spam comunicato e spostato in Arrivo")
        let reopened = Store(defaults:defaults,shelf:testShelf,appDirectory:directory)
        try check(reopened.spamRules.count == 2 && reopened.subject(subject,from:"bad@example.test",profile:p) == "Verifica l’indirizzo","persistenza e oggetto corretto dopo riavvio")
        let unsupported = Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M1 OK")])
        try check(try !IMAP(unsupported,user:"",password:"").classifySpam("72/97",folder:"INBOX",spam:true),"server senza keyword rilevato")
        try check(unsupported.commands.count == 1,"nessun STORE senza supporto persistente")
        let stale = Fixture([.line("* PREAUTH ready")] + selection(74) + [.line("M1 OK")])
        do {
            _ = try IMAP(stale,user:"",password:"").classifySpam("72/97",folder:"INBOX",spam:true)
            throw MailError("UID obsoleto accettato")
        } catch { try check(stale.commands.count == 1 && error.localizedDescription.contains("cartella è cambiata"),"classificazione protetta da UIDVALIDITY") }
        // A subsequent refresh must filter matches outside the currently visible page.
        defaults.set(try JSONEncoder().encode([block,allow]),forKey:"spamRules")
        let header = Data("From: Bad <bad@example.test>\r\nSubject: filtered\r\n\r\n".utf8)
        let filtering = Fixture([.line("* PREAUTH ready"),
            .line(#"* LIST (\Junk) "/" "Junk""#),.line("M1 OK")
        ] + selection(72) + [.line("M2 OK"),.line("* SEARCH 97"),.line("M3 OK"),
            .line("* 1 FETCH (UID 97 FLAGS () BODY[HEADER.FIELDS (DATE FROM TO SUBJECT)] {\(header.count)}"),
            .bytes(header),.line(")"),.line("M4 OK")
        ] + selection(72) + [.line("M5 OK"),.line("M6 OK"),.line("M7 OK")
        ] + selection(72) + [.line("M8 OK"),.line("* CAPABILITY IMAP4rev1 MOVE"),.line("M9 OK"),.line("M10 OK [COPYUID 73 97 6]"),
            .line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M11 OK")])
        let page = Fixture([.line("* PREAUTH ready"),.line(#"* LIST (\Junk) "/" "Junk""#),.line("M1 OK"),
            .line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 72]"),.line("M2 OK"),
            .line("* 1 FETCH (UID 97 FLAGS () BODY[HEADER.FIELDS (DATE FROM TO SUBJECT)] {\(header.count)}"),
            .bytes(header),.line(")"),.line("M3 OK")])
        var filterSessions = [page,filtering]
        let refresh = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(filterSessions.removeFirst(),user:"",password:"")
        })
        refresh.folder = .inbox(p.id); refresh.refresh()
        for _ in 0..<500 where refresh.busy || !refresh.filteringSpam.isEmpty { try await Task.sleep(nanoseconds:10_000_000) }
        try check(!refresh.busy && refresh.error == nil && refresh.total == 0,"regole applicate al successivo aggiornamento")
        try check(filtering.commands.contains("M10 UID MOVE 97 \"Junk\""),"risultato della ricerca spostato nello spam")
        let rejected = Fixture([.line("* PREAUTH ready")] + selection(72) + [.line("M1 OK"),.line("M2 NO permission denied")])
        let failed = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(rejected,user:"",password:"")
        })
        failed.mailboxes[p.id] = store.mailboxes[p.id]
        failed.folder = .inbox(p.id); failed.inbox = [Row("72/97",Letter(raw))]
        failed.selected = "72/97"; failed.raw = raw
        let before = defaults.data(forKey:"spamRules")
        failed.classifySpam(true)
        for _ in 0..<500 where failed.moving { try await Task.sleep(nanoseconds:10_000_000) }
        try check(failed.error != nil && failed.inbox.count == 1 && defaults.data(forKey:"spamRules") == before,"fallimento senza salvare regole o nascondere messaggi")
        print("OK · spam per mittente/dominio, eccezioni, keyword IMAP, ripristino, oggetto e persistenza")
    }
    @MainActor static func checkReadOnOpen() async throws {
        let suite = "mailgeek.read-on-open." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP
        p.popHost = "imap.example.test"; p.popUser = "reader"
        let raw = Data("From: sender@example.test\r\nSubject: Lettura\r\n\r\nMessaggio di prova".utf8)
        let selection: [Packet] = [.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 72]")]
        for mode in ["inbox","mailbox","search","alreadySeen","markRejected","readRejected"] {
            var packets: [Packet] = [.line("* PREAUTH ready")] + selection + [.line("M1 OK")]
            if mode == "readRejected" { packets += [.line("M2 NO missing message")] }
            else {
                packets += [.line("* 1 FETCH (UID 97 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M2 OK")]
                if mode != "alreadySeen" {
                    packets += selection + [.line("M3 OK"),.line(mode == "markRejected" ? "M4 NO read only" : "M4 OK")]
                }
            }
            let channel = Fixture(packets)
            let refreshChannel = Fixture([.line("* PREAUTH ready"),.line("M1 OK")] + selection + [.line("M2 OK"),
                .line("* 1 FETCH (UID 97 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT FROM)] {\(raw.count)}"),
                .bytes(raw),.line(")"),.line("M3 OK")])
            var channels = [channel,refreshChannel]
            let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
                guard !channels.isEmpty else { throw MailError("Connessione imprevista") }
                return try IMAP(channels.removeFirst(),user:"",password:"")
            })
            store.profiles = [p]
            let mailbox = mode == "mailbox" || mode == "search" ? "Archivio" : "INBOX"
            if mode == "search" { store.folder = .globalSearch }
            else { store.folder = mailbox == "INBOX" ? .inbox(p.id) : .mailbox(p.id,mailbox) }
            var row = Row("72/97",Letter(raw)); row.unread = mode != "alreadySeen"
            if mode == "search" { row.origin = RemoteMailbox(account:p.id,name:mailbox) }
            store.inbox = [row]; store.selected = row.id
            store.read(row.id)
            let deadline = Date().addingTimeInterval(5)
            while store.raw == nil && store.error == nil && Date() < deadline {
                try await Task.sleep(nanoseconds:1_000_000)
            }
            while store.markingRead && Date() < deadline { try await Task.sleep(nanoseconds:1_000_000) }
            let stores = channel.commands.filter { $0.contains("UID STORE") }
            if mode == "readRejected" {
                try check(store.raw == nil && store.selectedRow?.unread == true && store.error != nil && stores.isEmpty,"lettura fallita non segna il messaggio come letto")
            } else if mode == "markRejected" {
                try check(store.raw == raw && store.selectedRow?.unread == true && store.error?.contains("Messaggio aperto") == true,"corpo disponibile e pallino conservato se il server rifiuta Seen")
            } else {
                try check(store.raw == raw && store.selectedRow?.unread == false && store.error == nil,"pallino rimosso dopo apertura: " + mode)
                if mode == "alreadySeen" { try check(stores.isEmpty,"nessuna scrittura per un messaggio già letto") }
                else {
                    try check(stores == ["M4 UID STORE 97 +FLAGS.SILENT (\\Seen)"] && channel.commands.contains("M3 SELECT \"" + mailbox + "\""),"Seen sulla cartella di provenienza: " + mode)
                }
                if mode == "inbox" {
                    store.refresh()
                    while store.busy && Date() < deadline { try await Task.sleep(nanoseconds:1_000_000) }
                    try check(!store.busy && store.error == nil && store.selectedRow?.unread == false,"stato letto mantenuto dopo Aggiorna")
                }
            }
        }
        print("OK · apertura segna letto in Arrivo, cartelle, ricerca e arrivo unificato; aggiornamento e rifiuti server")
    }
    @MainActor static func checkSelectionAfterDelete() async throws {
        let suite = "mailgeek.delete-selection." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP
        p.popHost = "imap.example.test"; p.popUser = "reader"
        let detail = Data("Subject: Prima della cancellazione\r\n\r\nCorpo".utf8)
        func row(_ n: Int, keep: Bool = true) -> Row {
            var r = Row("5/\(n)",Letter(Data("Subject: \(keep ? "visibile" : "nascosta") \(n)\r\n\r\n".utf8)))
            r.unread = false
            return r
        }
        for mode in ["middle","last","only","filtered","changed","failed","delete","unified"] {
            let removed = mode == "last" ? 3 : 2
            let selection: [Packet] = [.line("* PREAUTH ready"),.line("* 3 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
                .line("* CAPABILITY MOVE UIDPLUS"),.line("M2 OK")]
            let channel: Fixture
            if mode == "delete" { channel = Fixture(selection + [.line("M3 OK"),.line("M4 OK")]) }
            else { channel = Fixture(selection + [.line(mode == "failed" ? "M3 NO cannot move" : "M3 OK [COPYUID 8 \(removed) 20]")]) }
            let first = Data("Subject: visibile 1\r\n\r\n".utf8), third = Data("Subject: visibile 3\r\n\r\n".utf8)
            let reload = Fixture([.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
                .line("* 1 FETCH (UID 1 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(first.count)}"),.bytes(first),.line(")"),
                .line("* 2 FETCH (UID 3 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(third.count)}"),.bytes(third),.line(")"),.line("M2 OK")])
            var channels = [channel,reload]
            let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
                guard !channels.isEmpty else { throw MailError("Connessione imprevista") }
                return try IMAP(channels.removeFirst(),user:"",password:"")
            })
            store.profiles = [p]; store.folder = .inbox(p.id)
            store.mailboxes[p.id] = [IMAPFolder(name:"Trash",specialUse:.trash)]
            store.inbox = mode == "only" ? [row(2)] : [row(1),row(2),row(3)]
            if mode == "filtered" { store.inbox = [row(1),row(2),row(3,keep:false),row(4)]; store.search = "visibile" }
            if mode == "delete" { store.folder = .mailbox(p.id,"Trash") }
            if mode == "unified" {
                store.folder = .unified
                store.inbox = store.inbox.map { original in
                    var r = original; r.origin = RemoteMailbox(account:p.id,name:"INBOX"); return r
                }
            }
            let originalID = store.inbox.first { $0.messageKey == "5/\(removed)" }!.id
            store.selected = originalID; store.raw = detail; store.total = store.inbox.count
            let changedID = store.inbox.first!.id
            if mode == "delete" { store.deleteRemote() } else { store.move(to:"Trash") }
            if mode == "changed" { store.selected = changedID; store.raw = detail }
            let deadline = Date().addingTimeInterval(5)
            while (store.moving || store.busy || store.collecting) && Date() < deadline {
                try await Task.sleep(nanoseconds:1_000_000)
            }
            try check(!store.moving && !store.busy && !store.collecting,"operazione completata: " + mode)
            if mode == "failed" {
                try check(store.error != nil && store.selected == originalID && store.raw == detail && store.inbox.count == 3,"errore conserva messaggio, selezione e anteprima")
            } else if mode == "changed" {
                try check(store.error == nil && store.selected == changedID && store.raw == detail,"selezione cambiata durante lo spostamento conservata")
            } else if mode == "only" {
                try check(store.error == nil && store.selected == nil && store.raw == nil && store.inbox.isEmpty,"lista vuota senza selezione o vecchia anteprima")
            } else {
                let expected = mode == "last" ? "5/2" : mode == "filtered" ? "5/4" : "5/3"
                try check(store.error == nil && store.selectedKey == expected && store.raw == nil && !store.inbox.contains(where:{ $0.id == originalID }),"vicino corretto dopo eliminazione: " + mode)
            }
        }
        print("OK · selezione successiva dopo Cestino/eliminazione, ultima riga, filtri, arrivo unificato e operazioni fallite")
    }
    @MainActor static func checkMessageBatch() async throws {
        let suite = "mailgeek.batch." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var a = Profile.newIMAP, b = Profile.newIMAP
        a.popHost = "a.example.test"; a.popUser = "a"
        b.popHost = "b.example.test"; b.popUser = "b"
        let select: [Packet] = [.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 7]"),.line("M1 OK")]
        let markA = Fixture(select + [.line("M2 OK")]), markB = Fixture(select + [.line("M2 OK")])
        let capabilities: [Packet] = [.line("* CAPABILITY MOVE UIDPLUS"),.line("M2 OK")]
        let moveA = Fixture(select + capabilities + [.line("M3 OK [COPYUID 9 2 50]")])
        let moveB = Fixture(select + capabilities + [.line("M3 NO Cartella non disponibile")])
        var sessions = [a.id: [markA,moveA], b.id: [markB,moveB]]
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ profile,_ in
            guard var fixtures = sessions[profile.id], !fixtures.isEmpty else { throw MailError("Connessione imprevista") }
            let fixture = fixtures.removeFirst()
            sessions[profile.id] = fixtures
            return try IMAP(fixture,user:"",password:"")
        })
        func row(_ profile: Profile, _ key: String, _ subject: String) -> Row {
            var row = Row(key,Letter(Data("Subject: \(subject)\r\n\r\n".utf8)))
            row.origin = RemoteMailbox(account: profile.id, name: "INBOX")
            row.unread = true
            return row
        }
        let first = row(a,"7/2","Prima"), second = row(b,"7/2","Seconda"), third = row(a,"7/1","Fuori selezione")
        store.profiles = [a,b]; store.folder = .unified
        store.mailboxes = [a.id: [IMAPFolder(name:"Trash A",specialUse:.trash)], b.id:[IMAPFolder(name:"Trash B",specialUse:.trash)]]
        store.inbox = [first,second,third]; store.total = 3
        store.selected = first.id; store.raw = Data("Anteprima".utf8)
        store.setListSelection([first.id,second.id])
        try check(store.selected == nil && store.raw == nil && store.batchDestinations.isEmpty,"selezione tra account distinti senza anteprima singola o destinazione condivisa")
        guard let mark = store.messageBatch(.mark(seen: true)) else { throw MailError("Marcatura multipla indisponibile") }
        store.runMessageBatch(mark)
        try await eventually { !store.moving }
        try check(store.inbox.map(\.unread) == [false,false,true] && store.listSelection == [first.id,second.id],"stato letto confermato per entrambi i messaggi con lo stesso UID su account distinti")
        guard let trash = store.messageBatch(.trash) else { throw MailError("Cestino multiplo indisponibile") }
        try check(!trash.requiresConfirmation,"spostamento reversibile distinto dal caso di eliminazione definitiva")
        store.runMessageBatch(trash)
        try await eventually { !store.moving }
        try check(moveA.commands.contains(where: { $0.contains("UID MOVE 2 \"Trash A\"") }) &&
                  moveB.commands.contains(where: { $0.contains("UID MOVE 2 \"Trash B\"") }),"ogni messaggio usa il Cestino del proprio account")
        try check(store.inbox.map(\.id) == [second.id,third.id] && store.selected == second.id &&
                  store.error?.contains("1 di 2") == true,"lo spostamento parziale conserva il messaggio rifiutato e il suo contesto")
        print("OK · selezione multipla, conferme IMAP tra account, destinazioni e risultato parziale")
    }
    static func checkMissingAttachment() throws {
        var draft = Draft()
        draft.body = "Trovi in Allegato la ricevuta."
        try check(draft.likelyMissingAttachment,"avviso per il testo appena scritto")
        draft.attachments = [DraftAttachment(name: "Ricevuta.pdf", type: "application/pdf")]
        try check(!draft.likelyMissingAttachment,"nessun avviso se il documento è allegato")
        draft.attachments = []
        draft.body = "Non allego documenti. Grazie."
        draft.quote = "Il documento è in allegato."
        draft.signature = "Non stampare gli allegati."
        try check(!draft.likelyMissingAttachment,"citazioni, firma e indicazione negativa escluse")
        draft.subject = "In allegato la conferma"
        try check(draft.likelyMissingAttachment,"riconoscimento anche nell’oggetto")
        draft.submitted = true
        try check(!draft.likelyMissingAttachment,"nessun avviso per completare la copia di un invio già effettuato")
        print("OK · avviso allegato mancante nel testo o nell’oggetto, con esclusioni")
    }
    @MainActor static func checkOperationIsolation() async throws {
        let suite = "mailgeek.operations." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        let selection: [Packet] = [.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]")]
        let raw = Data("From: sender@example.test\r\nSubject: primo\r\n\r\nCorpo primo".utf8)
        let other = Data("From: sender@example.test\r\nSubject: secondo\r\n\r\nCorpo secondo".utf8)
        func reader(_ uid: Int, mark: Bool = false, data: Data? = nil) -> Fixture {
            let data = data ?? raw
            var packets: [Packet] = [.line("* PREAUTH ready")] + selection + [.line("M1 OK"),
                .line("* 1 FETCH (UID \(uid) BODY[] {\(data.count)}"),.bytes(data),.line(")"),.line("M2 OK")]
            if mark { packets += selection + [.line("M3 OK"),.line("M4 OK")] }
            return Fixture(packets)
        }
        func row(_ n: Int, unread: Bool = false) -> Row {
            var r = Row("5/\(n)",Letter(raw)); r.unread = unread; return r
        }
        let head = Data("Subject: Nuova dal server\r\n\r\n".utf8)
        let list = Fixture([.line("* PREAUTH ready"),.line("M1 OK")] + selection + [.line("M2 OK"),
            .line("* 2 FETCH (UID 2 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(head.count)}"),.bytes(head),.line(")"),.line("M3 OK")])
        let listGate = FixtureGate(list,trigger:" FETCH ")
        var wires: [LiteralWire] = [listGate,reader(1)]
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        store.profiles = [p]; store.folder = .inbox(p.id); store.inbox = [row(1)]; store.selected = "5/1"
        store.refresh()
        try await listGate.waitUntilEntered()
        store.read("5/1")
        try await eventually { store.raw == raw }
        try check(store.busy,"la lettura non spegne il caricamento della lista")
        listGate.resume.signal()
        try await eventually { !store.busy }
        try check(store.inbox.map(\.messageKey) == ["5/2"] && store.error == nil,"lettura concorrente non scarta la lista aggiornata")

        let deletion = Fixture([.line("* PREAUTH ready")] + selection + [.line("M1 OK"),.line("* CAPABILITY UIDPLUS"),.line("M2 OK"),.line("M3 OK"),.line("M4 OK")])
        let deleteGate = FixtureGate(deletion,trigger:"UID EXPUNGE")
        wires = [deleteGate,reader(2,data:other)]
        let deleting = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        deleting.profiles = [p]; deleting.folder = .mailbox(p.id,"Trash")
        deleting.mailboxes[p.id] = [IMAPFolder(name:"Trash",specialUse:.trash)]
        deleting.inbox = [row(1),row(2)]; deleting.selected = "5/1"; deleting.total = 2
        deleting.deleteRemote()
        try await deleteGate.waitUntilEntered()
        deleting.selected = "5/2"; deleting.read("5/2")
        try await eventually { deleting.raw == other }
        deleteGate.resume.signal()
        try await eventually { !deleting.busy }
        try check(deleting.inbox.map(\.messageKey) == ["5/2"] && deleting.selected == "5/2" && deleting.raw == other && deleting.error == nil,
                  "eliminazione confermata applicata senza perdere la nuova selezione")

        let changedGate = FixtureGate(Fixture(deletion.packets),trigger:"UID EXPUNGE")
        let changedView = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(changedGate,user:"",password:"")
        })
        changedView.profiles = [p]; changedView.folder = .mailbox(p.id,"Trash")
        changedView.mailboxes[p.id] = [IMAPFolder(name:"Trash",specialUse:.trash)]
        changedView.inbox = [row(1)]; changedView.selected = "5/1"
        changedView.deleteRemote(); try await changedGate.waitUntilEntered()
        changedView.select(.globalSearch)
        var deletedHit = row(1); deletedHit.origin = RemoteMailbox(account:p.id,name:"Trash")
        var sameUID = row(1); sameUID.origin = RemoteMailbox(account:p.id,name:"INBOX")
        changedView.inbox = [deletedHit,sameUID]; changedView.selected = sameUID.id; changedView.raw = other
        changedGate.resume.signal()
        try await eventually { !changedView.busy }
        try check(changedView.inbox.map(\.id) == [sameUID.id] && changedView.selected == sameUID.id && changedView.raw == other,
                  "ricevuta applicata anche nella nuova vista, con UID distinto per cartella")

        let seenGate = FixtureGate(reader(1,mark:true),trigger:"UID STORE")
        wires = [seenGate,reader(2,data:other)]
        let opening = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        opening.profiles = [p]; opening.folder = .inbox(p.id)
        opening.inbox = [row(1,unread:true),row(2)]; opening.selected = "5/1"
        opening.read("5/1")
        try await seenGate.waitUntilEntered()
        try check(opening.raw == raw && !opening.busy && opening.markingRead && opening.inbox[0].unread == true,
                  "corpo visibile prima della conferma Seen, senza fingere il successo")
        opening.selected = "5/2"; opening.read("5/2")
        try await eventually { opening.raw == other }
        seenGate.resume.signal()
        try await eventually { !opening.markingRead }
        try check(opening.inbox[0].unread == false && opening.raw == other && opening.selected == "5/2" && opening.error == nil,
                  "conferma Seen indipendente dalla nuova email selezionata")

        let obsolete = FixtureGate(reader(1),trigger:"UID FETCH")
        wires = [obsolete,reader(2,data:other)]
        let changing = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        changing.profiles = [p]; changing.folder = .inbox(p.id)
        changing.inbox = [row(1),row(2)]; changing.selected = "5/1"
        changing.read("5/1")
        try await obsolete.waitUntilEntered()
        changing.selected = "5/2"; changing.read("5/2")
        try await eventually { changing.raw == other && !changing.busy }
        try check(changing.selected == "5/2" && changing.error == nil && obsolete.cancelled,
                  "cambio selezione annulla la lettura obsoleta senza errori o anteprime tardive")
        print("OK · lista, lettura e cancellazione indipendenti; corpo immediato, Seen in sottofondo e selezione rapida")
    }

    @MainActor static func checkIndependentSpam() async throws {
        let suite = "mailgeek.background-spam." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        defaults.set(try JSONEncoder().encode([SpamRule(profile:p,sender:"bad@example.test",scope:.domain,blocked:true)]),forKey:"spamRules")
        defaults.set(try JSONEncoder().encode([p]),forKey:"profiles")
        let raw = Data("From: good@other.test\r\nSubject: disponibile\r\n\r\nCorpo".utf8)
        func page(discover: Bool = false) -> Fixture {
            var response: [Packet] = [.line("* PREAUTH ready")]
            if discover { response.append(.line("M1 OK")) }
            let tag = discover ? 2 : 1
            return Fixture(response + [.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M\(tag) OK"),
                .line("* 1 FETCH (UID 1 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT FROM)] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M\(tag+1) OK")])
        }
        let missing = Fixture([.line("* PREAUTH ready"),.line("M1 OK")])
        var wires: [LiteralWire] = [page(discover:true),missing,page()]
        var connections = 0
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            connections += 1
            guard !wires.isEmpty else { throw MailError("Connessione antispam ripetuta") }
            return try IMAP(wires.removeFirst(),user:"",password:"")
        })
        store.folder = .inbox(p.id); store.refresh()
        try await eventually { !store.busy && store.filteringSpam.isEmpty }
        try check(store.inbox.count == 1 && store.error == nil && store.spamIssues[p.id]?.contains("cartella Spam") == true,
                  "errore antispam separato dalla posta consultabile")
        store.refresh()
        try await eventually { !store.busy && store.filteringSpam.isEmpty }
        try check(connections == 3 && store.inbox.count == 1,"nessuna scansione antispam ripetuta entro un minuto")
        wires = [Fixture([.line("* PREAUTH ready"),.line(#"* LIST (\Junk) "/" "Junk""#),.line("M1 OK"),
            .line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M2 OK")])]
        store.retrySpamFilters()
        try await eventually { store.filteringSpam.isEmpty }
        try check(store.spamIssues.isEmpty && store.error == nil && connections == 4,"riprova manuale indipendente dal limite temporale")

        wires = [page()]
        let archive = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            guard !wires.isEmpty else { throw MailError("Filtro avviato da Archivio") }
            return try IMAP(wires.removeFirst(),user:"",password:"")
        })
        archive.folder = .mailbox(p.id,"Archivio"); archive.refresh()
        try await eventually { !archive.busy }
        try check(archive.inbox.count == 1 && archive.error == nil && archive.filteringSpam.isEmpty && archive.spamIssues.isEmpty,
                  "Archivio non dipende dal filtro o dalla presenza di Spam")

        let slow = FixtureGate(Fixture([.line("* PREAUTH ready"),.line(#"* LIST (\Junk) "/" "Junk""#),.line("M1 OK"),
            .line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M2 OK"),.line("* SEARCH"),.line("M3 OK")]),trigger:"UID SEARCH")
        let reader = Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
            .line("* 1 FETCH (UID 1 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M2 OK")])
        wires = [page(),slow,reader]
        let responsive = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        responsive.folder = .inbox(p.id); responsive.refresh()
        try await slow.waitUntilEntered()
        try check(responsive.inbox.count == 1 && !responsive.busy,"lista disponibile con antispam ancora in corso")
        responsive.selected = "5/1"; responsive.read("5/1")
        try await eventually { responsive.raw == raw }
        try check(!responsive.filteringSpam.isEmpty && responsive.error == nil,"lettura non attende la scansione antispam")
        slow.resume.signal()
        try await eventually { responsive.filteringSpam.isEmpty }
        try check(responsive.spamIssues.isEmpty,"scansione lenta completata senza errori di caricamento")
        try store.deleteProfile(p.id,removeSecrets:{ _ in })
        try check(store.spamIssues.isEmpty && store.filteringSpam.isEmpty,"rimozione account elimina anche lo stato del filtro")
        print("OK · antispam indipendente, errori separati, limite scansioni, riprova e lettura durante il filtro")
    }

    @MainActor static func checkCancellationAndDeadlines() async throws {
        let suite = "mailgeek.cancellation." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let channel = FixtureGate(Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK")]),trigger:"EXAMINE")
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(channel,user:"",password:"")
        })
        let task = Task { try await store.withIMAP(Profile.newIMAP) { try $0.list("INBOX",limit:50) } }
        try await channel.waitUntilEntered()
        task.cancel()
        do { _ = try await task.value; throw MailError("Task annullato completato") }
        catch { try check(error is CancellationError,"annullamento propagato al chiamante") }
        try check(channel.cancelled && !channel.base.commands.contains(where:{ $0.contains(" FETCH ") }),"nessun FETCH dopo annullamento")

        let operation = MailOperation(timeout:10), entered = DispatchSemaphore(value:0)
        let wait = Task.detached { () -> Bool in
            entered.signal()
            do { try operation.wait(DispatchSemaphore(value:0)); return false }
            catch { return error is CancellationError }
        }
        let started = await Task.detached { waitForFixture(entered) }.value
        try check(started,"attesa di rete simulata iniziata")
        let before = Date(); operation.cancel()
        let stopped = await wait.value
        try check(stopped && Date().timeIntervalSince(before) < 1,"annullamento sveglia l’attesa senza aspettare 25 secondi")
        let late = DispatchSemaphore(value:0)
        operation.onCancel { late.signal() }
        try check(late.wait(timeout:.now()) == .success,"connessione registrata dopo annullamento chiusa immediatamente")

        let deadline = MailOperation(timeout:0.08)
        let expired = await Task.detached { () -> Bool in
            do {
                let progress = DispatchSemaphore(value:0)
                for _ in 0..<100 {
                    // Continuous progress must not reset the total operation deadline.
                    progress.signal()
                    try deadline.wait(progress,idleTimeout:1)
                    try await Task.sleep(nanoseconds:10_000_000)
                }
                return false
            } catch { return error.localizedDescription.contains("Tempo massimo") }
        }.value
        try check(expired,"scadenza totale anche con risposte continue")
        print("OK · annullamento chiude il trasporto, interrompe i comandi e sveglia le attese; scadenza totale")
    }
    @MainActor static func checkLateSnapshots() async throws {
        let suite = "mailgeek.late-snapshots." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        let raw = Data("From: sender@example.test\r\nSubject: primo\r\n\r\nPrimo".utf8)
        let head = Data("Subject: nuovo\r\n\r\n".utf8)
        let selected: [Packet] = [.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]")]
        func page(_ both: Bool, discover: Bool = false) -> Fixture {
            var packets: [Packet] = [.line("* PREAUTH ready")]
            if discover { packets += [.line(#"* LIST (\Trash) "/" "Trash""#),.line("M1 OK")] }
            let tag = discover ? 2 : 1
            packets += selected + [.line("M\(tag) OK")]
            if both {
                packets += [.line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(raw.count)}"),.bytes(raw),.line(")")]
            }
            packets += [.line("* 2 FETCH (UID 2 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(head.count)}"),.bytes(head),.line(")"),.line("M\(tag+1) OK")]
            return Fixture(packets)
        }
        let oldList = FixtureGate(page(true,discover:true),trigger:" FETCH ")
        let reading = Fixture([.line("* PREAUTH ready")] + selected + [.line("M1 OK"),
            .line("* 1 FETCH (UID 1 BODY[] {\(raw.count)}"),.bytes(raw),.line(")"),.line("M2 OK")
        ] + selected + [.line("M3 OK"),.line("M4 OK")])
        var wires: [LiteralWire] = [oldList,reading]
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        store.profiles = [p]; store.folder = .inbox(p.id)
        var row = Row("5/1",Letter(raw)); row.unread = true
        store.inbox = [row]; store.selected = row.id
        store.refresh(); try await oldList.waitUntilEntered()
        store.read(row.id)
        try await eventually { store.raw == raw && !store.markingRead }
        try check(store.selectedRow?.unread == false,"Seen confermato prima della vecchia lista")
        oldList.resume.signal()
        try await eventually { !store.busy }
        try check(store.inbox.count == 2 && store.selectedRow?.unread == false && store.raw == raw && wires.isEmpty && store.error == nil,
                  "vecchia lista non ripristina il pallino e non forza un secondo download")

        let staleList = FixtureGate(page(true),trigger:" FETCH ")
        let deletion = Fixture([.line("* PREAUTH ready")] + selected + [.line("M1 OK"),.line("* CAPABILITY UIDPLUS"),.line("M2 OK"),.line("M3 OK"),.line("M4 OK")])
        wires = [staleList,deletion,page(false)]
        let deleting = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(wires.removeFirst(),user:"",password:"")
        })
        deleting.profiles = [p]; deleting.folder = .mailbox(p.id,"Trash")
        deleting.mailboxes[p.id] = [IMAPFolder(name:"Trash",specialUse:.trash)]
        deleting.inbox = [row]; deleting.selected = row.id; deleting.total = 1
        deleting.refresh(); try await staleList.waitUntilEntered()
        deleting.deleteRemote()
        try await eventually { deleting.inbox.isEmpty }
        staleList.resume.signal()
        try await eventually { !deleting.busy }
        try check(deleting.inbox.map(\.messageKey) == ["5/2"] && deleting.error == nil && wires.isEmpty,
                  "snapshot precedente alla cancellazione sostituito senza reintrodurre la mail eliminata")
        print("OK · snapshot tardivi non ripristinano pallini o messaggi eliminati; stato letto unito senza riscaricare")
    }
    @MainActor static func main() async throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        try await checkBodyCacheAndConnections()
        try await checkPooledSentCopy()
        try await checkIncrementalPages()
        try await checkPagedSearch()
        try await checkCollectionSearchPages()
        try await checkParallelAccounts()
        try await checkDebouncedDrafts()
        try await checkDraftRecoveryAndSearch()
        try checkMixedBodySections()
        try await checkSearchRetriesFolder()
        try await checkBatchDestinationRefresh()
        try await checkCachedMessageLists()
        try await checkProtocolCompatibility()
        try await checkConversationBudget()
        try await checkLateSnapshots()
        try await checkOperationIsolation()
        try await checkIndependentSpam()
        try await checkCancellationAndDeadlines()
        try await checkSelectionAfterDelete()
        try await checkMessageBatch()
        try checkMissingAttachment()
        try await checkReadOnOpen()
        try await checkSpam()
        try checkIdentityMigration()
        try await checkAccountFolders()
        try await checkUnavailableArchive()
        try checkAddressListsAndNames()
        try checkAttachmentClassification()
        try await checkReportedDefects()
        try await checkCopiesAndSenderName()
        try await checkUploadLink()
        try await checkAccountIsolationAndForward()
        try checkFirstLaunchAccounts()
        try checkProfileOrder()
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
        // Il corpo di testo termina con un a capo, come in ogni messaggio non codificato in base64.
        try check(parsed["subject"] == subject && parsed.body == "Prima\n.\nCaffè\n", "andata e ritorno MIME UTF-8")
        try check(message.contains("Content-Transfer-Encoding: quoted-printable\r\n\r\nPrima\r\n=2E\r\nCaff=C3=A8\r\n") && !message.contains("base64"),
                  "testo accentato in quoted-printable, senza base64")
        let simple = try makeMessage(from:"a@example.test",to:["b@example.test"],subject:"Preventivo di marzo",body:"Buongiorno,\nin allegato.\n")
        try check(simple.contains("\r\nSubject: Preventivo di marzo\r\n") && simple.contains("Content-Transfer-Encoding: 7bit\r\n\r\nBuongiorno,\r\nin allegato.\r\n"),
                  "oggetto e testo ASCII in chiaro")
        let longSubject = (1...30).map { "parola\($0)" }.joined(separator:" ")
        let tricky = "Riga con = e spazi finali  \nFrom qui inizia\n" + String(repeating:"lunga città 😀 ",count:40) + "\n.fine\n\tTab"
        let hard = try makeMessage(from:"a@example.test",to:["b@example.test"],subject:longSubject,body:tricky)
        let hardLetter = Letter(Data(hard.utf8))
        try check(hard.components(separatedBy:"\r\n").allSatisfy { $0.utf8.count <= 76 } && hard.utf8.allSatisfy { $0 < 128 },
                  "righe entro 76 caratteri e solo ASCII sul filo")
        try check(hardLetter["subject"] == longSubject && hardLetter.body == tricky + "\n" && !hard.contains("\r\nFrom qui"),
                  "andata e ritorno di oggetto ripiegato, righe lunghe, spazi finali e riga From")
        let disguised = try makeMessage(from:"a@example.test",to:["b@example.test"],subject:"=?UTF-8?Q?finto?=",body:"x")
        try check(Letter(Data(disguised.utf8))["subject"] == "=?UTF-8?Q?finto?=","oggetto che imita una parola codificata resta letterale")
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
