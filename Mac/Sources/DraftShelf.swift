import Foundation
import UniformTypeIdentifiers

private final class DraftWriteGate {
    private let state = NSLock(), io = NSLock()
    private var revisions = [String:Int]()
    func reserve(_ key: String) -> Int {
        state.lock(); defer { state.unlock() }
        revisions[key,default:0] += 1; return revisions[key]!
    }
    func current(_ key: String, _ revision: Int) -> Bool {
        state.lock(); defer { state.unlock() }; return revisions[key] == revision
    }
    func write(_ key: String, revision: Int, _ action: () throws -> Void) throws -> Bool {
        io.lock(); defer { io.unlock() }
        guard current(key,revision) else { return false }
        try action(); return true
    }
}

struct DraftShelf {
    private static let writes = DraftWriteGate()
    let root: URL
    static var standard: Self {
        Self(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("MailGeek/Drafts",isDirectory:true))
    }
    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString,isDirectory:true) }
    private func prepare(_ id: UUID) throws -> URL {
        let dir = directory(id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        return dir
    }
    func load() throws -> (drafts: [Draft], unreadable: Int) {
        let directories: [URL]
        do {
            directories = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], 0)
        }
        let decoder = JSONDecoder()
        var drafts = [Draft](), unreadable = 0
        for dir in directories {
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            do {
                let data = try Data(contentsOf: dir.appendingPathComponent("draft.json"))
                let draft = try decoder.decode(Draft.self, from: data)
                guard draft.id == id else { throw MailError("Identificativo della bozza non valido.") }
                drafts.append(draft)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // Attachments can create a directory before the first draft save.
                continue
            } catch {
                unreadable += 1
            }
        }
        return (drafts.sorted { $0.modified > $1.modified }, unreadable)
    }
    private func key(_ id: UUID) -> String { root.standardizedFileURL.path + "/" + id.uuidString }
    func reserveWrite(_ id: UUID) -> Int { Self.writes.reserve(key(id)) }
    func isCurrent(_ id: UUID, revision: Int) -> Bool { Self.writes.current(key(id),revision) }
    func save(_ draft: Draft) throws { _ = try save(draft,revision:reserveWrite(draft.id)) }
    @discardableResult func save(_ draft: Draft, revision: Int) throws -> Bool {
        let encoded = try JSONEncoder().encode(draft)
        return try Self.writes.write(key(draft.id),revision:revision) {
            let dir = try prepare(draft.id), file = dir.appendingPathComponent("draft.json")
            let previous = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(Draft.self,from:$0) }
            try encoded.write(to:file,options:.atomic)
            for item in previous?.attachments ?? [] where !draft.attachments.contains(item) {
                try? removeAttachment(item,from:draft.id)
            }
        }
    }
    func attach(_ url: URL, to id: UUID) throws -> DraftAttachment {
        let info = try url.resourceValues(forKeys:[.isRegularFileKey])
        guard url.isFileURL, info.isRegularFile == true else { throw MailError("Scegli un file da allegare.") }
        let item = DraftAttachment(name:MailFile.safeName(url.lastPathComponent),type:UTType(filenameExtension:url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
        try FileManager.default.copyItem(at:url,to:prepare(id).appendingPathComponent(item.id.uuidString))
        return item
    }
    // Conserva una copia locale dell'allegato originale senza modificarne l'archivio.
    func attach(_ file: MailFile, to id: UUID) throws -> DraftAttachment {
        let item = DraftAttachment(name:MailFile.safeName(file.name),type:file.type)
        try file.bytes.write(to:prepare(id).appendingPathComponent(item.id.uuidString),options:.atomic)
        return item
    }
    func removeAttachment(_ file: DraftAttachment, from id: UUID) throws {
        try FileManager.default.removeItem(at:directory(id).appendingPathComponent(file.id.uuidString))
    }
    func files(_ draft: Draft) throws -> [MailFile] {
        try draft.attachments.map { item in
            MailFile(name:item.name,type:item.type,bytes:try Data(contentsOf:directory(draft.id).appendingPathComponent(item.id.uuidString)))
        }
    }
    func keepMessage(_ message: String, id: UUID) throws {
        try Data(message.utf8).write(to:prepare(id).appendingPathComponent("outgoing.eml"),options:.atomic)
    }
    func message(_ id: UUID) throws -> String {
        try String(contentsOf:directory(id).appendingPathComponent("outgoing.eml"),encoding:.utf8)
    }
    func remove(_ id: UUID) throws {
        let revision = reserveWrite(id)
        _ = try Self.writes.write(key(id),revision:revision) {
            let dir = directory(id)
            if FileManager.default.fileExists(atPath:dir.path) { try FileManager.default.removeItem(at:dir) }
        }
    }
}
