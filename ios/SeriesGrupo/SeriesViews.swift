import SwiftUI

// MARK: - Estilo

extension Estado {
    var color: Color {
        switch self {
        case .emision: return .green
        case .renovada: return .blue
        case .sinConfirmar: return .orange
        case .finalizada: return .gray
        case .cancelada: return .red
        case .sinFicha: return .purple
        case .sinConsultar: return .secondary
        }
    }
}

extension Color {
    static let brand = Color(red: 0.357, green: 0.302, blue: 0.941)   // #5B4DF0, el del logo
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct Poster: View {
    let url: URL?
    var width: CGFloat = 44
    var body: some View {
        AsyncImage(url: url) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Color.gray.opacity(0.2)
        }
        .frame(width: width, height: width * 1.45)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Filtros y orden

enum SeriesFilter: Hashable, Identifiable {
    case todas, faltan, revisar, estado(Estado)

    var id: Self { self }

    static var all: [SeriesFilter] {
        [.todas, .faltan, .revisar] + Estado.allCases.map { SeriesFilter.estado($0) }
    }

    var label: String {
        switch self {
        case .todas: return "Todas"
        case .faltan: return "Faltan temporadas"
        case .revisar: return "Revisar ficha"
        case .estado(let e): return e.label
        }
    }

    func matches(_ e: SeriesEntry) -> Bool {
        switch self {
        case .todas: return true
        case .faltan: return !e.missing.isEmpty
        case .revisar: return e.needsReview
        case .estado(let s): return e.estado == s
        }
    }
}

enum SeriesSort: String, CaseIterable, Identifiable {
    case nombre = "Nombre"
    case proximo = "Próximo estreno"
    case actividad = "Última actividad"
    case tamano = "Tamaño"

    var id: String { rawValue }

    func compare(_ a: SeriesEntry, _ b: SeriesEntry) -> Bool {
        let byName = a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        switch self {
        case .nombre:
            return byName
        case .proximo:
            let x = a.nextAirDate ?? "9999", y = b.nextAirDate ?? "9999"
            return x == y ? byName : x < y
        case .actividad:
            return a.group.lastActivity == b.group.lastActivity ? byName : a.group.lastActivity > b.group.lastActivity
        case .tamano:
            return a.group.sizeGb == b.group.sizeGb ? byName : a.group.sizeGb > b.group.sizeGb
        }
    }
}

// MARK: - Lista

struct SeriesListView: View {
    @EnvironmentObject var store: CatalogStore
    @State private var search = ""
    @State private var filter: SeriesFilter = .todas
    @State private var sort: SeriesSort = .nombre

    private var rows: [SeriesEntry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return store.entries
            .filter { e in
                let textOK = q.isEmpty
                    || e.title.localizedCaseInsensitiveContains(q)
                    || (e.details?.name ?? "").localizedCaseInsensitiveContains(q)
                return textOK && filter.matches(e)
            }
            .sorted { sort.compare($0, $1) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.hasKey {
                    Section {
                        Text("Añade tu clave de TMDB en Ajustes para ver el estado de cada serie.")
                            .font(.footnote)
                    }
                }
                ForEach(rows) { e in
                    NavigationLink {
                        SeriesDetailView(entryID: e.id)
                    } label: {
                        SeriesRow(entry: e)
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if rows.isEmpty { ContentUnavailableView("Nada coincide", systemImage: "magnifyingglass") }
            }
            .navigationTitle(filter == .todas ? "Series (\(rows.count))" : "\(filter.label) (\(rows.count))")
            .searchable(text: $search, prompt: "Buscar serie")
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Filtro", selection: $filter) {
                            ForEach(SeriesFilter.all) { f in Text(f.label).tag(f) }
                        }
                        Picker("Orden", selection: $sort) {
                            ForEach(SeriesSort.allCases) { s in Text(s.rawValue).tag(s) }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
    }
}

struct SeriesRow: View {
    let entry: SeriesEntry

    var body: some View {
        HStack(spacing: 12) {
            Poster(url: entry.posterURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Badge(text: entry.estado.label, color: entry.estado.color)
                    if !entry.missing.isEmpty {
                        Badge(text: "Faltan " + rangeText(entry.missing), color: .red)
                    } else if entry.details != nil && !entry.isTVDB {
                        Badge(text: "Al día", color: .green)
                    }
                    if entry.isTVDB { Badge(text: "Orden TVDB", color: .purple) }
                    if entry.needsReview { Badge(text: "Revisar", color: .orange) }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var s = "Grupo: \(rangeText(entry.groupSeasons))"
        if let n = entry.details?.numberOfSeasons { s += " · TMDB: \(n)" }
        if let next = fmtDate(entry.nextAirDate) { s += " · Próx. \(next)" }
        return s
    }
}

// MARK: - Detalle

struct SeriesDetailView: View {
    @EnvironmentObject var store: CatalogStore
    let entryID: Int

    var body: some View {
        if let e = store.entries.first(where: { $0.id == entryID }) {
            content(e)
        } else {
            Text("Serie no encontrada")
        }
    }

    @ViewBuilder
    private func content(_ e: SeriesEntry) -> some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Poster(url: e.posterURL, width: 80)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(e.title).font(.headline)
                        Badge(text: e.estado.label, color: e.estado.color)
                        if !e.missing.isEmpty {
                            Badge(text: "Faltan " + rangeText(e.missing), color: .red)
                        }
                        if let next = e.details?.nextEpisodeToAir {
                            Text("Próximo: T\(next.seasonNumber)E\(next.episodeNumber) · \(fmtDate(next.airDate) ?? "sin fecha")")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if e.details != nil {
                Section("Temporadas") {
                    SeasonGrid(entry: e)
                    if e.isTVDB {
                        Text("Serie ordenada por TVDB: el estado viene de TMDB, pero las temporadas no se comparan porque la numeración puede diferir. Compruébalo en el enlace de TVDB.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Verde: en el grupo · Rojo: emitida y falta · Ámbar: episodios incompletos · Punteado: aún sin emitir")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Datos") {
                if let d = e.details {
                    LabeledContent("Ficha TMDB", value: d.name ?? "—")
                    if let o = d.originalName, o != d.name { LabeledContent("Título original", value: o) }
                    LabeledContent("Estado en TMDB", value: d.status ?? "—")
                    if let n = d.networks?.first?.name { LabeledContent("Cadena", value: n) }
                    if let f = fmtDate(d.firstAirDate) { LabeledContent("Primera emisión", value: f) }
                    if let l = fmtDate(d.lastAirDate) { LabeledContent("Último episodio", value: l) }
                }
                LabeledContent("Última actividad en el grupo", value: fmtDate(e.group.lastActivity) ?? "—")
                LabeledContent("Archivos", value: "\(e.group.fileCount) (\(String(format: "%.1f", e.group.sizeGb)) GB)")
            }

            Section {
                if let d = e.details {
                    if let url = URL(string: "https://www.themoviedb.org/tv/\(d.id)") {
                        Link("Abrir en TMDB", destination: url)
                    }
                    if let tv = d.externalIds?.tvdbId, let url = URL(string: "https://thetvdb.com/?tab=series&id=\(tv)") {
                        Link("Abrir en TVDB", destination: url)
                    }
                }
                if e.needsReview {
                    Button("La ficha es correcta") {
                        Task { await store.confirmMatch(topicId: e.id) }
                    }
                }
                NavigationLink("¿Ficha equivocada? Elegir otra") {
                    PickShowView(entry: e)
                }
            }
        }
        .navigationTitle(e.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SeasonGrid: View {
    let entry: SeriesEntry

    var body: some View {
        let total = max(entry.details?.numberOfSeasons ?? 0, entry.groupSeasons.max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 6)], spacing: 6) {
                ForEach(1...total, id: \.self) { n in
                    cell(n)
                }
            }
            ForEach(entry.missingEps.keys.sorted(), id: \.self) { n in
                Text("T\(n): faltan " + (entry.missingEps[n] ?? []).map { "E\($0)" }.joined(separator: ", ")
                     + ((entry.group.seasons[String(n)]?.packed ?? 0) > 0 ? " (hay también pack: pueden estar dentro)" : ""))
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func cell(_ n: Int) -> some View {
        let have = entry.groupSeasons.contains(n)
        let have_eps = entry.group.seasons[String(n)]?.episodes.count ?? 0
        let tm = entry.details?.seasons?.first(where: { $0.seasonNumber == n })?.episodeCount
        let missEps = entry.missingEps[n] ?? []
        let partial = !missEps.isEmpty || (have && have_eps > 0 && (tm ?? 0) > have_eps && n < entry.airedSeasons
                                           && entry.missingEps.isEmpty)
        let future = !have && n > entry.airedSeasons && entry.details != nil
        let missing = entry.missing.contains(n)
        let color: Color = partial ? .orange : have ? .green : missing ? .red : future ? .blue : .gray
        let label = !missEps.isEmpty ? "T\(n) \(have_eps)/\(have_eps + missEps.count)"
            : partial ? "T\(n) \(have_eps)/\(tm ?? 0)" : "T\(n)"

        Text(label)
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if future {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [3]))
                }
            }
    }
}

// MARK: - Elegir otra ficha de TMDB

struct PickShowView: View {
    @EnvironmentObject var store: CatalogStore
    @Environment(\.dismiss) private var dismiss
    let entry: SeriesEntry
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var loading = false

    var body: some View {
        List {
            Section {
                TextField("Nombre en TMDB", text: $query)
                    .submitLabel(.search)
                    .onSubmit { Task { await runSearch() } }
            }
            ForEach(hits) { h in
                Button {
                    Task {
                        await store.setOverride(topicId: entry.id, tmdbId: h.id)
                        dismiss()
                    }
                } label: {
                    HStack(spacing: 12) {
                        Poster(url: h.posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w92" + $0) }, width: 36)
                        VStack(alignment: .leading) {
                            Text(h.name ?? "—").foregroundStyle(.primary)
                            Text(String((h.firstAirDate ?? "").prefix(4)))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Elegir ficha")
        .overlay { if loading { ProgressView() } }
        .task {
            query = entry.group.searchNames.first ?? entry.title
            await runSearch()
        }
    }

    private func runSearch() async {
        loading = true
        hits = await store.search(query: query)
        loading = false
    }
}
