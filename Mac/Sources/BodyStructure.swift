import Foundation

// Legge la struttura MIME IMAP senza confondere i parametri del corpo con file allegati.
enum BodyStructure {
    private indirect enum Value {
        case atom(String), list([Value]), null
        var text: String? { if case .atom(let s) = self { return s }; return nil }
        var items: [Value]? { if case .list(let a) = self { return a }; return nil }
    }
    private struct Parser {
        let chars: [Character]
        var offset = 0
        var literals: ArraySlice<Data>
        // Limita la profondità e legge stringhe quotate, atomi e valori literal.
        mutating func value(depth: Int = 0) -> Value? {
            guard depth < 40 else { return nil }
            while offset < chars.count && chars[offset].isWhitespace { offset += 1 }
            guard offset < chars.count else { return nil }
            let first = chars[offset]; offset += 1
            if first == "(" {
                var values = [Value]()
                while offset < chars.count {
                    while offset < chars.count && chars[offset].isWhitespace { offset += 1 }
                    guard offset < chars.count else { return nil }
                    if chars[offset] == ")" { offset += 1; return .list(values) }
                    guard let next = value(depth:depth+1) else { return nil }
                    values.append(next)
                }
                return nil
            }
            if first == "\"" {
                var result = "", escaped = false
                while offset < chars.count {
                    let c = chars[offset]; offset += 1
                    if escaped { result.append(c); escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { return .atom(result) }
                    else { result.append(c) }
                }
                return nil
            }
            if first == "{" {
                let begin = offset
                while offset < chars.count && chars[offset].isNumber { offset += 1 }
                guard let length = Int(String(chars[begin..<offset])) else { return nil }
                if offset < chars.count && chars[offset] == "+" { offset += 1 }
                guard offset < chars.count && chars[offset] == "}", let data = literals.popFirst(), data.count == length else { return nil }
                offset += 1
                return .atom(legacyText(data))
            }
            guard first != ")" else { return nil }
            var result = String(first)
            while offset < chars.count && !chars[offset].isWhitespace && chars[offset] != ")" && chars[offset] != "(" {
                result.append(chars[offset]); offset += 1
            }
            return result.uppercased() == "NIL" ? .null : .atom(result)
        }
    }
    // I literal sono solo quelli che seguono BODYSTRUCTURE nella risposta FETCH.
    static func hasAttachments(_ source: String, literals: [Data] = []) -> Bool? {
        var parser = Parser(chars:Array(source),literals:literals[...])
        guard let value = parser.value(), value.items != nil else { return nil }
        return attached(value)
    }
    private static func named(_ parameters: Value?) -> Bool {
        guard let values = parameters?.items else { return false }
        return stride(from:0,to:values.count,by:2).contains { i in
            guard i+1 < values.count, let key = values[i].text?.uppercased(), values[i+1].text != nil else { return false }
            return ["NAME","FILENAME"].contains { key == $0 || key.hasPrefix($0+"*") }
        }
    }
    // Gli indici rispettano BODYSTRUCTURE (RFC 3501, sezione 7.4.2).
    private static func attached(_ value: Value, related: Bool = false) -> Bool {
        guard let fields = value.items, !fields.isEmpty else { return false }
        func at(_ index: Int) -> Value? { index < fields.count ? fields[index] : nil }
        let children = fields.prefix { $0.items != nil }.count
        let multipart = children > 0
        let type = fields[0].text?.uppercased() ?? ""
        let subtype = at(1)?.text?.uppercased() ?? ""
        let dispositionIndex = multipart ? children+2 : (type == "TEXT" ? 9 : (type == "MESSAGE" && subtype == "RFC822" ? 11 : 8))
        let disposition = at(dispositionIndex)?.items
        let role = disposition?.first?.text?.uppercased()
        let explicit = role == "ATTACHMENT"
        let parameters = at(multipart ? children+1 : 2)
        let hasName = named(parameters) || named(disposition.flatMap { $0.count > 1 ? $0[1] : nil })
        if type == "IMAGE", !explicit {
            // Dentro multipart/related è una risorsa del corpo HTML. Fuori, una foto «inline»
            // con nome file e senza Content-ID (Apple Mail, iPhone) è un allegato vero.
            let identified = at(3)?.text != nil
            if identified || (role == "INLINE" && (related || !hasName)) { return false }
        }
        if explicit || hasName { return true }
        if multipart {
            let inside = at(children)?.text?.uppercased() == "RELATED"
            return fields.prefix(children).contains { attached($0,related:inside) }
        }
        return !type.isEmpty && type != "TEXT"
    }
}
