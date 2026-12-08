import Foundation
import TDLibKit

// Lee el grupo de Telegram con TU cuenta (TDLib, la librería oficial) y mantiene el catálogo.
// Este fichero es el único que importa TDLibKit; las pantallas solo usan los tipos simples de abajo.

struct ForumChat: Identifiable, Hashable {
    let id: Int64
    let title: String
}

private struct TGState: Codable {
    var chatId: Int64?
    var topics: [TopicRec] = []
    var files: [IndexedFile] = []
    var tvdbTopics: [Int] = []
    var syncedAt: Foundation.Date?
    var fullSyncAt: Foundation.Date?
}

// Estructura del fichero que se exporta (JSON legible, para revisar el grupo fuera de la app).
private struct ExportFile: Encodable {
    var name: String
    var size: Int64
    var date: String
}

private struct ExportTopic: Encodable {
    var id: Int
    var name: String
    var created: String
    var fileCount: Int
    var files: [ExportFile]
}

private struct ExportIndexMessage: Encodable {
    var date: String
    var text: String
}

private struct ExportDoc: Encodable {
    var exportedAt: String
    var chatId: Int64
    var topicCount: Int
    var fileCount: Int
    var topics: [ExportTopic]
    var indexTopic: String?
    var indexMessages: [ExportIndexMessage]
}

@MainActor
final class TelegramService: ObservableObject {
    enum Stage: Equatable {
        case idle, needCredentials, starting, needPhone, needCode, needPassword, ready, failed
    }

    @Published private(set) var stage: Stage = .idle
    @Published var message: String?
    @Published private(set) var forumChats: [ForumChat] = []
    @Published private(set) var chatId: Int64?
    @Published private(set) var isSyncing = false
    @Published private(set) var progress = ""
    @Published private(set) var syncedAt: Foundation.Date?
    @Published private(set) var fileCount = 0
    @Published private(set) var topicCount = 0
    @Published private(set) var hasCredentials: Bool
    @Published private(set) var exportURL: URL?
    @Published private(set) var isExporting = false

    private var manager: TDLibClientManager?
    private var client: TDLibClient?
    private var state = TGState()
    private var onGroup: ((GroupFile) -> Void)?
    private var rebuildTask: Task<Void, Never>?
    private let stateURL: URL
    private let dbPath: String

