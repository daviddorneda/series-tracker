import Foundation

/// Sube las fichas de TMDB corregidas en la app a overrides.json del repositorio,
/// para que la web (y el siguiente sync) usen las mismas fichas.
struct GitHubSync {
    let token: String
    let repo: String            // "usuario/repositorio"

    enum SyncError: LocalizedError {
        case http(Int, String)
        case badContent
        case badRepo

        var errorDescription: String? {
            switch self {
            case .http(let code, let msg): return "GitHub respondió \(code): \(msg)"
            case .badContent: return "overrides.json no tiene el formato esperado."
            case .badRepo: return "El repositorio debe tener la forma usuario/repositorio."
            }
        }
    }

    private func request(_ method: String, _ path: String, body: Data? = nil) throws -> URLRequest {
        guard repo.split(separator: "/").count == 2,
              let url = URL(string: "https://api.github.com/repos/\(repo)\(path)") else { throw SyncError.badRepo }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 30
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let b = body {
            r.httpBody = b
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse else { throw SyncError.http(0, "sin respuesta") }
        guard (200..<300).contains(h.statusCode) else {
            let json = try? JSONSerialization.jsonObject(with: data)
            let msg = (json as? [String: Any])?["message"] as? String ?? ""
            throw SyncError.http(h.statusCode, msg)
        }
    }

    /// Añade/actualiza {"<tema>": {"tmdb_id": N}} en overrides.json, conservando el resto de claves.
    func pushOverrides(_ items: [Int: Int], files: [Int: [String: [String: Any]]] = [:]) async throws {
        for attempt in 0..<2 {
            // 1) leer el fichero actual
            let (data, resp) = try await URLSession.shared.data(for: try request("GET", "/contents/overrides.json?ref=main"))
            try check(resp, data)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sha = obj["sha"] as? String,
                  let b64 = obj["content"] as? String,
                  let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  var dict = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
            else { throw SyncError.badContent }

            // 2) mezclar
            for (topic, tmdb) in items {
                var entry = dict[String(topic)] as? [String: Any] ?? [:]
                entry["tmdb_id"] = tmdb
                dict[String(topic)] = entry
            }
            if !files.isEmpty {
                var all = dict["files"] as? [String: Any] ?? [:]
                for (topic, rules) in files {
                    var t = all[String(topic)] as? [String: Any] ?? [:]
                    for (k, r) in rules { t[k] = r }
                    all[String(topic)] = t
                }
                dict["files"] = all
            }
            let out = try JSONSerialization.data(withJSONObject: dict,
                                                 options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

            // 3) escribir (si alguien cambió el fichero entretanto, se reintenta una vez)
            let payload: [String: Any] = [
                "message": "Cambios desde la app (fichas: \(items.count), archivos: \(files.values.reduce(0) { $0 + $1.count }))",
                "content": out.base64EncodedString(),
                "sha": sha,
                "branch": "main"
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let (d2, r2) = try await URLSession.shared.data(for: try request("PUT", "/contents/overrides.json", body: body))
            if let h = r2 as? HTTPURLResponse, (h.statusCode == 409 || h.statusCode == 422), attempt == 0 { continue }
            try check(r2, d2)
            return
        }
    }
}
