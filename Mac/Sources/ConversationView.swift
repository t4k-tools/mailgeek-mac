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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
        .task(id: [store.conversationRevision, retry]) {
            guard !MessageLinks(mail).all.isEmpty else { return }
            loading = true
            problem = nil
            let folders = store.conversationFolders(for: profile)
            do {
                let matches = try await store.withIMAP(profile) { client in
                    try client.related(to: mail, folders: folders, sourceFolder: folder, sourceID: rowID)
                }
                guard !Task.isCancelled else { return }
                items = matches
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
    @ViewState private var formatted: HTMLMail?
    @ViewState private var mail: Letter?
    @ViewState private var problem: String?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let mail {
                    if let formatted { HTMLMailView(content:formatted) }
                    else { Text(verbatim: mail.body).textSelection(.enabled) }
                    Button("Rispondi a questo messaggio") { reply(mail) }
                } else if let problem { Text(problem) }
                else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        } label: {
            VStack(alignment: .leading) {
                Text(item.row.from).fontWeight(.medium)
                Text(item.row.date + " · " + IMAPFolder(name: item.folder).title).font(.caption).foregroundStyle(.secondary)
            }
        }.task(id: expanded) {
            guard expanded && mail == nil else { return }
            problem = nil
            do {
                let loaded = try await store.withIMAP(profile) { client in
                    let letter = Letter(try client.read(item.row.id, folder: item.folder))
                    return (letter,letter.formattedBody)
                }
                if !Task.isCancelled { mail = loaded.0; formatted = loaded.1 }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
