import SwiftUI

@main struct HealthDayApp: App {
    @StateObject private var store = HealthStore()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(store).preferredColorScheme(store.theme)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .task { await store.load(); await store.autoSyncIfNeeded() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await store.autoSyncIfNeeded() } }
                }
                .alert("HealthDay", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                    Button("Понятно", role: .cancel) { store.error = nil }
                } message: { Text(store.error ?? "") }
                .privacySensitive()
        }
    }
}
