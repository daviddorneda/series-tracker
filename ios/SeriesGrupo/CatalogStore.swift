import Foundation

struct DiskCache: Codable {
    var matches: [Int: Match] = [:]        // tema de Telegram -> ficha TMDB
    var details: [Int: TVDetails] = [:]    // id TMDB -> ficha
    var syncedAt: Date?
    var fileRules: [String: FileRule]?     // "tema|clave" -> lo aclarado a mano sobre archivos sin reconocer
    var pendingFiles: [String: FileRule]?  // reglas aún sin subir a GitHub
    var seasonEps: [String: [Int]]?        // "idTMDB-temporada" -> episodios ya emitidos
    var pending: [Int: Int]?               // fichas corregidas aún sin subir a GitHub (tema -> id TMDB)
}

struct ResolveResult {
    var topicId: Int
    var match: Match?
    var details: TVDetails?
    var failed: Bool
    var eps: [String: [Int]] = [:]
}

@MainActor
final class CatalogStore: ObservableObject {
    @Published private(set) var entries: [SeriesEntry] = []
    @Published private(set) var others: [OtherTopic] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var syncedAt: Date?
    @Published private(set) var groupDate: String?
    @Published private(set) var hasKey: Bool
    @Published private(set) var hasGitHub: Bool
    @Published private(set) var githubRepo: String
    @Published var githubStatus: String?
    @Published var errorMessage: String?

