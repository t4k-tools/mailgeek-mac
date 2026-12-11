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
    @ViewState private var loading = false
    @ViewState private var problem: String?
    @ViewState private var retry = 0
    @ViewState private var requested = false
    @ViewState private var truncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !requested && !MessageLinks(mail).all.isEmpty {
                Button("Mostra conversazione") { requested = true }
            }
            if truncated { Text("Conversazione parziale: raggiunto il limite di ricerca.").font(.caption).foregroundStyle(.secondary) }
            if loading { Text("Ricerca della conversazione…").foregroundStyle(.secondary) }
            if let problem {
                Text(problem).foregroundStyle(.secondary)
                Button("Riprova a caricare la conversazione") { retry += 1 }
            }
            if !items.isEmpty {
                Divider()
                Text("Nella stessa conversazione").font(.headline)
                ForEach(items) { item in
                    ConversationMessage(store: store, profile: profile, item: item, reply: reply)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .task(id: [store.conversationRevision, retry, requested ? 1 : 0]) {
            guard requested && !MessageLinks(mail).all.isEmpty else { return }
            loading = true
            problem = nil
            do {
                let result = try await store.conversation(profile,mail:mail,folder:folder,uid:rowID,force:retry > 0)
                guard !Task.isCancelled else { return }
                items = result.items; truncated = result.truncated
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
    @ViewState private var expanded = false
    @ViewState private var content: ParsedMail?
    @ViewState private var problem: String?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let content {
                    if let formatted = content.html { HTMLMailView(content:formatted) }
                    else { Text(verbatim:content.text).textSelection(.enabled) }
                    Button("Rispondi a questo messaggio") { reply(content.letter) }
                } else if let problem { Text(problem) }
                else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        } label: {
            VStack(alignment: .leading) {
                Text(item.row.from).fontWeight(.medium)
                Text(item.row.date + " · " + IMAPFolder(name: item.folder).title).font(.caption).foregroundStyle(.secondary)
            }
        }.task(id: expanded) {
            guard expanded && content == nil else { return }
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
