import SwiftUI

struct OthersView: View {
    @EnvironmentObject var store: CatalogStore
    @State private var search = ""

    private var rows: [OtherTopic] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return store.others.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List(rows) { o in
                VStack(alignment: .leading, spacing: 3) {
                    Text(o.title).font(.body.weight(.semibold))
                    Text("\(o.fileCount) archivos · \(String(format: "%.1f", o.sizeGb)) GB · actividad \(fmtDate(o.lastActivity) ?? "—")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Películas y sagas (\(rows.count))")
            .searchable(text: $search, prompt: "Buscar")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: CatalogStore
    @State private var key = ""
    @State private var ghToken = ""
    @State private var ghRepo = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("TMDB") {
                    SecureField(store.hasKey ? "Clave guardada (escribe para cambiarla)" : "API key (v3) o token (v4)", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Guardar y actualizar") {
                        store.saveKey(key)
                        key = ""
                        Task { await store.refresh() }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section {
                    NavigationLink {
                        TelegramView()
                    } label: {
                        Label("Telegram", systemImage: "paperplane")
                    }
                } footer: {
                    Text("Lee el grupo con tu cuenta para ver al momento las temporadas nuevas.")
                }

                Section("Estado") {
                    LabeledContent("Series", value: "\(store.entries.count)")
                    LabeledContent("Última consulta a TMDB",
                                   value: store.syncedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Nunca")
                    if store.isRefreshing {
                        ProgressView(value: Double(store.done), total: Double(max(store.total, 1)))
                        Text("\(store.done) / \(store.total)").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let m = store.errorMessage {
                        Text(m).font(.footnote).foregroundStyle(.red)
                    }
                    Button("Actualizar ahora") { Task { await store.refresh() } }
                        .disabled(store.isRefreshing || !store.hasKey)
                }

                Section {
                    SecureField(store.hasGitHub ? "Token guardado (escribe para cambiarlo)" : "Token de GitHub", text: $ghToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("usuario/repositorio", text: $ghRepo)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Guardar") {
                        store.saveGitHub(token: ghToken, repo: ghRepo)
                        ghToken = ""
                    }
                    Button("Enviar todas mis fichas elegidas") { Task { await store.pushAllManual() } }
                        .disabled(!store.hasGitHub)
                    if store.pendingCount > 0 {
                        Text("Pendientes de enviar: \(store.pendingCount)").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let m = store.githubStatus {
                        Text(m).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("GitHub (opcional)")
                } footer: {
                    Text("Con un token de acceso limitado a este repositorio (permiso Contents: lectura y escritura), las fichas que corrijas aquí se guardan también en overrides.json y la web las usa.")
                }

                Section("Datos del grupo") {
                    LabeledContent("Copia del export", value: fmtDate(store.groupDate) ?? "—")
                    Text("Esta versión usa una copia del export de Telegram incluida en la app. La lectura directa del grupo con tu cuenta llega en la siguiente tanda.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ajustes")
            .onAppear { if ghRepo.isEmpty { ghRepo = store.githubRepo } }
        }
    }
}
