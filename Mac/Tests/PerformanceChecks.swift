import Foundation

final class TestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func access<T>(_ action: (inout Value) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try action(&value)
    }
}

extension Checks {
    @MainActor static func checkBodyCacheAndConnections() async throws {
        var cache = ByteCache<String,String>(budget:10)
        cache.set("a",for:"a",cost:6); cache.set("b",for:"b",cost:6)
        try check(cache.get("a") == nil && cache.get("b") == "b" && cache.bytes == 6,"cache limitata per byte")
        cache.set("grande",for:"large",cost:11)
        try check(cache.get("large") == nil && cache.bytes == 6,"elementi troppo grandi esclusi dalla cache")
        let suite = "mailgeek.cache." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        let original = Data("Subject: originale\r\n\r\nCorpo originale".utf8), other = Data("Subject: altro\r\n\r\nAltro server".utf8)
        func reader(_ data: Data) -> Fixture {
            Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
                .line("* 1 FETCH (UID 1 BODY[] {\(data.count)}"),.bytes(data),.line(")"),.line("M2 OK")])
        }
        let queue = TestBox([reader(original),reader(other)]), calls = TestBox(0)
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            calls.access { $0 += 1 }; return try IMAP(queue.access { $0.removeFirst() },user:"",password:"")
        })
        store.profiles = [p]; store.folder = .inbox(p.id)
        var row = Row("5/1",Letter(original)); row.unread = false
        store.inbox = [row]; store.selected = row.id; store.read(row.id)
        try await eventually { store.raw == original && !store.busy }
        store.selected = nil; store.read(nil); store.selected = row.id; store.read(row.id)
        try await eventually { store.raw == original && !store.busy }
        try check(calls.access { $0 } == 1 && store.displayedText == "Corpo originale","riapertura dalla cache senza rete e senza nuova analisi")
        p.popHost = "altro.example.test"; try store.saveProfiles([p]); store.read(row.id)
        try await eventually { store.raw == other && !store.busy }
        try check(calls.access { $0 } == 2,"cache separata e invalidata al cambio server")

        let pooledWire = Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("M2 OK"),
            .line("M3 OK noop"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M4 OK"),.line("M5 OK"),.line("M6 NO idle expired")])
        let fresh = Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("M2 OK")])
        let connections = TestBox(0), sessions = TestBox([pooledWire,fresh])
        let pooled = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            connections.access { $0 += 1 }; return try IMAP(sessions.access { $0.removeFirst() },user:"",password:"")
        },reuseConnections:true)
        for _ in 0..<3 { try await pooled.withIMAP(p) { try $0.mark("5/1",folder:"INBOX",seen:true) } }
        try check(connections.access { $0 } == 2 && pooledWire.commands.filter { $0.contains("NOOP") }.count == 2,
                  "riuso della sessione e sostituzione di quella scaduta prima della modifica")
        try check(pooledWire.commands.filter { $0.contains("UID STORE") }.count == 2 && fresh.commands.filter { $0.contains("UID STORE") }.count == 1,
                  "nessuna modifica ripetuta durante la riconnessione")
        let pool = IMAPSessionPool(capacity:1,lifetime:0.01), key = IMAPLeaseKey(p,epoch:UUID())
        _ = try await pool.acquire(key)
        let waiting = Task { try await pool.acquire(key) }
        waiting.cancel()
        do { _ = try await waiting.value; throw MailError("Attesa pool non annullata") }
        catch { try check(error is CancellationError,"attesa connessione annullabile") }
        await pool.release(key,client:nil)
        let idleClient = try IMAP(Fixture([.line("* PREAUTH ready")]),user:"",password:"")
        _ = try await pool.acquire(key); await pool.release(key,client:idleClient)
        try await Task.sleep(nanoseconds:30_000_000)
        let expired = try await pool.acquire(key)
        try check(expired == nil && !idleClient.isHealthy,"sessioni inattive scadute e chiuse")
        await pool.release(key,client:nil)
        print("OK · cache limitata, isolamento account, connessioni riusate, preflight, scadenza e annullamento pool")
    }

    @MainActor static func checkIncrementalPages() async throws {
        let header = Data("Subject: pagina\r\n\r\n".utf8)
        let wire = Fixture([.line("* PREAUTH ready"),.line("* 100 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
            .line("* SEARCH 1 49 50 51"),.line("M2 OK"),
            .line("* 50 FETCH (UID 50 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),
            .line("* 49 FETCH (UID 49 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M3 OK")])
        let rows = try IMAP(wire,user:"",password:"").list("INBOX",limit:50,before:"5/51").rows
        try check(rows.map(\.messageKey) == ["5/50","5/49"] && wire.commands.last == "M3 UID FETCH 1,49,50 (UID FLAGS BODY.PEEK[HEADER.FIELDS (DATE FROM TO SUBJECT CONTENT-TYPE CONTENT-DISPOSITION)] BODYSTRUCTURE)","pagina UID esclude messaggi già caricati e UID fuori intervallo")
        let stale = Fixture([.line("* PREAUTH ready"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 6]"),.line("M1 OK")])
        do { _ = try IMAP(stale,user:"",password:"").list("INBOX",limit:50,before:"5/51"); throw MailError("Cursore obsoleto accettato") }
        catch { try check(error.localizedDescription.contains("cartella è cambiata") && stale.commands.count == 1,"paginazione protetta da UIDVALIDITY") }
        let pop = Fixture(["+OK","+OK","+OK","+OK","1 one","2 two","3 three",".","+OK","Subject: nuova pagina","",".","+OK"].map(Packet.line))
        let page = try POP(pop,user:"u",password:"p").list(limit:50,excluding:["two","three"])
        try check(page.rows.map(\.messageKey) == ["one"] && pop.commands.contains("TOP 1 0") && !pop.commands.contains("TOP 2 0"),"POP richiede solo intestazioni non caricate")
        print("OK · paginazione incrementale IMAP e POP senza riscaricare le intestazioni precedenti")
    }

    @MainActor static func checkPagedSearch() async throws {
        let header = Data("Subject: ricerca\r\nFrom: a@example.test\r\n\r\n".utf8)
        let first = Fixture([.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("* SEARCH 1 2"),.line("M2 OK"),
            .line("* 2 FETCH (UID 2 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M3 OK")])
        let client = try IMAP(first,user:"",password:"")
        try check(try client.search(MailSearch(text:"ricerca"),folder:"INBOX",limit:1).map(\.messageKey) == ["5/2"] && client.searchHasMore && client.searchCursor == "5/2","ricerca IMAP limitata e cursore")
        let second = Fixture([.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("* SEARCH 1 2"),.line("M2 OK"),
            .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M3 OK")])
        let next = try IMAP(second,user:"",password:"")
        try check(try next.search(MailSearch(text:"ricerca"),folder:"INBOX",limit:1,before:client.searchCursor).map(\.messageKey) == ["5/1"] && !next.searchHasMore && second.commands.contains("M2 UID SEARCH ALL UID 1:1 TEXT \"ricerca\""),"seconda pagina non ripete gli UID")
        let root = directory.appendingPathComponent("PagedLocal")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for name in ["a.eml","b.eml"] { try (header + Data("corpo".utf8)).write(to:root.appendingPathComponent(name)) }
        let a = try MailSearch.localResults(MailSearch(text:"corpo"),root:root,drafts:[],profiles:[],limit:1)
        let b = try MailSearch.localResults(MailSearch(text:"corpo"),root:root,drafts:[],profiles:[],limit:1,after:a.cursor)
        try check(a.rows.count == 1 && a.more && b.rows.count == 1 && !b.more && a.rows[0].id != b.rows[0].id,"ricerca locale paginata senza perdere risultati")
        let file = root.appendingPathComponent("a.eml")
        try (header + Data("modificato".utf8)).write(to:file)
        try FileManager.default.setAttributes([.modificationDate:Date().addingTimeInterval(2)],ofItemAtPath:file.path)
        try check(try MailSearch.localResults(MailSearch(text:"modificato"),root:root,drafts:[],profiles:[]).rows.count == 1,"indice testo invalidato alla modifica del file")
        print("OK · ricerca IMAP e locale a pagine, cursori e invalidazione della cache testo")
    }

    @MainActor static func checkParallelAccounts() async throws {
        let suite = "mailgeek.parallel." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        var base = Profile.newIMAP; base.popHost = "imap.example.test"; base.popUser = "reader"
        let profiles = (0..<4).map { n -> Profile in var p = base; p.id = UUID(); p.name = "Account \(n)"; return p }
        func empty() -> Fixture { Fixture([.line("* PREAUTH ready"),.line("M1 OK"),.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M2 OK")]) }
        let gates = profiles.map { _ in FixtureGate(empty(),trigger:"LIST") }, opened = TestBox(Set<UUID>())
        let store = Store(defaults:prefs,shelf:testShelf,appDirectory:directory,openIMAP:{ p,_ in
            _ = opened.access { $0.insert(p.id) }; return try IMAP(gates[profiles.firstIndex(where:{ $0.id == p.id })!],user:"",password:"")
        })
        store.profiles = profiles; store.select(.unified)
        for i in 0..<3 { try await gates[i].waitUntilEntered() }
        try check(opened.access { $0.count } == 3 && !opened.access { $0.contains(profiles[3].id) },"concorrenza limitata a tre account")
        gates[0].resume.signal(); try await gates[3].waitUntilEntered()
        for i in 1..<4 { gates[i].resume.signal() }
        try await eventually { !store.collecting }
        try check(store.collectionNote.isEmpty,"coda account completata senza errori")
        let header = Data("Subject: subito\r\n\r\n".utf8)
        let slow = FixtureGate(empty(),trigger:"LIST")
        let fast = Fixture([.line("* PREAUTH ready"),.line("M1 OK"),.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M2 OK"),
            .line("* 1 FETCH (UID 1 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M3 OK")])
        let responsive = Store(defaults:prefs,shelf:testShelf,appDirectory:directory,openIMAP:{ p,_ in
            if p.id == profiles[0].id { return try IMAP(slow,user:"",password:"") }
            return try IMAP(fast,user:"",password:"")
        })
        responsive.profiles = Array(profiles.prefix(2)); responsive.select(.unified)
        try await slow.waitUntilEntered()
        try await eventually { responsive.inbox.count == 1 }
        try check(responsive.collecting && responsive.inbox[0].origin?.account == profiles[1].id,"account veloce visibile senza attendere quello lento")
        responsive.selected = responsive.inbox[0].id; responsive.raw = header
        try check(responsive.canClassifySpam,"azioni disponibili sull’account pronto durante il caricamento degli altri")
        slow.resume.signal(); try await eventually { !responsive.collecting }
        print("OK · account in parallelo con limite di tre e risultati immediati indipendenti")
    }

    @MainActor static func checkDebouncedDrafts() async throws {
        let suite = "mailgeek.autosave." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let shelf = DraftShelf(root:directory.appendingPathComponent("DebouncedDrafts"))
        let store = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        var draft = Draft(), errors = [String]()
        for value in ["a","ab","abc"] { draft.body = value; store.scheduleDraft(draft) { errors.append($0.localizedDescription) } }
        try check(try shelf.load().drafts.isEmpty,"digitazione non scrive immediatamente su disco")
        try await Task.sleep(nanoseconds:650_000_000)
        try check(try shelf.load().drafts.first?.body == "abc" && errors.isEmpty,"modifiche ravvicinate accorpate")
        let stale = shelf.reserveWrite(draft.id)
        var sent = draft; sent.submitted = true; try store.saveDraft(sent)
        let written = try await Task.detached { try shelf.save(draft,revision:stale) }.value
        try check(!written && (try shelf.load().drafts.first?.submitted == true),"autosave obsoleto non sovrascrive lo stato inviato")
        let afterDelete = shelf.reserveWrite(draft.id)
        try store.removeDraft(draft.id)
        try check(try !shelf.save(draft,revision:afterDelete) && shelf.load().drafts.isEmpty,"autosave tardivo non ricrea una bozza scartata")
        draft.body = "salva alla chiusura"; store.scheduleDraft(draft) { errors.append($0.localizedDescription) }
        try store.flushScheduledDrafts()
        try check(try shelf.load().drafts.first?.body == "salva alla chiusura","chiusura forza il salvataggio senza attendere il debounce")
        print("OK · bozze accorpate fuori dalla UI, flush e protezione da scritture obsolete dopo invio o scarto")
    }

    @MainActor static func checkProtocolCompatibility() async throws {
        let selected: [Packet] = [.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK")]
        let copied = Fixture([.line("* PREAUTH ready")] + selected + [.line("* CAPABILITY IMAP4rev1 UIDPLUS"),.line("M2 OK"),.line("M3 OK [COPYUID 8 1 9]"),.line("M4 OK"),.line("M5 OK")])
        try check(try IMAP(copied,user:"",password:"").move("5/1",folder:"INBOX",to:"Trash") == "8/9","fallback COPY confermato e ricevuta destinazione")
        try check(copied.commands.contains("M3 UID COPY 1 \"Trash\"") && copied.commands.contains("M5 UID EXPUNGE 1") && !copied.commands.contains(where:{ $0.hasSuffix(" EXPUNGE") }),"nessuna eliminazione generale nel fallback")
        let missing = Fixture([.line("* PREAUTH ready")] + selected + [.line("* CAPABILITY UIDPLUS"),.line("M2 OK"),.line("M3 OK")])
        do { _ = try IMAP(missing,user:"",password:"").move("5/1",folder:"INBOX",to:"Trash"); throw MailError("Originale eliminato senza ricevuta") }
        catch { try check(error.localizedDescription.contains("originale") && !missing.commands.contains(where:{ $0.contains("UID STORE") }),"originale conservato se manca COPYUID") }
        let rejected = Fixture([.line("* PREAUTH ready"),.line("M1 NO [OVERQUOTA] quota esaurita")])
        do { _ = try IMAP(rejected,user:"",password:"").folders(); throw MailError("Errore perso") }
        catch { try check(error.localizedDescription.contains("OVERQUOTA"),"motivo del rifiuto del server conservato") }
        let secret = "private-secret"
        let login = Fixture([.line("* OK ready"),.line("M1 NO [AUTHENTICATIONFAILED] " + secret)])
        do { _ = try IMAP(login,user:"reader",password:secret); throw MailError("Login accettato") }
        catch { try check(error.localizedDescription.contains("AUTHENTICATIONFAILED") && !error.localizedDescription.contains(secret),"diagnosi autenticazione senza esporre password") }
        let suite = "mailgeek.special-folders." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.junkMailbox = "Personale/Indesiderate"; p.trashMailbox = "Personale/Eliminate"; p.archiveMailbox = "Personale/Archiviate"
        let store = Store(defaults:prefs,shelf:testShelf,appDirectory:directory)
        try store.saveProfiles([p]); store.folder = .mailbox(p.id,p.trashMailbox!)
        store.mailboxes[p.id] = [p.junkMailbox!,p.trashMailbox!,p.archiveMailbox!].map { IMAPFolder(name:$0) }
        try check(store.primaryMailbox(.junk) == p.junkMailbox && store.primaryMailbox(.archive) == p.archiveMailbox && store.inTrash,"cartelle speciali configurate senza dipendere dai nomi standard")
        print("OK · COPY sicuro senza MOVE, UIDPLUS, ricevute obbligatorie, errori utili e cartelle configurabili")
    }

    @MainActor static func checkConversationBudget() async throws {
        let mail = Letter(Data("Message-ID: <root@example.test>\r\n\r\nTesto".utf8))
        let limited = try IMAP(Fixture([.line("* PREAUTH ready")]),user:"",password:"")
        try check(try limited.related(to:mail,folders:["INBOX"],sourceFolder:"INBOX",sourceID:"5/1",maximumSearches:0).isEmpty && limited.conversationTruncated,"limite esplicito alla ricerca delle conversazioni")
        let suite = "mailgeek.conversation-cache." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let wire = Fixture([.line("* PREAUTH ready"),.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK")]), calls = TestBox(0)
        let store = Store(defaults:prefs,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            calls.access { $0 += 1 }; return try IMAP(wire,user:"",password:"")
        })
        let p = Profile.newIMAP; store.profiles = [p]; store.folder = .inbox(p.id)
        _ = try await store.conversation(p,mail:mail,folder:"INBOX",uid:"5/1")
        _ = try await store.conversation(p,mail:mail,folder:"INBOX",uid:"5/1")
        try check(calls.access { $0 } == 1,"conversazione già cercata riutilizzata dalla cache")
        print("OK · conversazioni limitate e cache delle ricerche già completate")
    }
    @MainActor static func checkCollectionSearchPages() async throws {
        let suite = "mailgeek.search-pages." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        let header = Data("Subject: trovato\r\nFrom: a@example.test\r\n\r\n".utf8)
        func searchPage(_ ids: [Int], discover: Bool) -> Fixture {
            let tag = discover ? 2 : 1
            var packets: [Packet] = [.line("* PREAUTH ready")]
            if discover { packets.append(.line("M1 OK")) }
            packets += [.line("* 51 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M\(tag) OK"),
                .line("* SEARCH " + ids.map(String.init).joined(separator:" ")),.line("M\(tag+1) OK")]
            for id in ids.sorted().suffix(50) {
                packets += [.line("* \(id) FETCH (UID \(id) FLAGS () BODY[HEADER.FIELDS (SUBJECT FROM)] {\(header.count)}"),.bytes(header),.line(")")]
            }
            packets.append(.line("M\(tag+2) OK")); return Fixture(packets)
        }
        let first = searchPage(Array(1...51),discover:true), second = searchPage([1],discover:false), sessions = TestBox([first,second])
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(sessions.access { $0.removeFirst() },user:"",password:"")
        })
        store.profiles = [p]; store.query = MailSearch(text:"trovato",account:p.id); store.submitSearch()
        try await eventually { !store.collecting }
        try check(store.inbox.count == 50 && store.hasMoreMessages && store.collectionNote.isEmpty,"prima pagina globale limitata a 50 risultati")
        let existing = Set(store.inbox.map(\.id)); store.refresh(more:true)
        try await eventually { !store.collecting }
        try check(store.inbox.count == 51 && Set(store.inbox.map(\.id)).count == 51 && existing.isSubset(of:Set(store.inbox.map(\.id))) && !store.hasMoreMessages,
                  "seconda pagina globale aggiunta senza duplicati o perdita dei risultati")
        try check(second.commands.first == "M1 EXAMINE \"INBOX\"" && second.commands.contains("M2 UID SEARCH ALL UID 1:1 TEXT \"trovato\""),
                  "cursore mantenuto dalla UI al server senza ripetere LIST")

        // A sparse attachment filter must inspect bounded batches, not issue one
        // network request per message or scan the entire account in one page.
        var packets: [Packet] = [.line("* PREAUTH ready"),.line("* 600 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
            .line("* SEARCH " + (1...600).map(String.init).joined(separator:" ")),.line("M2 OK")]
        for batch in 0..<20 {
            for uid in stride(from:600 - batch * 25,through:576 - batch * 25,by:-1) {
                packets += [.line("* \(uid) FETCH (UID \(uid) FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")")]
            }
            packets.append(.line("M\(batch + 3) OK"))
        }
        let sparse = Fixture(packets), client = try IMAP(sparse,user:"",password:"")
        try check(try client.search(MailSearch(attachmentsOnly:true),folder:"INBOX",limit:1).isEmpty && client.searchHasMore && client.searchCursor == "5/101",
                  "ricerca con allegati prosegue da un cursore anche con pagina vuota")
        try check(sparse.commands.filter { $0.contains("UID FETCH") }.count == 20,"ispezione degli allegati in batch limitati")
        print("OK · paginazione globale completa senza duplicati e ricerca allegati con lavoro limitato")
    }

    @MainActor static func checkPooledSentCopy() async throws {
        let suite = "mailgeek.pooled-sent." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var p = Profile.newIMAP; p.popHost = "imap.example.test"; p.popUser = "reader"
        p.address = "sender@example.test"; p.sentMailbox = "Sent"
        let first = Fixture([.line("* PREAUTH ready"),.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("M2 OK"),
            .line("M3 OK noop"),.line("M4 NO [TRYAGAIN] copia non disponibile")])
        let retry = Fixture([.line("* PREAUTH ready"),.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),
            .line("* SEARCH"),.line("M2 OK"),.line("+ upload"),.line("M3 OK")])
        let sessions = TestBox([first,retry]), connections = TestBox(0)
        let shelf = DraftShelf(root:directory.appendingPathComponent("PooledSentDrafts"))
        let store = Store(defaults:defaults,shelf:shelf,appDirectory:directory,openIMAP:{ _,_ in
            connections.access { $0 += 1 }; return try IMAP(sessions.access { $0.removeFirst() },user:"",password:"")
        },reuseConnections:true)
        store.profiles = [p]
        try await store.withIMAP(p) { try $0.mark("5/1",folder:"INBOX",seen:true) }
        var draft = Draft(); draft.to = "recipient@example.test"; draft.subject = "Test"; draft.body = "Corpo sintetico"
        var smtpSubmissions = 0
        do {
            try await store.deliver(draft,profile:p,smtp:{ _,_,_ in smtpSubmissions += 1 })
            throw MailError("Copia fallita ignorata")
        } catch { try check(store.drafts.first?.submitted == true && smtpSubmissions == 1,"consegna SMTP conservata dopo errore della copia") }
        try check(connections.access { $0 } == 1 && first.commands.contains("M3 NOOP"),"copia degli inviati usa la connessione già autenticata")
        try await store.deliver(store.drafts[0],profile:p,smtp:{ _,_,_ in smtpSubmissions += 1 })
        try check(store.drafts.isEmpty && smtpSubmissions == 1 && connections.access { $0 } == 2,
                  "copia ritentata su sessione nuova senza un secondo invio SMTP")
        print("OK · copia Inviati nel pool, ricevuta SMTP persistente e recupero senza reinvio")
    }

    @MainActor static func checkDraftRecoveryAndSearch() async throws {
        let suite = "mailgeek.draft-recovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let shelf = DraftShelf(root:directory.appendingPathComponent("DraftRecovery"))
        let store = Store(defaults:defaults,shelf:shelf,appDirectory:directory)
        var draft = Draft(); draft.subject = "Testo iniziale"
        // A regular file in place of the directory forces the first flush to fail.
        try Data().write(to:shelf.root)
        store.scheduleDraft(draft) { _ in }
        var failed = false
        do { try store.flushScheduledDrafts() } catch { failed = true }
        try check(failed,"il primo salvataggio segnala il problema su disco")
        try FileManager.default.removeItem(at:shelf.root)
        try store.flushScheduledDrafts()
        try check(try shelf.load().drafts.first?.subject == draft.subject,"il secondo tentativo salva davvero la bozza")

        store.folder = .drafts
        draft.subject = "Testo aggiornato"
        store.scheduleDraft(draft) { _ in }
        store.refresh()
        try check(store.drafts.first?.subject == draft.subject,"Aggiorna mantiene il testo ancora in memoria")
        try await eventually { (try? shelf.load().drafts.first?.subject) == draft.subject }
        try check(store.drafts.first?.subject == draft.subject,"lista e disco restano allineati dopo il salvataggio")

        store.query = MailSearch(text:draft.subject); store.submitSearch()
        try store.removeDraft(draft.id)
        try await eventually { !store.collecting }
        try check(store.inbox.isEmpty && store.drafts.isEmpty,"una ricerca iniziata prima dello scarto non ripresenta la bozza")
        print("OK · bozze conservate dopo un errore, durante Aggiorna e dopo lo scarto in ricerca")
    }

    static func checkMixedBodySections() throws {
        let message = """
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary=example

        --example
        Content-Type: multipart/alternative; boundary=alternate

        --alternate
        Content-Type: text/plain; charset=utf-8

        Prima variante testo
        --alternate
        Content-Type: text/html; charset=utf-8

        <p>Prima variante HTML</p>
        --alternate--
        --example
        Content-Type: text/plain; charset=utf-8

        Seconda sezione <urgente>
        --example
        Content-Type: text/html; charset=utf-8

        <p>Terza sezione</p>
        --example--
        """
        let parsed = ParsedMail(Data(message.utf8))
        try check(parsed.html?.text == "Prima variante HTML\nSeconda sezione <urgente>\nTerza sezione", "sezioni indipendenti visibili nell’ordine MIME")
        try check(parsed.html?.document(showImages:false).contains("&lt;urgente&gt;") == true,"testo semplice riportato come testo nel lettore HTML")
        try check(parsed.letter.body == "Prima variante testo\nSeconda sezione <urgente>\nTerza sezione","risposta di testo con tutte le sezioni, senza ripetere le alternative")
        let searchable = parsed.letter.searchableBody
        try check(["Prima variante HTML","Prima variante testo","Seconda sezione","Terza sezione"].allSatisfy(searchable.contains),"ricerca in tutte le sezioni indipendenti e nelle varianti")
        print("OK · sezioni MIME miste complete nella lettura, nella ricerca e nelle risposte")
    }

    @MainActor static func checkSearchRetriesFolder() async throws {
        let suite = "mailgeek.search-retry." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var profile = Profile.newIMAP; profile.popHost = "mail.example.test"; profile.popUser = "reader"
        let listing = [Packet.line("* PREAUTH ready")] + (1...11).map {
            Packet.line("* LIST () \"/\" \"ZZ \(String(format:"%02d",$0))\"")
        } + [.line("M1 OK")]
        func select(_ tag: Int, count: Int) -> [Packet] {
            [.line("* \(count) EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M\(tag) OK")]
        }
        let first = Fixture(listing + select(2,count:1) + [.line("M3 NO [TRYAGAIN] temporary failure")] + (4...12).flatMap { select($0,count:0) })
        let second = Fixture([.line("* PREAUTH ready")] + select(1,count:0) + select(2,count:0) + select(3,count:1) + [.line("M4 NO [TRYAGAIN] still unavailable")])
        let header = Data("Subject: recuperato\r\n\r\n".utf8)
        let third = Fixture([.line("* PREAUTH ready")] + select(1,count:1) + [.line("* SEARCH 8"),.line("M2 OK"),
            .line("* 1 FETCH (UID 8 FLAGS () BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M3 OK")])
        let sessions = TestBox([first,second,third])
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            guard let fixture = sessions.access({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw MailError("Connessione imprevista") }
            return try IMAP(fixture,user:"",password:"")
        })
        store.profiles = [profile]; store.query = MailSearch(text:"recuperato"); store.submitSearch()
        try await eventually { !store.collecting }
        try check(store.collectionNote.contains("TRYAGAIN") && store.hasMoreMessages,"la prima pagina segnala la cartella da riprovare")
        store.refresh(more:true); try await eventually { !store.collecting }
        try check(second.commands.contains("M3 EXAMINE \"INBOX\"") && store.collectionNote.contains("still unavailable") && store.hasMoreMessages,
                  "le altre cartelle proseguono e il rifiuto resta visibile dopo la seconda pagina")
        store.refresh(more:true); try await eventually { !store.collecting }
        try check(store.inbox.map(\.subject) == ["recuperato"] && !store.hasMoreMessages && store.collectionNote.isEmpty,
                  "il nuovo tentativo recupera il messaggio e toglie l’avviso solo dopo il successo")
        print("OK · la ricerca riprova le cartelle fallite e mantiene il dettaglio dei risultati parziali")
    }

    @MainActor static func checkBatchDestinationRefresh() async throws {
        let suite = "mailgeek.batch-destination." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var profile = Profile.newIMAP; profile.popHost = "mail.example.test"; profile.popUser = "reader"
        let moveStart: [Packet] = [.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M1 OK"),.line("* CAPABILITY MOVE UIDPLUS"),.line("M2 OK")]
        let slow = FixtureGate(Fixture(moveStart + [.line("M3 OK [COPYUID 9 2 50]")]),trigger:"UID MOVE")
        let secondMove = Fixture(moveStart + [.line("M3 OK [COPYUID 9 1 51]")])
        let before = Fixture([.line("* PREAUTH ready"),.line("* 0 EXISTS"),.line("* OK [UIDVALIDITY 9]"),.line("M1 OK")])
        let header = Data("Subject: spostato\r\n\r\n".utf8)
        let after = Fixture([.line("* PREAUTH ready"),.line("* 2 EXISTS"),.line("* OK [UIDVALIDITY 9]"),.line("M1 OK"),
            .line("* 1 FETCH (UID 50 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),
            .line("* 2 FETCH (UID 51 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT)] {\(header.count)}"),.bytes(header),.line(")"),.line("M2 OK")])
        let sessions = TestBox<[LiteralWire]>([slow,before,secondMove,after])
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            guard let fixture = sessions.access({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw MailError("Connessione imprevista") }
            return try IMAP(fixture,user:"",password:"")
        })
        store.profiles = [profile]; store.folder = .inbox(profile.id)
        store.mailboxes[profile.id] = [IMAPFolder(name:"Archive",specialUse:.archive)]
        store.inbox = ["5/2","5/1"].map { Row($0,Letter(Data())) }
        store.setListSelection(["5/2","5/1"])
        guard let batch = store.messageBatch(.archive) else { throw MailError("Operazione sintetica non disponibile") }
        store.runMessageBatch(batch)
        try await slow.waitUntilEntered()
        store.select(.mailbox(profile.id,"Archive"))
        try await eventually { !store.busy }
        try check(store.inbox.isEmpty,"la destinazione è stata caricata prima della conferma dello spostamento")
        slow.resume.signal()
        try await eventually { !store.moving && !store.busy }
        try check(store.inbox.map(\.messageKey) == ["9/51","9/50"] && store.error == nil,
                  "la destinazione aperta mostra gli spostamenti confermati senza un Aggiorna manuale")
        print("OK · aggiornamento della cartella di destinazione aperta durante lo spostamento multiplo")
    }

    @MainActor static func checkCachedMessageLists() async throws {
        let suite = "mailgeek.cached-lists." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var profile = Profile.newIMAP; profile.popHost = "mail.example.test"; profile.popUser = "reader"
        let first = Data("Subject: Conferma\r\nFrom: a@example.test\r\n\r\n".utf8)
        let other = Data("Subject: Ricevuta\r\nFrom: b@example.test\r\n\r\n".utf8)
        func headers(_ data: Data, selectTag: Int) -> [Packet] {
            [.line("* 1 EXISTS"),.line("* OK [UIDVALIDITY 5]"),.line("M\(selectTag) OK"),
             .line("* 1 FETCH (UID 1 FLAGS (\\Seen) BODY[HEADER.FIELDS (SUBJECT FROM)] {\(data.count)}"),.bytes(data),.line(")"),.line("M\(selectTag+1) OK")]
        }
        let fixture = Fixture([.line("* PREAUTH ready"),.line(#"* LIST (\Archive) "/" "Archive""#),.line("M1 OK"),.line("M2 OK")] + headers(first,selectTag:3) + [.line("M5 OK")] + headers(other,selectTag:6))
        let store = Store(defaults:defaults,shelf:testShelf,appDirectory:directory,openIMAP:{ _,_ in
            try IMAP(fixture,user:"",password:"")
        },reuseConnections:true)
        store.profiles = [profile]
        await store.loadMailboxes(profile)
        store.select(.inbox(profile.id))
        try await eventually { !store.busy }
        store.search = "conferma"
        try check(store.visible.map(\.subject) == ["Conferma"] && store.visible.count == 1,"filtro condiviso tra le letture della stessa vista")
        store.inbox[0].unread = true
        try check(store.visible.first?.unread == true,"le righe già filtrate recepiscono i nuovi indicatori di lettura")
        store.search = "ricevuta"
        try check(store.visible.isEmpty,"cambio del testo invalida il filtro precedente")
        store.select(.unified)
        try await eventually { !store.collecting }
        try check(store.visible.map(\.subject) == ["Ricevuta"] && store.error == nil && store.collectionNote.isEmpty,
                  "l’arrivo unificato usa i dati nuovi e il filtro della vista precedente non viene riutilizzato")
        try check(fixture.commands.filter { $0.contains(" LIST ") }.count == 1 &&
                  fixture.commands.contains("M3 EXAMINE \"INBOX\"") && fixture.commands.contains("M6 EXAMINE \"INBOX\""),
                  "arrivo singolo e unificato interrogano i messaggi senza ripetere l’elenco delle cartelle")
        print("OK · righe filtrate aggiornate e nessun LIST superfluo con cartelle già note")
    }

}
