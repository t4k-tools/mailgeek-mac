import Foundation

// Non viene incluso nell'app: trasformazione verificabile senza accedere a dati reali.
enum MigrationIssue: LocalizedError {
    case invalidSettings, changedDestination, keychain(Int32), invalidPassword
    var errorDescription: String? {
        switch self {
        case .invalidSettings: return "Preferenze non leggibili: trasferimento interrotto, originali conservati."
        case .changedDestination: return "Le preferenze sono cambiate durante il trasferimento. Chiudi MailGeek e riprova."
        case .keychain(let code): return "Trasferimento Portachiavi interrotto (codice \(code)). Originali conservati; puoi riprovare."
        case .invalidPassword: return "Formato delle credenziali non riconosciuto. Originali conservati."
        }
    }
}

struct MigrationPlan {
    static let completionKey = "mailgeek.identityMigrationCompleted"
    let settings: [String:Any]
    let accounts: [UUID]
    let credentialsToReview: Int
    init(source: [String:Any], destination: [String:Any]) throws {
        if destination[Self.completionKey] as? Bool == true {
            settings = destination; accounts = []; credentialsToReview = 0
            return
        }
        var merged = source.merging(destination) { _, current in current }
        // Conserva gli ID e le modifiche della nuova app; aggiunge solo record mancanti.
        for key in ["profiles", "signatures"] {
            func records(_ domain: [String:Any]) throws -> [[String:Any]] {
                guard let value = domain[key] else { return [] }
                guard let data = value as? Data,
                      let rows = try JSONSerialization.jsonObject(with:data) as? [[String:Any]],
                      rows.allSatisfy({ ($0["id"] as? String).flatMap(UUID.init(uuidString:)) != nil }) else {
                    throw MigrationIssue.invalidSettings
                }
                return rows
            }
            let old = try records(source), current = try records(destination)
            let ids = Set(current.compactMap { ($0["id"] as? String)?.lowercased() })
            let all = current + old.filter { !ids.contains(($0["id"] as? String ?? "").lowercased()) }
            if source[key] != nil || destination[key] != nil {
                merged[key] = try JSONSerialization.data(withJSONObject:all,options:.sortedKeys)
            }
        }
        settings = merged
        if let data = source["profiles"] as? Data,
           let profiles = try JSONSerialization.jsonObject(with:data) as? [[String:Any]] {
            let current = try (destination["profiles"] as? Data).map {
                try JSONSerialization.jsonObject(with:$0) as? [[String:Any]] ?? []
            } ?? []
            let stored = profiles.filter { ($0["sessionPasswordsOnly"] as? Bool) != true && ($0["hasStoredPasswords"] as? Bool) != false }
            let eligible = stored.filter { old in
                guard let updated = current.first(where:{ ($0["id"] as? String)?.lowercased() == (old["id"] as? String)?.lowercased() }) else { return true }
                // Mai assegnare credenziali storiche a un endpoint modificato nella nuova app.
                return ["popHost","popPort","popUser","imap","smtpHost","smtpPort","smtpUser","smtpAuth","smtpStartTLS"].allSatisfy { key in
                    NSDictionary(dictionary:["value":old[key] ?? NSNull()]).isEqual(to:["value":updated[key] ?? NSNull()])
                } && (updated["sessionPasswordsOnly"] as? Bool) != true
            }
            credentialsToReview = stored.count - eligible.count
            accounts = eligible
                .compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
        } else { accounts = []; credentialsToReview = 0 }
    }
    func transferPasswords(existing: (UUID) throws -> Bool, read: (UUID) throws -> Data?,
                           insert: (UUID,Data) throws -> Void) throws -> Int {
        var count = 0
        for id in Set(accounts) {
            if try existing(id) { continue }
            guard let data = try read(id) else { continue }
            guard let value = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                  value["pop"] is String, value["smtp"] is String else { throw MigrationIssue.invalidPassword }
            try insert(id,data); count += 1
        }
        return count
    }
}
