import SwiftUI

struct MailSidebar: View {
    @ObservedObject var store: Store
    let geek: Bool
    let compose: () -> Void
    let edit: (Profile?) -> Void
    let manage: () -> Void
    @ViewState private var expandedBranches = Set<Folder>()

    private var sky: Color { Color(red:0.83,green:0.89,blue:0.99) }
    private func row(_ title: String, icon: String, level: Int = 0, selected: Bool = false,
                     expanded: Bool? = nil, count: Int? = nil, server: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let expanded {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).frame(width: 10)
            } else if server {
                Color.clear.frame(width: 10, height: 1)
            }
            Image(systemName: icon).frame(width: 16)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if let count, count > 0 { Text(count.formatted()).font(.caption).monospacedDigit() }
        }
        .fontWeight(selected ? .semibold : .regular)
        .padding(.leading, CGFloat(min(level,4)) * 8 + 4)
        .padding(.trailing, 5).padding(.vertical, server ? (geek ? 7 : 5) : (geek ? 5 : 2))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if selected && geek { Capsule().fill(sky) } }
        .contentShape(Rectangle()).help(title)
    }

    private func leaf(_ title: String, icon: String, folder: Folder, level: Int, count: Int? = nil) -> some View {
        row(title,icon:icon,level:level,selected:store.folder == folder,count:count).tag(folder)
    }

    private func visibleNodes(_ nodes: [MailboxNode], account: UUID, level: Int = 1) -> [(node:MailboxNode,level:Int)] {
        nodes.flatMap { node in
            var rows = [(node:node,level:level)]
            if expandedBranches.contains(.mailbox(account,node.id)) {
                rows += visibleNodes(node.children, account:account, level:level+1)
            }
            return rows
        }
    }

    @ViewBuilder private func serverRow(_ node: MailboxNode, profile: Profile, level: Int) -> some View {
        let branch = Folder.mailbox(profile.id,node.id)
        let target = node.id.uppercased() == "INBOX" ? Folder.inbox(profile.id) : branch
        let icon = node.kind?.icon ?? "folder"
        if node.children.isEmpty {
            Button {
                if store.folder != target { store.select(target) }
            } label: {
                row(node.title,icon:icon,level:level,selected:store.folder == target,server:true)
            }.buttonStyle(.plain).tag(target)
        } else {
            Button {
                if expandedBranches.remove(branch) == nil {
                    expandedBranches.insert(branch)
                }
                if node.selectable && store.folder != target { store.select(target) }
            } label: {
                row(node.title,icon:icon,level:level,selected:node.selectable && store.folder == target,
                    expanded:expandedBranches.contains(branch),server:true)
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private func accountMailboxes(_ profile: Profile) -> some View {
        let sections = MailboxNode.sections(store.mailboxes[profile.id] ?? [IMAPFolder(name:"INBOX")])
        ForEach(sections.primary) { node in
            serverRow(node, profile:profile, level:1)
        }
        if !sections.personal.isEmpty {
            Divider()
            ForEach(visibleNodes(sections.personal,account:profile.id),id:\.node.id) { item in
                serverRow(item.node, profile:profile, level:item.level)
            }
        }
        if store.loadingMailboxes.contains(profile.id) {
            HStack(spacing:6) {
                ProgressView().controlSize(.small)
                Text("Caricamento cartelle…").font(.caption)
            }.padding(.leading,16)
        } else {
            if let issue = store.mailboxIssues[profile.id] {
                Label(issue,systemImage:"exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    .help(issue).padding(.leading,16)
            }
            Button {
                Task { await store.loadMailboxes(profile,force:true) }
            } label: {
                Label(store.mailboxIssues[profile.id] != nil ? "Riprova cartelle" :
                      store.mailboxes[profile.id] == nil ? "Carica cartelle" : "Aggiorna cartelle",
                      systemImage:"arrow.clockwise").font(.caption)
            }.buttonStyle(.borderless).padding(.leading,16)
        }
    }

    private func pencil(_ profile: Profile) -> some View {
        Button { edit(profile) } label: { Image(systemName:"pencil").frame(width:20,height:22) }
            .buttonStyle(.borderless).help("Modifica " + profile.displayName)
            .accessibilityLabel("Modifica " + profile.displayName)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if geek {
                Button(action:compose) { Label("Scrivi",systemImage:"pencil")
                    .font(.headline).padding(.horizontal,16).padding(.vertical,10)
                    .background(RoundedRectangle(cornerRadius:13).fill(Color(red:0.76,green:0.91,blue:1)))
                }.buttonStyle(.plain).padding(.leading,10).padding(.vertical,8).keyboardShortcut("n")
            }
            List(selection: Binding<Folder?>(get:{ store.folder },set:{ if let f = $0, f != store.folder { store.select(f) } })) {
                leaf("Arrivo unificato",icon:"tray.full",folder:.unified,level:0)
                leaf("Cerca in tutta la posta",icon:"magnifyingglass",folder:.globalSearch,level:0)
                Section("Archivio locale") {
                    leaf("Bozze locali",icon:"pencil.and.list.clipboard",folder:.drafts,level:0,count:store.drafts.count)
                    leaf("Tutti i messaggi",icon:"tray.2",folder:.archive(nil),level:0)
                    ForEach(store.groups,id:\.self) { group in
                        HStack(spacing:2) {
                            Button { store.toggleGroup(group) } label: {
                                row(group,icon:"folder",expanded:store.expandedGroups.contains(group))
                            }.buttonStyle(.plain)
                            let matches = store.profiles(forArchiveGroup:group)
                            if matches.count == 1, let p = matches.first { pencil(p) }
                            else if matches.count > 1 {
                                Menu {
                                    ForEach(matches) { p in Button(p.displayName) { edit(p) } }
                                } label: { Image(systemName:"pencil") }
                                .menuStyle(.borderlessButton).fixedSize().help("Scegli il profilo da modificare")
                            }
                        }
                        if store.expandedGroups.contains(group) {
                            ForEach(MailboxKind.local,id:\.self) { kind in
                                let target = kind == .all ? Folder.archive(group) : Folder.local(group,kind)
                                leaf(kind.rawValue,icon:kind.icon,folder:target,level:1,count:store.localRows(in:group,kind:kind).count)
                            }
                            ForEach(store.archivePaths.filter { path in
                                guard path.hasPrefix(group + "/") else { return false }
                                let suffix = String(path.dropFirst(group.count+1))
                                return !MailboxKind.local.contains(where:{ $0 == MailboxKind.named(suffix) })
                            },id:\.self) { path in
                                leaf(String(path.dropFirst(group.count+1)),icon:"folder",folder:.archive(path),level:1)
                            }
                        }
                    }
                }
                Section("Account di posta") {
                    Button(action:manage) { Label("Gestisci account…",systemImage:"person.crop.circle") }.buttonStyle(.plain)
                    ForEach(store.profiles) { p in
                        HStack(spacing:2) {
                            if !p.isDraft {
                                Button { store.toggleAccount(p) } label: {
                                    Image(systemName:store.expandedAccounts.contains(p.id) ? "chevron.down" : "chevron.right")
                                        .font(.system(size:9,weight:.semibold)).frame(width:12,height:24)
                                }.buttonStyle(.borderless).help("Apri o chiudi le cartelle")
                            }
                            Button { if p.isDraft { edit(p) } else { store.openAccount(p) } } label: {
                                row(p.displayName,icon:p.isDraft ? "doc" : "envelope")
                            }.buttonStyle(.plain)
                            pencil(p)
                        }.contextMenu { Button("Modifica profilo…") { edit(p) } }
                        if !p.isDraft && store.expandedAccounts.contains(p.id) {
                            if p.usesIMAP { accountMailboxes(p) }
                            else { leaf("Posta in arrivo",icon:MailboxKind.inbox.icon,folder:.inbox(p.id),level:1) }
                        }
                    }
                    Button { edit(nil) } label: { Label("Aggiungi profilo…",systemImage:"plus") }.buttonStyle(.plain)
                }
            }.listStyle(.sidebar).scrollContentBackground(geek ? .hidden : .automatic)
        }.background(geek ? Color(red:0.97,green:0.98,blue:1) : .clear)
         .task { await store.loadSidebarMailboxes() }
    }
}

struct AppearanceSwitch: View {
    @Binding var geek: Bool
    private func choice(_ name: String, lightGecko: Bool) -> some View {
        let selected = geek == lightGecko
        return Button {
            geek = lightGecko
        } label: {
            HStack(spacing:4) {
                Image("GeckoMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width:21,height:21)
                    .foregroundStyle(lightGecko ? Color.white : .black)
                    .padding(2).background(Circle().fill(lightGecko ? Color(red:0.1,green:0.32,blue:0.35) : Color(white:0.88)))
                Text(name).font(.system(size:12, weight:selected ? .semibold : .regular))
            }.padding(.horizontal,5).padding(.vertical,2)
             .background { if selected { Capsule().fill(Color.primary.opacity(0.13)) } }
        }.buttonStyle(.plain).accessibilityLabel("Visualizzazione " + name)
         .accessibilityAddTraits(selected ? .isSelected : []).help("Visualizzazione " + name)
    }
    var body: some View {
        HStack(spacing:2) { choice("Dark",lightGecko:false); choice("Geek",lightGecko:true) }.fixedSize()
    }
}
