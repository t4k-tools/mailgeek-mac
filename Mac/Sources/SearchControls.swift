import SwiftUI

struct SearchControls: View {
    @ObservedObject var store: Store
    @ViewState private var filters = false
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            TextField("Testo, oggetto o indirizzo",text:$store.query.text).textFieldStyle(.roundedBorder).onSubmit(store.submitSearch)
            HStack {
                Button("Filtri…") { filters.toggle() }.popover(isPresented:$filters) {
                    VStack(alignment:.leading,spacing:10) {
                        Picker("Account",selection:$store.query.account) {
                            Text("Tutti").tag(Optional<UUID>.none)
                            ForEach(store.profiles.filter { !$0.isDraft }) { p in
                                Text(p.displayName).tag(Optional(p.id))
                            }
                        }
                        TextField("Mittente",text:$store.query.sender)
                        day("Dal",value:$store.query.since)
                        day("Al",value:$store.query.through)
                        Toggle("Con allegati",isOn:$store.query.attachmentsOnly)
                        HStack {
                            Button("Azzera") { store.query = MailSearch() }
                            Spacer()
                            Button("Cerca") { filters = false; store.submitSearch() }.keyboardShortcut(.defaultAction)
                        }
                    }.frame(width:285).padding()
                }
                Spacer()
                Button("Cerca",action:store.submitSearch)
            }
        }
    }
    private func day(_ title: String, value: Binding<Date?>) -> some View {
        HStack {
            Toggle(title,isOn:Binding(get:{value.wrappedValue != nil},set:{value.wrappedValue = $0 ? Date() : nil}))
            if value.wrappedValue != nil {
                DatePicker(title,selection:Binding(get:{value.wrappedValue ?? Date()},set:{value.wrappedValue = $0}),displayedComponents:.date).labelsHidden()
            }
        }
    }
}