    private var group = GroupFile(series: [], others: [])
    private var cache = DiskCache()
    private let cacheURL: URL
    private static let keyName = "tmdb_key"
    private static let ghTokenName = "github_token"
    private static let ghRepoName = "github_repo"

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheURL = dir.appendingPathComponent("cache.json")
        hasKey = !(UserDefaults.standard.string(forKey: Self.keyName) ?? "").isEmpty
        hasGitHub = !(UserDefaults.standard.string(forKey: Self.ghTokenName) ?? "").isEmpty
        githubRepo = UserDefaults.standard.string(forKey: Self.ghRepoName) ?? "daviddorneda/series-tracker"
        loadGroup()
        loadCache()
        rebuild()
    }

    // MARK: archivos sin reconocer

    /// Reglas de overrides.json (copia que lleva la app) + las que has aclarado en este iPhone.
    private func allFileRules() -> [String: FileRule] {
        var out: [String: FileRule] = [:]
        if let url = Bundle.main.url(forResource: "overrides", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let files = obj["files"] as? [String: Any] {
            for (topic, v) in files {
                guard let d = v as? [String: Any] else { continue }
                for (key, r) in d {
                    guard let rd = r as? [String: Any] else { continue }
                    out["\(topic)|\(key)"] = FileRule(season: rd["season"] as? Int, episode: rd["episode"] as? Int,
                                                       ignore: rd["ignore"] as? Bool)
                }
            }
        }
        for (k, v) in cache.fileRules ?? [:] { out[k] = v }
        return out
    }

    /// La serie con lo aclarado a mano ya aplicado (mismas reglas que apply_file_rules en tmdb_sync.py).
    private func adjusted(_ s: GroupSeries) -> GroupSeries {
        guard let list = s.unrecognized, !list.isEmpty else { return s }
        let rules = allFileRules()
        var out = s
        var left: [Unrecognized] = []
        for u in list {
            guard let r = rules["\(s.topicId)|\(u.key)"] else { left.append(u); continue }
            if r.ignore == true { continue }
            guard let season = r.season else { left.append(u); continue }
            var info = out.seasons[String(season)] ?? SeasonInfo(packed: 0, episodes: [], assumed: nil)
            if let e = r.episode {
                if !info.episodes.contains(e) { info.episodes.append(e); info.episodes.sort() }
            } else {
                info.packed += u.count
            }
            out.seasons[String(season)] = info
        }
        out.unrecognized = left
        return out
    }

    func setFileRule(topicId: Int, key: String, rule: FileRule) async {
        let k = "\(topicId)|\(key)"
        var rules = cache.fileRules ?? [:]
        rules[k] = rule
        cache.fileRules = rules
        var p = cache.pendingFiles ?? [:]
        p[k] = rule
        cache.pendingFiles = p
        saveCache()
        rebuild()
        await flushPending()
    }

    // MARK: carga / guardado

    private static var liveURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("group_live.json")
    }

    private func loadGroup() {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        // Lo leído de Telegram manda sobre la copia que viene dentro de la app.
        if let data = try? Data(contentsOf: Self.liveURL), let g = try? dec.decode(GroupFile.self, from: data) {
            group = g
            return
        }
        guard let url = Bundle.main.url(forResource: "group", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return }
        if let g = try? dec.decode(GroupFile.self, from: data) { group = g }
    }

    /// Catálogo leído directamente de Telegram: se guarda y se refleja al momento.
    func applyGroup(_ g: GroupFile) {
        let known = Set(group.series.map { $0.topicId })
        let hasNew = g.series.contains { !known.contains($0.topicId) }
        group = g
        let enc = JSONEncoder()
        enc.keyEncodingStrategy = .convertToSnakeCase
        if let data = try? enc.encode(g) { try? data.write(to: Self.liveURL, options: .atomic) }
        rebuild()
        // Series nuevas en el grupo: se busca su ficha en TMDB.
        if hasNew && hasKey && !isRefreshing { Task { await refresh() } }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let c = try? dec.decode(DiskCache.self, from: data) { cache = c }
    }

    private func saveCache() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(cache) { try? data.write(to: cacheURL, options: .atomic) }
    }

    nonisolated private static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func rebuild() {
        let today = Self.today()
        let synced = cache.syncedAt != nil
        entries = group.series.map(adjusted).map { s in
            let m = cache.matches[s.topicId]
            let d = m.flatMap { cache.details[$0.tmdbId] }
            return SeriesEntry(group: s, match: m, details: d, synced: synced, today: today,
                               seasonEps: cache.seasonEps ?? [:])
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        others = group.others.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        syncedAt = cache.syncedAt
        groupDate = group.generatedAt.map { String($0.prefix(10)) }
    }

    // MARK: clave

    private var key: String { UserDefaults.standard.string(forKey: Self.keyName) ?? "" }

    func saveKey(_ k: String) {
        UserDefaults.standard.set(k.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.keyName)
        hasKey = !key.isEmpty
    }

    // MARK: GitHub (opcional)

    func saveGitHub(token: String, repo: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { UserDefaults.standard.set(t, forKey: Self.ghTokenName) }
        let r = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !r.isEmpty { UserDefaults.standard.set(r, forKey: Self.ghRepoName); githubRepo = r }
        hasGitHub = !(UserDefaults.standard.string(forKey: Self.ghTokenName) ?? "").isEmpty
    }

    var pendingCount: Int { (cache.pending?.count ?? 0) + (cache.pendingFiles?.count ?? 0) }

    /// Sube a overrides.json las fichas pendientes. Si falla, quedan guardadas y se reintenta más tarde.
    func flushPending() async {
        let items = cache.pending ?? [:]
        let pf = cache.pendingFiles ?? [:]
        guard hasGitHub, !items.isEmpty || !pf.isEmpty,
              let token = UserDefaults.standard.string(forKey: Self.ghTokenName) else { return }
        do {
            var files: [Int: [String: [String: Any]]] = [:]
            for (k, r) in pf {
                guard let bar = k.firstIndex(of: "|"), let topic = Int(k[k.startIndex..<bar]) else { continue }
                let key = String(k[k.index(after: bar)...])
                var d: [String: Any] = [:]
                if r.ignore == true { d["ignore"] = true }
                if let s = r.season { d["season"] = s }
                if let e = r.episode { d["episode"] = e }
                files[topic, default: [:]][key] = d
            }
            try await GitHubSync(token: token, repo: githubRepo).pushOverrides(items, files: files)
            cache.pending = [:]
            cache.pendingFiles = [:]
            saveCache()
            objectWillChange.send()
            githubStatus = "Enviado a GitHub. La web se actualizará en un par de minutos."
        } catch {
            githubStatus = "No se pudo enviar a GitHub (\(error.localizedDescription)). Se reintentará."
        }
    }

    /// Envía todas las fichas que has elegido o confirmado a mano en este iPhone.
    func pushAllManual() async {
        var p = cache.pending ?? [:]
        for (topic, m) in cache.matches where m.kind == "manual" { p[topic] = m.tmdbId }
        cache.pending = p
        saveCache()
        if p.isEmpty { githubStatus = "No hay fichas elegidas a mano que enviar."; return }
        await flushPending()
    }

    // MARK: sincronización con TMDB

    func refreshIfStale() async {
        guard hasKey else { return }
        if let last = cache.syncedAt, Date().timeIntervalSince(last) < 12 * 3600 { return }
        await refresh()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        guard hasKey else { errorMessage = "Falta la clave de TMDB (pestaña Ajustes)."; return }
        isRefreshing = true
        errorMessage = nil
        let series = group.series.map(adjusted)
        total = series.count
        done = 0
        let client = TMDBClient(key: key)
        var failures = 0

        let chunks = stride(from: 0, to: series.count, by: 8).map {
            Array(series[$0..<min($0 + 8, series.count)])
        }
        for chunk in chunks {
            let known = Dictionary(uniqueKeysWithValues: chunk.map { ($0.topicId, cache.matches[$0.topicId]) })
            let results: [ResolveResult] = await withTaskGroup(of: ResolveResult.self) { tg in
                for s in chunk {
                    let k = known[s.topicId] ?? nil
                    tg.addTask { await Self.resolve(s, client: client, known: k) }
                }
                var out: [ResolveResult] = []
                for await r in tg { out.append(r) }
                return out
            }
            for r in results {
                if r.failed { failures += 1 }
                if let m = r.match { cache.matches[r.topicId] = m }
                if let m = r.match, let d = r.details { cache.details[m.tmdbId] = d }
                if !r.eps.isEmpty {
                    var all = cache.seasonEps ?? [:]
                    for (k, v) in r.eps { all[k] = v }
                    cache.seasonEps = all
                }
                done += 1
            }
        }
        if failures < series.count { cache.syncedAt = Date() }
        if failures > 0 { errorMessage = "\(failures) series no se pudieron consultar (sin conexión o clave incorrecta)." }
        saveCache()
        rebuild()
        isRefreshing = false
        await flushPending()
    }

    nonisolated private static func resolve(_ s: GroupSeries, client: TMDBClient, known: Match?) async -> ResolveResult {
        do {
            var match = known
            if match == nil { match = try await client.findShow(names: s.searchNames, year: s.yearHint) }
            guard let m = match else { return ResolveResult(topicId: s.topicId, match: nil, details: nil, failed: false) }
            let d = try await client.details(id: m.tmdbId)
            var eps: [String: [Int]] = [:]
            if let d = d, s.order != "tvdb" {
                let today = Self.today()
                for (key, info) in s.seasons {
                    guard let n = Int(key), n > 0, info.packed == 0, !info.episodes.isEmpty else { continue }
                    let total = d.seasons?.first(where: { $0.seasonNumber == n })?.episodeCount ?? 0
                    guard Set(info.episodes).count < total else { continue }
                    if let list = await client.airedEpisodes(id: d.id, season: n, today: today) {
                        eps["\(d.id)-\(n)"] = list
                    }
                }
            }
            return ResolveResult(topicId: s.topicId, match: m, details: d, failed: d == nil, eps: eps)
        } catch {
            return ResolveResult(topicId: s.topicId, match: known, details: nil, failed: true)
        }
    }

    // MARK: corregir ficha a mano

    func search(query: String) async -> [SearchHit] {
        guard hasKey else { return [] }
        return (try? await TMDBClient(key: key).search(query: query, year: nil)) ?? []
    }

    /// "La ficha es correcta": fija la ficha actual como confirmada.
    func confirmMatch(topicId: Int) async {
        guard let m = cache.matches[topicId] else { return }
        await setOverride(topicId: topicId, tmdbId: m.tmdbId)
    }

    func setOverride(topicId: Int, tmdbId: Int) async {
        guard hasKey else { return }
        let client = TMDBClient(key: key)
        if let d = try? await client.details(id: tmdbId) {
            cache.matches[topicId] = Match(tmdbId: tmdbId, kind: "manual")
            cache.details[tmdbId] = d
            var p = cache.pending ?? [:]
            p[topicId] = tmdbId
            cache.pending = p
            saveCache()
            rebuild()
            await flushPending()
        } else {
            errorMessage = "No se pudo cargar esa ficha."
        }
    }
}
