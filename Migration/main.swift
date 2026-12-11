import Foundation
import Security

// Unico punto che conosce il servizio precedente. Questo strumento NON e' incluso in mailgeek.app.
let previousID = "local.gm.PopcornMac"
let currentID = "local.gm.MailGeek"

func query(_ service: String, _ id: UUID) -> [String:Any] {
    [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
     kSecAttrAccount as String:id.uuidString]
}
func read(_ service: String, _ id: UUID, data: Bool) throws -> Data? {
    var q = query(service,id), result: CFTypeRef?
    q[data ? kSecReturnData as String : kSecReturnAttributes as String] = true
    let code = SecItemCopyMatching(q as CFDictionary,&result)
    if code == errSecItemNotFound { return nil }
    guard code == errSecSuccess else { throw MigrationIssue.keychain(code) }
    if data {
        guard let bytes = result as? Data else { throw MigrationIssue.invalidPassword }
        return bytes
    }
    return Data()
}

do {
    let defaults = UserDefaults.standard
    let original = defaults.persistentDomain(forName:previousID) ?? [:]
    let before = defaults.persistentDomain(forName:currentID) ?? [:]
    if before[MigrationPlan.completionKey] as? Bool == true {
        print("Trasferimento gia' completato. Nessuna modifica; puoi aprire MailGeek.")
        exit(0)
    }
    let plan = try MigrationPlan(source:original,destination:before)
    print("Trasferimento a MailGeek. macOS puo' chiedere il consenso sulle vecchie credenziali.")
    print("Password gestite solo in memoria e nel Portachiavi; nessun originale viene cancellato.")
    let count = try plan.transferPasswords(existing:{ try read(currentID,$0,data:false) != nil },read:{ try read(previousID,$0,data:true) }) { id, bytes in
        var q = query(currentID,id)
        q[kSecValueData as String] = bytes
        q[kSecAttrLabel as String] = "MailGeek"
        let code = SecItemAdd(q as CFDictionary,nil)
        guard code == errSecSuccess || code == errSecDuplicateItem else { throw MigrationIssue.keychain(code) }
    }
    let now = defaults.persistentDomain(forName:currentID) ?? [:]
    guard NSDictionary(dictionary:before).isEqual(to:now) else { throw MigrationIssue.changedDestination }
    // Solo dopo il trasferimento riuscito; la vecchia area delle preferenze resta intatta.
    if !original.isEmpty {
        var finished = plan.settings
        finished[MigrationPlan.completionKey] = true
        defaults.setPersistentDomain(finished,forName:currentID)
        guard defaults.synchronize() else { throw MigrationIssue.invalidSettings }
    }
    print("Trasferimento completato. Voci del Portachiavi copiate: \(count). Ora puoi aprire MailGeek.")
    if plan.credentialsToReview > 0 {
        print("Profili con server o utente gia' modificati: \(plan.credentialsToReview). Per questi reinserisci le password nella nuova app; gli originali sono conservati.")
    }
} catch {
    fputs("\(error.localizedDescription)\n",stderr)
    exit(1)
}
