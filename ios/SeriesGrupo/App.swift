import SwiftUI

@main
struct SeriesGrupoApp: App {
    @StateObject private var store = CatalogStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .task {
                    await store.refreshIfStale()
                    await store.flushPending()
                }
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            SeriesListView()
                .tabItem { Label("Series", systemImage: "tv") }
            OthersView()
                .tabItem { Label("Películas", systemImage: "film.stack") }
            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
        }
        .tint(.brand)
    }
}
