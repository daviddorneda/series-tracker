import Foundation

enum TMDBError: Error { case http(Int) }

/// Cliente mínimo de TMDB. Acepta la clave v3 o el "Read Access Token" v4.
struct TMDBClient {
    let key: String
    private static let base = "https://api.themoviedb.org/3"

    private func request(_ path: String, _ query: [String: String]) async throws -> Data? {
        var comps = URLComponents(string: Self.base + path)!
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let isToken = key.hasPrefix("eyJ")
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if isToken { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        for attempt in 0..<4 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { return data }
                if code == 404 { return nil }
                if code == 429 || code >= 500 {
                    try await Task.sleep(nanoseconds: UInt64(1_000_000_000) << UInt64(attempt))
                    continue
                }
                throw TMDBError.http(code)
            } catch let e as TMDBError {
                throw e
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await Task.sleep(nanoseconds: UInt64(1_000_000_000) << UInt64(attempt))
            }
        }
        throw TMDBError.http(-1)
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    func search(query: String, year: Int?) async throws -> [SearchHit] {
        var q = ["query": query, "language": "es-ES"]
        if let y = year { q["first_air_date_year"] = String(y) }
        guard let data = try await request("/search/tv", q) else { return [] }
        return try decoder().decode(SearchResponse.self, from: data).results
    }

    func details(id: Int) async throws -> TVDetails? {
        guard let data = try await request("/tv/\(id)", ["language": "es-ES", "append_to_response": "external_ids"]) else {
            return nil
        }
        return try decoder().decode(TVDetails.self, from: data)
    }

    /// Episodios ya emitidos de una temporada (según TMDB). nil si no se pudo consultar.
    func airedEpisodes(id: Int, season: Int, today: String) async -> [Int]? {
        guard let data = try? await request("/tv/\(id)/season/\(season)", ["language": "es-ES"]),
              let s = try? decoder().decode(SeasonDetail.self, from: data) else { return nil }
        return (s.episodes ?? [])
            .filter { ($0.airDate ?? "") != "" && ($0.airDate ?? "") <= today }
            .map { $0.episodeNumber }
            .sorted()
    }

    /// Busca la serie por sus nombres posibles (igual que tmdb_sync.py).
    func findShow(names: [String], year: Int?) async throws -> Match? {
        let years: [Int?] = year != nil ? [year, nil] : [nil]
        for name in names {
            for y in years {
                let res = try await search(query: name, year: y)
                if res.isEmpty { continue }
                let n = Self.norm(name)
                if let hit = res.first(where: { Self.norm($0.name) == n || Self.norm($0.originalName) == n }) {
                    return Match(tmdbId: hit.id, kind: "exacta")
                }
                return Match(tmdbId: res[0].id, kind: "revisar")
            }
        }
        return nil
    }

    static func norm(_ s: String?) -> String {
        let base = (s ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return base.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
