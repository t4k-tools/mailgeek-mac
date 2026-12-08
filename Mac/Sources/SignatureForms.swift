import SwiftUI
import AppKit

func chooseSignatureFile() -> URL? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.plainText]
    panel.title = "Apri una firma di testo"
    return panel.runModal() == .OK ? panel.url : nil
}

struct SignaturesForm: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState private var editing: MailSignature?
    @ViewState private var removing: MailSignature?
    @ViewState private var problem = ""

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Firme di posta").font(.title2.bold())
            if store.signatures.isEmpty {
                Text("Crea una firma o importala da un file di testo.").foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                List(store.signatures) { signature in
                    HStack {
                        Button { editing = signature } label: {
                            VStack(alignment:.leading) {
                                Text(signature.name).fontWeight(.semibold)
                                let names = store.profiles.filter { $0.signatureID == signature.id }.map(\.displayName)
                                Text(names.isEmpty ? "Nessun profilo associato" : names.joined(separator:", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button { removing = signature } label: { Image(systemName:"trash") }
                            .buttonStyle(.borderless).help("Elimina firma")
                    }
                }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Nuova firma…") { editing = MailSignature() }
                Button("Importa .txt…") {
                    guard let url = chooseSignatureFile() else { return }
                    do { editing = MailSignature(name:url.deletingPathExtension().lastPathComponent,text:try MailSignature.text(from:url)) }
                    catch { problem = error.localizedDescription }
                }
                Spacer()
                Button("Chiudi") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width:475,height:335)
        .sheet(item:$editing) { value in SignatureEditor(store:store,value:value) }
        .confirmationDialog("Eliminare la firma anche dai profili associati?",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { value in
            Button("Elimina " + value.name,role:.destructive) {
                do { try store.deleteSignature(value.id) } catch { problem = error.localizedDescription }
            }
            Button("Annulla",role:.cancel) {}
        }
    }
}

private struct SignatureEditor: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState var value: MailSignature
    @ViewState private var problem = ""
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Firma di posta").font(.title2.bold())
            TextField("Nome della firma",text:$value.name)
            TextEditor(text:$value.text).font(.body).border(Color.secondary.opacity(0.35))
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salva") {
                    do { try store.saveSignature(value); dismiss() }
                    catch { problem = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:445,height:300)
    }
}
