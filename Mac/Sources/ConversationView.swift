import SwiftUI

struct ConversationSelection: Hashable {
    let profile: UUID
    let folder: String
    let row: String
}

struct ConversationView: View {
    @ObservedObject var store: Store
    let profile: Profile
    let mail: Letter
    let folder: String
    let rowID: String
    let reply: (Letter) -> Void
    @ViewState private var items = [ConversationItem]()
    @ViewState private var selected: ConversationItem.ID?
    @ViewState private var loading = false
    @ViewState private var problem: String?
    @ViewState private var retry = 0
    @ViewState private var truncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nella stessa conversazione").font(.headline)
                if truncated { Text("Conversazione parziale: raggiunto il limite di ricerca.").font(.caption).foregroundStyle(.secondary) }
                if loading { Text("Ricerca della conversazione…").foregroundStyle(.secondary) }
                if let problem {
                    Text(problem).foregroundStyle(.secondary)
                    Button("Riprova a caricare la conversazione") { retry += 1 }
                } else if items.isEmpty && !loading {
                    Text("Nessun altro messaggio trovato.").foregroundStyle(.secondary)
                }
            }.padding(12)
            if !items.isEmpty {
                List(items, selection: $selected) { item in
                    VStack(alignment: .leading) {
                        Text(item.row.from).fontWeight(.medium)
                        Text(item.row.date + " · " + IMAPFolder(name: item.folder).title).font(.caption).foregroundStyle(.secondary)
                    }.tag(item.id)
                }.frame(maxHeight: selected == nil ? .infinity : 128)
                if let item = items.first(where: { $0.id == selected }) {
                    Divider()
                    ConversationMessage(store: store, profile: profile, item: item, reply: reply).id(item.id)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: [store.conversationRevision, retry]) {
            loading = true
            problem = nil
            do {
                let result = try await store.conversation(profile,mail:mail,folder:folder,uid:rowID,force:retry > 0)
                guard !Task.isCancelled else { return }
                items = result.items
                truncated = result.truncated
                if !items.contains(where: { $0.id == selected }) { selected = nil }
            } catch {
                guard !Task.isCancelled else { return }
                problem = "Lettura della conversazione: " + error.localizedDescription
            }
            loading = false
        }
    }
}

private struct ConversationMessage: View {
    @ObservedObject var store: Store
    let profile: Profile
    let item: ConversationItem
    let reply: (Letter) -> Void
    @ViewState private var content: ParsedMail?
    @ViewState private var problem: String?
    @ViewState private var retry = 0

    var body: some View {
        Group {
            if let content {
                VStack(alignment: .leading, spacing: 0) {
                    let subject = content.letter["subject"]
                    MailMessageView(mail: content.letter, subject: subject.isEmpty ? "(Senza oggetto)" : subject,
                                    text: content.text, formatted: content.html, linkedText: content.linkedText)
                    Divider()
                    Button("Rispondi a questo messaggio") { reply(content.letter) }.padding(10)
                }
            } else if let problem {
                VStack(spacing: 8) {
                    Text(problem)
                    Button("Riprova a leggere il messaggio") { retry += 1 }
                }.padding()
            } else { ProgressView().controlSize(.small) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: retry) {
            problem = nil
            do {
                let loaded = try await store.conversationContent(profile,item:item)
                if !Task.isCancelled { content = loaded }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
