import Foundation

// MARK: - Datos del grupo (data/group.json, lo genera parse_export.py)

struct GroupFile: Codable {
    var generatedAt: String?
    var series: [GroupSeries]
    var others: [OtherTopic]
}

struct GroupSeries: Codable, Identifiable, Hashable {
    var topicId: Int
    var title: String
    var searchNames: [String]
    var yearHint: Int?
    var fileCount: Int
    var sizeGb: Double
    var lastActivity: String
    var seasons: [String: SeasonInfo]
    var order: String?          // "tvdb" si el tema está ordenado por TVDB
    var unrecognized: [Unrecognized]?   // archivos cuyo nombre no dice temporada ni episodio
    var id: Int { topicId }
}

/// Archivos sin reconocer agrupados por nombre (sin .partNN.rar): todas las partes cuentan como uno.
struct Unrecognized: Codable, Hashable, Identifiable {
    var key: String
    var count: Int
    var id: String { key }
}

/// Lo que aclaras a mano sobre un archivo sin reconocer.
/// Sin episodio cuenta como pack (temporada completa); con episodio, como episodio suelto.
struct FileRule: Codable, Hashable {
    var season: Int?
    var episode: Int?
    var ignore: Bool?
}

struct SeasonInfo: Codable, Hashable {
    var packed: Int
    var episodes: [Int]
    var assumed: Bool?
}

struct OtherTopic: Codable, Identifiable, Hashable {
    var topicId: Int
    var title: String
    var kind: String
    var fileCount: Int
    var sizeGb: Double
    var lastActivity: String
    var id: Int { topicId }
}

// MARK: - TMDB

struct TVDetails: Codable {
    var id: Int
    var name: String?
    var originalName: String?
    var status: String?
    var numberOfSeasons: Int?
    var posterPath: String?
    var firstAirDate: String?
    var lastAirDate: String?
    var seasons: [TVSeason]?
    var lastEpisodeToAir: EpisodeRef?
    var nextEpisodeToAir: EpisodeRef?
    var networks: [Network]?
    var externalIds: ExternalIDs?
}

struct TVSeason: Codable {
    var seasonNumber: Int
    var episodeCount: Int?
    var airDate: String?
}

struct EpisodeRef: Codable {
    var seasonNumber: Int
    var episodeNumber: Int
    var airDate: String?
}

struct SeasonDetail: Decodable {
    var episodes: [SeasonEpisode]?
}

struct SeasonEpisode: Decodable {
    var episodeNumber: Int
    var airDate: String?
}

struct Network: Codable { var name: String? }
struct ExternalIDs: Codable { var tvdbId: Int? }

struct SearchResponse: Decodable { var results: [SearchHit] }

struct SearchHit: Decodable, Identifiable {
    var id: Int
    var name: String?
    var originalName: String?
    var firstAirDate: String?
    var posterPath: String?
}

struct Match: Codable, Hashable {
    var tmdbId: Int
    var kind: String        // "exacta", "revisar" o "manual"
}

// MARK: - Estado de una serie

enum Estado: String, CaseIterable, Hashable {
    case emision, renovada, sinConfirmar, finalizada, cancelada, sinFicha, sinConsultar

    var label: String {
        switch self {
        case .emision: return "En emisión"
        case .renovada: return "Renovada"
        case .sinConfirmar: return "Sin confirmar"
        case .finalizada: return "Finalizada"
        case .cancelada: return "Cancelada"
        case .sinFicha: return "Sin ficha TMDB"
        case .sinConsultar: return "Sin consultar"
        }
    }

    /// Mismas reglas que tmdb_sync.py
    static func derive(_ d: TVDetails, today: String) -> Estado {
        if d.status == "Ended" { return .finalizada }
        if d.status == "Canceled" { return .cancelada }
        if let n = d.nextEpisodeToAir {
            let air = n.airDate ?? ""
            if n.episodeNumber == 1 && air > today { return .renovada }
            return .emision
        }
        let lastSeason = d.lastEpisodeToAir?.seasonNumber ?? 0
        if (d.seasons ?? []).contains(where: { $0.seasonNumber > max(lastSeason, 0) }) {
            return .renovada
        }
        return .sinConfirmar
    }
}

struct SeriesEntry: Identifiable {
    let group: GroupSeries
    let match: Match?
    let details: TVDetails?
    let estado: Estado
    let groupSeasons: [Int]
    let airedSeasons: Int
    let missing: [Int]
    /// Temporada -> episodios ya emitidos que no están en el grupo (solo temporadas con episodios sueltos)
    let missingEps: [Int: [Int]]

    var id: Int { group.topicId }
    var title: String { group.title }
    var needsReview: Bool {
        if match?.kind == "revisar" { return true }
        // Coincidencia exacta pero el grupo tiene más temporadas de las que TMDB conoce: probable ficha equivocada
        if match?.kind == "exacta", let n = details?.numberOfSeasons, (groupSeasons.max() ?? 0) > max(n, airedSeasons) {
            return true
        }
        return false
    }
    var isTVDB: Bool { group.order == "tvdb" }
    var nextAirDate: String? { details?.nextEpisodeToAir?.airDate }
    var posterURL: URL? {
        guard let p = details?.posterPath else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w185" + p)
    }

    init(group: GroupSeries, match: Match?, details: TVDetails?, synced: Bool, today: String,
         seasonEps: [String: [Int]] = [:]) {
        self.group = group
        self.match = match
        self.details = details
        let gs = group.seasons.keys.compactMap { Int($0) }.filter { $0 > 0 }.sorted()
        self.groupSeasons = gs
        if let d = details {
            self.estado = Estado.derive(d, today: today)
            let tm = (d.seasons ?? []).map { $0.seasonNumber }.filter { $0 > 0 }
            let aired = d.lastEpisodeToAir?.seasonNumber ?? (d.status == "Ended" ? (tm.max() ?? 0) : 0)
            self.airedSeasons = aired
            // Con orden TVDB la numeración puede diferir de TMDB: no se compara.
            self.missing = (aired > 0 && group.order != "tvdb") ? (1...aired).filter { !gs.contains($0) } : []
            var me: [Int: [Int]] = [:]
            if group.order != "tvdb" {
                for n in gs {
                    guard let info = group.seasons[String(n)], info.packed == 0, !info.episodes.isEmpty,
                          let airedEps = seasonEps["\(d.id)-\(n)"] else { continue }
                    let miss = airedEps.filter { !info.episodes.contains($0) }
                    if !miss.isEmpty { me[n] = miss }
                }
            }
            self.missingEps = me
        } else {
            self.estado = synced ? .sinFicha : .sinConsultar
            self.airedSeasons = 0
            self.missing = []
            self.missingEps = [:]
        }
    }
}

// MARK: - Utilidades de texto

func rangeText(_ a: [Int]) -> String {
    let s = a.sorted()
    guard var start = s.first else { return "—" }
    var prev = start
    var out: [String] = []
    for n in s.dropFirst() {
        if n == prev + 1 { prev = n } else {
            out.append(start == prev ? "T\(start)" : "T\(start)–\(prev)")
            start = n; prev = n
        }
    }
    out.append(start == prev ? "T\(start)" : "T\(start)–\(prev)")
    return out.joined(separator: ", ")
}

func fmtDate(_ s: String?) -> String? {
    guard let s = s, s.count >= 10 else { return nil }
    let p = s.prefix(10).split(separator: "-")
    guard p.count == 3 else { return nil }
    return "\(p[2])/\(p[1])/\(p[0])"
}
