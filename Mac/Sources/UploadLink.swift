import Foundation
import CryptoKit
import Security
#if canImport(AppKit)
import AppKit
#endif

// Richiesta di file tramite link. Nel testo si scrive [allegato]: all'invio il codice diventa
// l'indirizzo di una pagina esterna in cui il destinatario carica il documento e ottiene un
// link da incollare nella risposta. Il file non passa dalla posta.
struct UploadService {
    static let marker = "[allegato]"
    // Testo mostrato al posto dell'indirizzo nella versione HTML del messaggio.
    static let label = "carica il file"
    var address: String
    // Facoltativo. Serve solo se la pagina accetta esclusivamente link firmati: è lo stesso
    // segreto impostato sulla pagina.
    var secret = ""
    // Validità di un link firmato. Senza segreto il link non scade.
    var days = 30

    static func contains(_ text: String) -> Bool {
        text.range(of: marker, options: .caseInsensitive) != nil
    }

    func link(now: Date = Date()) throws -> String {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.allSatisfy({ (33...126).contains($0) }), value.rangeOfCharacter(from: CharacterSet(charactersIn: "<>\"\\")) == nil,
              let parts = URLComponents(string: value), let host = parts.host, validHost(host),
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              parts.user == nil, parts.fragment == nil else {
            throw MailError("Indirizzo della pagina di caricamento non valido: deve iniziare con https://")
        }
        guard !secret.isEmpty else { return value }
        // Formato verificato dalla pagina: dati in base64url, un punto, firma HMAC-SHA256 esadecimale.
        let json = "{\"exp\":\(Int(now.timeIntervalSince1970) + days * 86400)}"
        let payload = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let signature = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: SymmetricKey(data: Data(secret.utf8)))
            .map { String(format: "%02x", $0) }.joined()
        let token = (payload + "." + signature).replacingOccurrences(of: "=", with: "%3D")
        return value + (parts.query == nil ? "?" : "&") + "t=" + token
    }

    // Sostituisce ogni occorrenza del codice con lo stesso link.
    func apply(to body: String, now: Date = Date()) throws -> String {
        body.replacingOccurrences(of: Self.marker, with: try link(now: now), options: .caseInsensitive)
    }

    // Mette il link negli appunti, pronto da incollare in un altro programma.
    static func copy(_ link: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        #endif
    }

    // Il segreto sta nel Portachiavi, mai nelle preferenze.
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.gm.MailGeek",
         kSecAttrAccount as String: "pagina-di-caricamento"]
    }
    static func readSecret() throws -> String {
        var q = query, result: CFTypeRef?
        q[kSecReturnData as String] = true
        let code = SecItemCopyMatching(q as CFDictionary, &result)
        if code == errSecItemNotFound { return "" }
        guard code == errSecSuccess, let data = result as? Data else {
            throw Secrets.keychainFailure(code, action: "Lettura del segreto dal Portachiavi non riuscita")
        }
        return String(decoding: data, as: UTF8.self)
    }
    // Un segreto vuoto rimuove la voce.
    static func saveSecret(_ value: String) throws {
        if value.isEmpty {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else {
                throw Secrets.keychainFailure(code, action: "Rimozione del segreto dal Portachiavi non riuscita")
            }
            return
        }
        let values: [String: Any] = [kSecValueData as String: Data(value.utf8), kSecAttrLabel as String: "MailGeek"]
        var code = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if code == errSecItemNotFound { code = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
        guard code == errSecSuccess else {
            throw Secrets.keychainFailure(code, action: "Scrittura del segreto nel Portachiavi non riuscita")
        }
    }
}
