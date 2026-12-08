import SwiftUI

@main
struct SeriesGrupoApp: App {
    @StateObject private var store = CatalogStore()
    @StateObject private var telegram = TelegramService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(telegram)
                .task {
                    telegram.attach(store)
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