    private static let idKey = "tg_api_id"
    private static let hashKey = "tg_api_hash"

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stateURL = dir.appendingPathComponent("telegram_state.json")
        dbPath = dir.appendingPathComponent("tdlib").path
        let d = UserDefaults.standard
        hasCredentials = d.integer(forKey: Self.idKey) > 0 && !(d.string(forKey: Self.hashKey) ?? "").isEmpty
        loadState()
    }

    // MARK: arranque

    /// Conecta el servicio con el catálogo y arranca TDLib si ya hay credenciales.
    func attach(_ store: CatalogStore) {
        onGroup = { [weak store] g in store?.applyGroup(g) }
        if client == nil { startIfConfigured() }
    }

    func saveCredentials(apiId: String, apiHash: String) {
        guard let id = Int(apiId.trimmingCharacters(in: .whitespaces)), id > 0 else {
            message = "El API ID debe ser un número."; return
        }
        let h = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.count >= 16 else { message = "El API hash no parece correcto."; return }
        UserDefaults.standard.set(id, forKey: Self.idKey)
        UserDefaults.standard.set(h, forKey: Self.hashKey)
        hasCredentials = true
        message = nil
        startIfConfigured()
    }

    private func startIfConfigured() {
        guard client == nil else { return }
        guard hasCredentials else { stage = .needCredentials; return }
        stage = .starting
        let m = TDLibClientManager()
        manager = m
        client = m.createClient(updateHandler: { [weak self] data, c in
            guard let update = try? c.decoder.decode(Update.self, from: data) else { return }
            Task { @MainActor [weak self] in self?.handle(update) }
        })
    }

    // MARK: actualizaciones de TDLib

    private func handle(_ update: Update) {
        switch update {
        case .updateAuthorizationState(let u):
            handleAuth(u.authorizationState)
        case .updateNewMessage(let u):
            liveAdd(u.message)
        case .updateDeleteMessages(let u):
            if u.isPermanent { liveDelete(chatId: u.chatId, ids: u.messageIds) }
        default:
            break
        }
    }

    private func handleAuth(_ s: AuthorizationState) {
        switch s {
        case .authorizationStateWaitTdlibParameters:
            Task { await setParameters() }
        case .authorizationStateWaitPhoneNumber:
            stage = .needPhone
        case .authorizationStateWaitCode:
            stage = .needCode
        case .authorizationStateWaitPassword:
            stage = .needPassword
        case .authorizationStateReady:
            stage = .ready
            message = nil
            Task { await onReady() }
        case .authorizationStateLoggingOut, .authorizationStateClosing, .authorizationStateClosed:
            break
        default:
            stage = .failed
            message = "Telegram pide un paso que la app aún no soporta (correo de verificación o registro)."
        }
    }

    private func setParameters() async {
        guard let client else { return }
        let d = UserDefaults.standard
        do {
            _ = try await client.setTdlibParameters(
                apiHash: d.string(forKey: Self.hashKey),
                apiId: d.integer(forKey: Self.idKey),
                applicationVersion: "1.0",
                databaseDirectory: dbPath,
                databaseEncryptionKey: Data(),
                deviceModel: "iPhone",
                filesDirectory: "",
                systemLanguageCode: "es",
                systemVersion: "",
                useChatInfoDatabase: true,
                useFileDatabase: false,
                useMessageDatabase: true,
                useSecretChats: false,
                useTestDc: false)
        } catch {
            fail(error)
        }
    }

    // MARK: login (pantallas)

    func submitPhone(_ phone: String) {
        run { [self] in
            guard let c = client else { return }
            _ = try await c.setAuthenticationPhoneNumber(phoneNumber: phone.trimmingCharacters(in: .whitespaces), settings: nil)
        }
    }

    func submitCode(_ code: String) {
        run { [self] in
            guard let c = client else { return }
            _ = try await c.checkAuthenticationCode(code: code.trimmingCharacters(in: .whitespaces))
        }
    }

    func submitPassword(_ password: String) {
        run { [self] in
            guard let c = client else { return }
            _ = try await c.checkAuthenticationPassword(password: password)
        }
    }

    func logOut() {
        run { [self] in
            guard let c = client else { return }
            _ = try await c.logOut()
            state = TGState()
            saveState()
            forumChats = []
            chatId = nil
            fileCount = 0
            topicCount = 0
            syncedAt = nil
            stage = .idle
            message = "Sesión cerrada. Reinicia la app para volver a conectar."
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        message = nil
        Task {
            do { try await work() } catch { fail(error) }
        }
    }

    private func fail(_ error: Swift.Error) {
        if let e = error as? TDLibKit.Error { message = e.message } else { message = error.localizedDescription }
    }

    // MARK: elegir grupo

    private func onReady() async {
        await discoverChats()
        if let id = state.chatId { chatId = id }
        publishCounts()
        // Con el grupo ya elegido, se pone al día sola al abrir la app.
        if chatId != nil, state.syncedAt != nil { await sync(full: needsFullSync()) }
    }

    private func discoverChats() async {
        guard let client else { return }
        do { _ = try await client.loadChats(chatList: .chatListMain, limit: 200) } catch { /* 404: ya estaban todos cargados */ }
        guard let chats = try? await client.getChats(chatList: .chatListMain, limit: 200) else { return }
        var out: [ForumChat] = []
        for id in chats.chatIds {
            guard let chat = try? await client.getChat(chatId: id),
                  case .chatTypeSupergroup(let sg) = chat.type, !sg.isChannel,
                  let s = try? await client.getSupergroup(supergroupId: sg.supergroupId), s.isForum
            else { continue }
            out.append(ForumChat(id: id, title: chat.title))
        }
        forumChats = out
        if state.chatId == nil, out.count == 1 { select(chat: out[0].id) }
    }

    func select(chat id: Int64) {
        state.chatId = id
        chatId = id
        saveState()
    }

    // MARK: sincronización

    private func needsFullSync() -> Bool {
        guard let f = state.fullSyncAt else { return true }
        return Foundation.Date().timeIntervalSince(f) > 7 * 24 * 3600      // los borrados se corrigen cada semana
    }

    /// full: lee todo el grupo desde cero. Si no: solo lo nuevo desde la última vez.
    func sync(full: Bool = true) async {
        guard let client, let chat = chatId, !isSyncing else { return }
        isSyncing = true
        message = nil
        defer { isSyncing = false; progress = "" }
        do {
            progress = "Leyendo temas…"
            let topics = try await loadTopics(client, chat)

            var found: [Int64: IndexedFile] = full ? [:] : Dictionary(state.files.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for (label, filter) in [("documentos", SearchMessagesFilter.searchMessagesFilterDocument),
                                    ("vídeos", SearchMessagesFilter.searchMessagesFilterVideo)] {
                try await scan(client, chat, filter: filter, label: label, stopAtKnown: !full, into: &found)
            }

            progress = "Buscando marcas de TVDB…"
            var tvdb = Set(state.tvdbTopics)
            for q in ["tvdb", "thetvdb"] { tvdb.formUnion(try await topicsMentioning(client, chat, q)) }

            state.topics = Array(topics.values)
            state.files = Array(found.values)
            state.tvdbTopics = Array(tvdb)
            state.syncedAt = Foundation.Date()
            if full { state.fullSyncAt = Foundation.Date() }
            saveState()
            publishCounts()
            rebuildAndPublish()
        } catch {
            fail(error)
        }
    }

    private func loadTopics(_ client: TDLibClient, _ chat: Int64) async throws -> [Int: TopicRec] {
        var found: [Int: TopicRec] = [:]
        var offDate = 0, offTopic = 0
        var offMsg: Int64 = 0
        while true {
            let r = try await client.getForumTopics(chatId: chat, excludeClosed: nil, excludeOpen: nil,
                                                    iconCustomEmojiId: nil, limit: 100, offsetDate: offDate,
                                                    offsetForumTopicId: offTopic, offsetMessageId: offMsg, query: "")
            if r.topics.isEmpty { break }
            let before = found.count
            for t in r.topics {
                let i = t.info
                found[i.forumTopicId] = TopicRec(id: i.forumTopicId, name: i.name, created: i.creationDate, isGeneral: i.isGeneral)
            }
            if found.count == before { break }      // sin avance: evita bucles
            if r.nextOffsetDate == 0 && r.nextOffsetForumTopicId == 0 && r.nextOffsetMessageId == 0 { break }
            offDate = r.nextOffsetDate; offTopic = r.nextOffsetForumTopicId; offMsg = r.nextOffsetMessageId
        }
        return found
    }

    private func scan(_ client: TDLibClient, _ chat: Int64, filter: SearchMessagesFilter, label: String,
                      stopAtKnown: Bool, into found: inout [Int64: IndexedFile]) async throws {
        var from: Int64 = 0
        var seen = 0
        while true {
            let res = try await client.searchChatMessages(chatId: chat, filter: filter, fromMessageId: from,
                                                          limit: 100, offset: 0, query: "", senderId: nil, topicId: nil)
            if res.messages.isEmpty { break }
            var sawNew = false
            for m in res.messages {
                seen += 1
                guard let f = Self.indexed(m) else { continue }
                if found[f.id] == nil { sawNew = true }
                found[f.id] = f
            }
            progress = "Leyendo \(label): \(seen) de \(res.totalCount)"
            from = res.nextFromMessageId
            if from == 0 { break }
            if stopAtKnown && !sawNew { break }
        }
    }

    private func topicsMentioning(_ client: TDLibClient, _ chat: Int64, _ text: String) async throws -> Set<Int> {
        var out = Set<Int>()
        var from: Int64 = 0
        while true {
            let res = try await client.searchChatMessages(chatId: chat, filter: nil, fromMessageId: from,
                                                          limit: 100, offset: 0, query: text, senderId: nil, topicId: nil)
            if res.messages.isEmpty { break }
            for m in res.messages {
                if case .messageTopicForum(let t)? = m.topicId { out.insert(t.forumTopicId) }
            }
            from = res.nextFromMessageId
            if from == 0 { break }
        }
        return out
    }

    private static func indexed(_ m: Message) -> IndexedFile? {
        guard case .messageTopicForum(let t)? = m.topicId else { return nil }
        let name: String
        let size: Int64
        switch m.content {
        case .messageDocument(let d):
            name = d.document.fileName
            size = d.document.document.size
        case .messageVideo(let v):
            name = v.video.fileName
            size = v.video.video.size
        default:
            return nil
        }
        let se = GroupBuilder.seasonOf(name)
        return IndexedFile(id: m.id, topic: t.forumTopicId, name: name, size: size, date: m.date,
                           season: se?.0, episode: se?.1)
    }

    // MARK: exportar el grupo

    /// Genera un JSON con los temas, los archivos de cada tema y los mensajes del tema "Índice".
    func prepareExport() async {
        guard let client, let chat = chatId, !isExporting else { return }
        isExporting = true
        exportURL = nil
        message = nil
        defer { isExporting = false; progress = "" }
        do {
            if state.syncedAt == nil { await sync(full: true) }
            progress = "Leyendo el índice…"
            let topics = Dictionary(state.topics.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

            var indexName: String?
            var indexMessages: [ExportIndexMessage] = []
            if let idx = state.topics.first(where: { GroupBuilder.plain($0.name).contains("ndice") }) {
                indexName = idx.name
                var from: Int64 = 0
                while true {
                    let res = try await client.searchChatMessages(
                        chatId: chat, filter: nil, fromMessageId: from, limit: 100, offset: 0, query: "",
                        senderId: nil, topicId: .messageTopicForum(MessageTopicForum(forumTopicId: idx.id)))
                    if res.messages.isEmpty { break }
                    for m in res.messages {
                        if case .messageText(let t) = m.content, !t.text.text.isEmpty {
                            indexMessages.append(ExportIndexMessage(date: Self.iso(m.date), text: t.text.text))
                        }
                    }
                    from = res.nextFromMessageId
                    if from == 0 { break }
                }
                indexMessages.reverse()      // de más antiguo a más reciente
            }

            var byTopic: [Int: [IndexedFile]] = [:]
            for f in state.files { byTopic[f.topic, default: []].append(f) }
            let out = topics.values.sorted { $0.id < $1.id }.map { t -> ExportTopic in
                let fs = (byTopic[t.id] ?? []).sorted { $0.date < $1.date }
                return ExportTopic(id: t.id, name: t.name, created: Self.iso(t.created), fileCount: fs.count,
                                   files: fs.map { ExportFile(name: $0.name, size: $0.size, date: Self.iso($0.date)) })
            }
            let doc = ExportDoc(exportedAt: Self.iso(Int(Foundation.Date().timeIntervalSince1970)), chatId: chat,
                                topicCount: out.count, fileCount: state.files.count, topics: out,
                                indexTopic: indexName, indexMessages: indexMessages)
            let enc = JSONEncoder()
            enc.keyEncodingStrategy = .convertToSnakeCase
            enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("capitulo_grupo.json")
            try enc.encode(doc).write(to: url, options: .atomic)
            exportURL = url
        } catch {
            fail(error)
        }
    }

    private static func iso(_ unix: Int) -> String {
        ISO8601DateFormatter().string(from: Foundation.Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    // MARK: cambios en vivo (con la app abierta)

    private func liveAdd(_ m: Message) {
        guard m.chatId == chatId, state.syncedAt != nil, let f = Self.indexed(m) else { return }
        state.files.removeAll { $0.id == f.id }
        state.files.append(f)
        if !state.topics.contains(where: { $0.id == f.topic }) {
            // Tema nuevo: se vuelven a leer los temas y se reconstruye.
            Task {
                if let c = client, let chat = chatId, let t = try? await loadTopics(c, chat) {
                    state.topics = Array(t.values)
                    scheduleRebuild()
                }
            }
        } else {
            scheduleRebuild()
        }
    }

    private func liveDelete(chatId id: Int64, ids: [Int64]) {
        guard id == chatId, state.syncedAt != nil else { return }
        let gone = Set(ids)
        let before = state.files.count
        state.files.removeAll { gone.contains($0.id) }
        if state.files.count != before { scheduleRebuild() }
    }

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            self?.saveState()
            self?.publishCounts()
            self?.rebuildAndPublish()
        }
    }

    // MARK: catálogo

    private func rebuildAndPublish() {
        let topics = Dictionary(state.topics.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let group = GroupBuilder.build(topics: topics, files: state.files,
                                       tvdbTopics: Set(state.tvdbTopics), overrides: GroupBuilder.loadOverrides())
        onGroup?(group)
    }

    private func publishCounts() {
        fileCount = state.files.count
        topicCount = state.topics.count
        syncedAt = state.syncedAt
    }

    // MARK: persistencia

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let s = try? dec.decode(TGState.self, from: data) {
            state = s
            chatId = s.chatId
            publishCounts()
        }
    }

    private func saveState() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(state) { try? data.write(to: stateURL, options: .atomic) }
    }
}
