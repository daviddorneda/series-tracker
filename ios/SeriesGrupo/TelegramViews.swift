import SwiftUI

/// Pantalla "Telegram" (Ajustes → Telegram): conexión con tu cuenta y sincronización del grupo.
struct TelegramView: View {
    @EnvironmentObject var tg: TelegramService
    @State private var apiId = ""
    @State private var apiHash = ""
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""

    var body: some View {
        Form {
            switch tg.stage {
            case .idle, .needCredentials:
                credentials
            case .starting:
                Section { HStack { ProgressView(); Text("Conectando con Telegram…").padding(.leading, 8) } }
            case .needPhone:
                Section {
                    TextField("+34600000000", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    Button("Enviar código") { tg.submitPhone(phone) }
                        .disabled(phone.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Tu número de teléfono")
                } footer: {
                    Text("En formato internacional. Telegram te enviará un código a tu otra sesión o por SMS.")
                }
            case .needCode:
                Section("Código de Telegram") {
                    TextField("Código", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                    Button("Confirmar") { tg.submitCode(code) }
                        .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            case .needPassword:
                Section {
                    SecureField("Contraseña", text: $password)
                    Button("Confirmar") { tg.submitPassword(password) }
                        .disabled(password.isEmpty)
                } header: {
                    Text("Verificación en dos pasos")
                } footer: {
                    Text("La contraseña de tu cuenta de Telegram.")
                }
            case .ready:
                ready
            case .failed:
                Section { Text("No se pudo continuar.").foregroundStyle(.secondary) }
            }

            if let m = tg.message {
                Section { Text(m).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Telegram")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: pasos

    private var credentials: some View {
        Section {
            TextField("API ID", text: $apiId).keyboardType(.numberPad)
            SecureField("API hash", text: $apiHash)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Guardar y conectar") {
                tg.saveCredentials(apiId: apiId, apiHash: apiHash)
                apiHash = ""
            }
            .disabled(apiId.isEmpty || apiHash.isEmpty)
        } header: {
            Text("Credenciales de Telegram")
        } footer: {
            Text("Son gratis y personales: entra en my.telegram.org con tu número → API development tools → crea una aplicación (el nombre da igual) y copia el api_id y el api_hash. Se guardan solo en este iPhone.")
        }
    }

    @ViewBuilder
    private var ready: some View {
        Section("Grupo") {
            if tg.forumChats.isEmpty {
                Text("No se encontró ningún grupo con temas en tu cuenta.").foregroundStyle(.secondary)
            } else {
                Picker("Grupo con temas", selection: Binding(
                    get: { tg.chatId ?? 0 },
                    set: { tg.select(chat: $0) }
                )) {
                    if tg.chatId == nil { Text("Elige uno").tag(Int64(0)) }
                    ForEach(tg.forumChats) { c in Text(c.title).tag(c.id) }
                }
            }
        }

        Section {
            Button(tg.syncedAt == nil ? "Leer el grupo ahora" : "Volver a leer todo el grupo") {
                Task { await tg.sync(full: true) }
            }
            .disabled(tg.chatId == nil || tg.isSyncing)
            if tg.isSyncing {
                HStack { ProgressView(); Text(tg.progress).font(.footnote).padding(.leading, 8) }
            }
            if tg.syncedAt != nil {
                LabeledContent("Archivos leídos", value: "\(tg.fileCount)")
                LabeledContent("Temas", value: "\(tg.topicCount)")
                LabeledContent("Última lectura", value: tg.syncedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
            }
        } header: {
            Text("Sincronización")
        } footer: {
            Text("La primera lectura tarda un poco (el grupo tiene miles de archivos). Después la app se pone al día sola al abrirla, y con ella abierta ve los archivos nuevos o borrados al momento.")
        }

        Section {
            Button("Preparar exportación del grupo") { Task { await tg.prepareExport() } }
                .disabled(tg.chatId == nil || tg.isSyncing || tg.isExporting)
            if tg.isExporting {
                HStack { ProgressView(); Text(tg.progress.isEmpty ? "Preparando…" : tg.progress).font(.footnote).padding(.leading, 8) }
            }
            if let url = tg.exportURL {
                ShareLink(item: url) { Label("Compartir el fichero (JSON)", systemImage: "square.and.arrow.up") }
            }
        } header: {
            Text("Exportar")
        } footer: {
            Text("Genera un JSON con todos los temas, el nombre de los archivos de cada tema y los mensajes del tema Índice, para revisarlo fuera de la app.")
        }

        Section {
            Button("Cerrar sesión de Telegram", role: .destructive) { tg.logOut() }
        } footer: {
            Text("Tampoco pasa nada si no la cierras: puedes ver y cerrar esta sesión desde Telegram → Ajustes → Dispositivos.")
        }
    }
}
