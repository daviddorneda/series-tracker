import Foundation

// Port a Swift de parse_export.py: convierte la lista de archivos del grupo en el catálogo (GroupFile).
// No depende de TDLib, así que se puede probar por separado.

/// Un archivo (documento o vídeo) del grupo, ya interpretado.
struct IndexedFile: Codable {
    var id: Int64           // id del mensaje
    var topic: Int          // id del tema del foro
    var name: String
    var size: Int64
    var date: Int           // unix
    var season: Int?
    var episode: Int?
}

struct TopicRec: Codable {
    var id: Int
    var name: String
    var created: Int        // unix
    var isGeneral: Bool
}

struct TopicOverride {
    var ignore = false
    var kind: String?
    var assumeSeasons: [Int] = [1]
    var order: String?
}

enum GroupBuilder {
    // MARK: expresiones regulares (mismas que parse_export.py)

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Los patrones son constantes: si alguno estuviera mal, se vería en el primer arranque.
        return try! NSRegularExpression(pattern: p, options: o)
    }

    private static let reSxxEyy = re("(?<![A-Za-z0-9])S(\\d{1,2})[ ._-]*E(\\d{1,3})(?!\\d)", .caseInsensitive)
    private static let reNxNN = re("(?<![A-Za-z0-9])(\\d{1,2})x(\\d{1,3})(?![A-Za-z0-9])", .caseInsensitive)
    private static let reTemporada = re("(?:temporada|season|temp\\.?)[ ._-]*(\\d{1,2})\\b", .caseInsensitive)
    private static let reTNum = re("(?<![A-Za-z0-9])T(\\d{1,2})(?![A-Za-z0-9])")
    private static let rePrefijo = re("^(\\d{1,2})_(\\d{1,3})_")
    private static let reNombreN = re("^.*?[ ._-](\\d{1,2})[ ._-]*[\\(\\[]")
    private static let reTagMovie = re("\\[(?:SAGA|TRILOG[IÍ]A)[^\\]]*\\]", .caseInsensitive)
    private static let reTVDB = re("tvdb", .caseInsensitive)
    private static let reYear = re("\\((\\d{4})\\)")
    private static let reTVDBMark = re("[\\[(]?\\s*(?:joined\\s+)?(?:the)?tvdb\\s*[\\])]?", .caseInsensitive)
    private static let reBrackets = re("\\[[^\\]]*\\]")
    private static let reSpaces = re("\\s+")
    private static let reSeparator = re("\\s*[|/]\\s*")

    private static let ignoredTitles: Set<String> = ["☁", "ℹ índice"]
    private static let specialTopics: Set<String> = ["peliculas", "películas"]

    // MARK: utilidades

    private static func full(_ s: String) -> NSRange { NSRange(s.startIndex..., in: s) }

    private static func int(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> Int? {
        guard let r = Range(m.range(at: i), in: s) else { return nil }
        return Int(s[r])
    }

    private static func sub(_ regex: NSRegularExpression, _ s: String, with t: String) -> String {
        regex.stringByReplacingMatches(in: s, options: [], range: full(s), withTemplate: t)
    }

    private static let rePart = re("\\.part\\d+\\.rar$", .caseInsensitive)
    private static let reExt = re("\\.(rar|zip|7z|mkv|mp4|avi|m4v|r\\d\\d)$", .caseInsensitive)

    /// Nombre sin extensión ni .partNN.rar: todas las partes de un archivo comparten clave (igual que parse_export.py).
    static func fileKey(_ name: String) -> String {
        sub(reExt, sub(rePart, name, with: ""), with: "").trimmingCharacters(in: .whitespaces)
    }

    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{FE0F}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// (temporada, episodio?) a partir del nombre del archivo, o nil si no se reconoce.
    static func seasonOf(_ name: String) -> (Int, Int?)? {
        if let m = reSxxEyy.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name), let e = int(m, 2, in: name) { return (s, e) }
        if let m = reNxNN.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name), let e = int(m, 2, in: name) { return (s, e) }
        if let m = reTemporada.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name) { return (s, nil) }
        if let m = reTNum.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name) { return (s, nil) }
        if let m = rePrefijo.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name), let e = int(m, 2, in: name) { return (s, e) }
        if let m = reNombreN.firstMatch(in: name, options: [], range: full(name)),
           let s = int(m, 1, in: name) { return (s, nil) }
        return nil
    }

    /// Nombres de búsqueda para TMDB y año sugerido a partir del título del tema.
    static func cleanTitle(_ title: String) -> (names: [String], year: Int?) {
        var year: Int?
        if let m = reYear.firstMatch(in: title, options: [], range: full(title)) { year = int(m, 1, in: title) }
        var t = sub(reTVDBMark, title, with: " ")
        t = sub(reBrackets, t, with: " ")
        t = sub(reYear, t, with: " ")
        t = sub(reSpaces, t, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -|/"))
        let parts = sub(reSeparator, t, with: "\u{0}")
            .components(separatedBy: "\u{0}")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return (parts.isEmpty ? [t] : parts, year)
    }

    private static func day(_ unix: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    // MARK: overrides.json (copia incluida en la app)

    static func loadOverrides() -> [Int: TopicOverride] {
        guard let url = Bundle.main.url(forResource: "overrides", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        var out: [Int: TopicOverride] = [:]
        for (k, v) in obj {
            guard let id = Int(k), let d = v as? [String: Any] else { continue }
            var o = TopicOverride()
            o.ignore = (d["ignore"] as? Bool) ?? false
            o.kind = d["kind"] as? String
            if let a = d["assume_seasons"] as? [Int] { o.assumeSeasons = a }
            o.order = d["order"] as? String
            out[id] = o
        }
        return out
    }

    /// Temas con más de una serie dentro (overrides.json -> "split"): se separan por nombre de archivo.
    struct SplitPart {
        var title: String
        var match: NSRegularExpression
        var search: [String]?
        var year: Int?
    }

    struct SplitSpec {
        var parent: String?
        var parts: [SplitPart]
    }

    static func loadSplits() -> [Int: SplitSpec] {
        guard let url = Bundle.main.url(forResource: "overrides", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let split = obj["split"] as? [String: Any] else { return [:] }
        var out: [Int: SplitSpec] = [:]
        for (k, v) in split {
            guard let id = Int(k), let d = v as? [String: Any], let parts = d["parts"] as? [[String: Any]] else { continue }
            var spec = SplitSpec(parent: d["parent"] as? String, parts: [])
            for p in parts {
                guard let title = p["title"] as? String, let m = p["match"] as? String,
                      let rx = try? NSRegularExpression(pattern: m, options: .caseInsensitive) else { continue }
                spec.parts.append(SplitPart(title: title, match: rx, search: p["search"] as? [String], year: p["year"] as? Int))
            }
            out[id] = spec
        }
        return out
    }

    // MARK: construcción del catálogo

    static func build(topics topicsIn: [Int: TopicRec],
                      files: [IndexedFile],
                      tvdbTopics tvdbIn: Set<Int>,
                      overrides: [Int: TopicOverride],
                      splits: [Int: SplitSpec] = GroupBuilder.loadSplits()) -> GroupFile {
        var topics = topicsIn
        var tvdbTopics = tvdbIn
        var byTopic: [Int: [IndexedFile]] = [:]
        for f in files { byTopic[f.topic, default: []].append(f) }

        // Cada trozo separado es un tema virtual con id = tema + 1.000.000 × n (igual que parse_export.py).
        var extra: [Int: (search: [String]?, year: Int?)] = [:]
        for (tid, spec) in splits {
            guard var parent = topics[tid] else { continue }
            var rest = byTopic[tid] ?? []
            for (i, part) in spec.parts.enumerated() {
                let vid = tid + 1_000_000 * (i + 1)
                let sel = rest.filter { part.match.firstMatch(in: $0.name, options: [], range: full($0.name)) != nil }
                rest = rest.filter { part.match.firstMatch(in: $0.name, options: [], range: full($0.name)) == nil }
                topics[vid] = TopicRec(id: vid, name: part.title, created: parent.created, isGeneral: false)
                byTopic[vid] = sel
                extra[vid] = (part.search, part.year)
                if tvdbTopics.contains(tid) { tvdbTopics.insert(vid) }
            }
            byTopic[tid] = rest
            if let p = spec.parent { parent.name = p; topics[tid] = parent }
        }

        var series: [GroupSeries] = []
        var others: [OtherTopic] = []

        for (tid, t) in topics.sorted(by: { $0.key < $1.key }) {
            let ov = overrides[tid] ?? TopicOverride()
            let low = plain(t.name)
            if t.isGeneral || ov.ignore || ignoredTitles.contains(low) { continue }

            let fs = byTopic[tid] ?? []
            var (names, year) = cleanTitle(t.name)
            if let s = extra[tid]?.search { names = s }
            if let y = extra[tid]?.year { year = y }
            let size = Double(fs.reduce(Int64(0)) { $0 + $1.size }) / 1e9
            let sizeGb = (size * 100).rounded() / 100
            let last = fs.map { $0.date }.max() ?? t.created
            let lastDay = day(last)

            func other(_ kind: String) -> OtherTopic {
                OtherTopic(topicId: tid, title: t.name, kind: kind, fileCount: fs.count, sizeGb: sizeGb, lastActivity: lastDay)
            }

            if specialTopics.contains(low) || low.hasPrefix("filmograf")
                || reTagMovie.firstMatch(in: t.name, options: [], range: full(t.name)) != nil {
                others.append(other("pelicula")); continue
            }

            var seasons: [String: SeasonInfo] = [:]
            var unk: [String: Int] = [:]
            for f in fs {
                guard let s = f.season, (0...60).contains(s) else { unk[fileKey(f.name), default: 0] += 1; continue }
                var info = seasons[String(s)] ?? SeasonInfo(packed: 0, episodes: [], assumed: nil)
                if let e = f.episode {
                    if !info.episodes.contains(e) { info.episodes.append(e) }
                } else {
                    info.packed += 1
                }
                seasons[String(s)] = info
            }
            for k in seasons.keys { seasons[k]?.episodes.sort() }

            if ov.kind == "pelicula" { others.append(other("pelicula")); continue }
            if seasons.isEmpty && ov.kind == "serie" {
                for n in ov.assumeSeasons { seasons[String(n)] = SeasonInfo(packed: 0, episodes: [], assumed: true) }
            }
            if seasons.isEmpty { others.append(other("sin_temporadas")); continue }

            let hasTVDB = tvdbTopics.contains(tid)
                || reTVDB.firstMatch(in: t.name, options: [], range: full(t.name)) != nil
            let order = ov.order ?? (hasTVDB ? "tvdb" : "tmdb")

            series.append(GroupSeries(topicId: tid, title: t.name, searchNames: names, yearHint: year,
                                      fileCount: fs.count, sizeGb: sizeGb, lastActivity: lastDay,
                                      seasons: seasons, order: order,
                                      unrecognized: unk.sorted { $0.key < $1.key }.map { Unrecognized(key: $0.key, count: $0.value) }))
        }

        series.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let stamp = ISO8601DateFormatter().string(from: Date())
        return GroupFile(generatedAt: stamp, series: series, others: others)
    }
}
