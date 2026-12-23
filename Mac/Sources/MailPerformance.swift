import Foundation

struct ConversationCacheKey: Hashable {
    let account: UUID, host: String, port: Int, user: String, folder: String, uid: String, revision: Int
    init(_ p: Profile, folder: String, uid: String, revision: Int) {
        account = p.id; host = p.popHost; port = p.popPort; user = p.popUser
        self.folder = folder; self.uid = uid; self.revision = revision
    }
}
struct ConversationResult {
    let items: [ConversationItem], truncated: Bool
}

struct ParsedMail {
    let data: Data, letter: Letter, text: String, files: [MailFile], html: HTMLMail?
    let linkedText: AttributedString?
    let spamSender: String?
    init(_ data: Data) {
        self.data = data
        let letter = Letter(data), html = letter.formattedBody
        self.letter = letter; self.html = html
        spamSender = SpamRule.sender(letter["from"])
        text = letter.plainBody ?? html?.text ?? "Questo messaggio non contiene testo leggibile."
        linkedText = HTMLMail.linkedText(html?.text ?? text)
        files = letter.attachments()
    }
    var cost: Int { data.count * 3 + text.utf8.count + files.reduce(0) { $0 + $1.bytes.count } }
}

// Store-owned memory cache; no personal mail is written to a new disk location.
struct ByteCache<Key: Hashable, Value> {
    private var values = [Key:(value:Value,cost:Int)](), order = [Key]()
    private(set) var bytes = 0
    let budget: Int
    mutating func get(_ key: Key) -> Value? {
        guard let entry = values[key] else { return nil }
        order.removeAll { $0 == key }; order.append(key)
        return entry.value
    }
    mutating func set(_ value: Value, for key: Key, cost: Int) {
        remove(key)
        guard cost <= budget else { return }
        while bytes + cost > budget, let oldest = order.first { remove(oldest) }
        values[key] = (value,cost); bytes += cost; order.append(key)
    }
    mutating func remove(_ key: Key) {
        if let old = values.removeValue(forKey:key) { bytes -= old.cost }
        order.removeAll { $0 == key }
    }
    mutating func removeAll() { values.removeAll(); order.removeAll(); bytes = 0 }
}

struct IMAPLeaseKey: Hashable {
    let account: UUID, host: String, port: Int, user: String, epoch: UUID
    init(_ p: Profile, epoch: UUID) {
        account = p.id; host = p.popHost.lowercased(); port = p.popPort; user = p.popUser; self.epoch = epoch
    }
}

actor IMAPSessionPool {
    struct Idle { let client: IMAP; let time: Date }
    private var idle = [IMAPLeaseKey:[Idle]](), active = [IMAPLeaseKey:Int]()
    private var invalid = Set<IMAPLeaseKey>()
    private var reaper: Task<Void,Never>?
    private let capacity: Int, lifetime: TimeInterval
    init(capacity: Int = 2, lifetime: TimeInterval = 60) { self.capacity = capacity; self.lifetime = lifetime }
    func acquire(_ key: IMAPLeaseKey) async throws -> IMAP? {
        while true {
            try Task.checkCancellation()
            try MailOperation.current?.check()
            if invalid.contains(key) { throw CancellationError() }
            reap()
            if active[key,default:0] < capacity {
                active[key,default:0] += 1
                return idle[key]?.popLast()?.client
            }
            try await Task.sleep(nanoseconds:10_000_000)
        }
    }
    func release(_ key: IMAPLeaseKey, client: IMAP?) {
        active[key] = max(0,active[key,default:1] - 1)
        if let client {
            client.bind(nil)
            if client.isHealthy && !invalid.contains(key) && !Task.isCancelled { idle[key,default:[]].append(Idle(client:client,time:Date())) }
            else { client.close() }
        }
        scheduleReap()
    }
    func invalidate(_ account: UUID, epoch: UUID) {
        for key in Set(idle.keys).union(active.keys) where key.account == account && key.epoch == epoch {
            invalid.insert(key)
            for entry in idle.removeValue(forKey:key) ?? [] { entry.client.close() }
        }
    }
    private func reap() {
        let now = Date()
        for key in Array(idle.keys) {
            idle[key] = idle[key]?.filter { entry in
                if now.timeIntervalSince(entry.time) >= lifetime { entry.client.close(); return false }
                return true
            }
        }
    }
    private func scheduleReap() {
        guard reaper == nil, idle.values.contains(where:{ !$0.isEmpty }) else { return }
        reaper = Task {
            try? await Task.sleep(nanoseconds:UInt64(max(0.01,lifetime) * 1_000_000_000))
            reap(); reaper = nil; scheduleReap()
        }
    }
}
