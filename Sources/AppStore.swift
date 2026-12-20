import Foundation
import SwiftUI

@MainActor final class HealthStore: ObservableObject {
    @Published var snapshot = Snapshot.empty
    @Published var config = ConnectionConfig()
    @Published var busy = false
    @Published var connected = false
    @Published var error: String?
    @Published var exportURLs: [String: URL] = [:]
    @Published var selectedDays = 1
    private let login = WebLogin()
    private var loaded = false
    private var lastAutoSync: Date?
    private var latestAttempt = Snapshot.empty
    private var exportFolder: URL { ProtectedFiles.directory.appendingPathComponent("Reports", isDirectory: true) }
    var theme: ColorScheme? { config.theme == "dark" ? .dark : config.theme == "light" ? .light : nil }
    var from: Date { Date().addingTimeInterval(-Double(selectedDays) * 86400) }
    var visibleRows: [HealthMeasurement] { Summarizer.rows(snapshot, from: from, to: Date()) }

    func load() async {
        guard !loaded else { return }; loaded = true
        do {
            try ProtectedFiles.prepare(ProtectedFiles.directory)
            let settings = ProtectedFiles.directory.appendingPathComponent("settings.json")
            if FileManager.default.fileExists(atPath: settings.path) { config = try JSONDecoder.dates.decode(ConnectionConfig.self, from: Data(contentsOf: settings)) }
            let cache = ProtectedFiles.directory.appendingPathComponent("history.json")
            if FileManager.default.fileExists(atPath: cache.path) { snapshot = try JSONDecoder.dates.decode(Snapshot.self, from: Data(contentsOf: cache)) }
            connected = try await TokenVault.shared.tokens() != nil
            try clearReports()
        } catch { self.error = "Не удалось загрузить локальное хранилище: " + error.localizedDescription }
    }
    func saveConfig(pairing: String? = nil) {
        do {
            if let pairing, !pairing.isEmpty { try SecureStore.write(Data(pairing.utf8), key: "pairing") }
            try ProtectedFiles.prepare(ProtectedFiles.directory)
            try ProtectedFiles.write(JSONEncoder.pretty.encode(config), to: ProtectedFiles.directory.appendingPathComponent("settings.json"))
        } catch { self.error = error.localizedDescription }
    }
    func connect() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do {
            let metadata = try await Broker.request(config: config, path: "config")
            guard let client = metadata["client_id"].text, !client.isEmpty else { throw AppError.message("OAuth-сервер не настроен") }
            config.clientID = client
            config.scopes = metadata["scopes"].array.compactMap(\.text)
            config.recordTypes = metadata["record_types"].array.compactMap(\.text)
            saveConfig()
            let tokens = try await login.signIn(config: config)
            if !snapshot.measurements.isEmpty || !snapshot.documents.isEmpty {
                let archive = ProtectedFiles.directory.appendingPathComponent("history-" + UUID().uuidString + ".json")
                try ProtectedFiles.write(JSONEncoder.pretty.encode(snapshot), to: archive)
            }
            try ProtectedFiles.write(JSONEncoder.pretty.encode(Snapshot.empty), to: ProtectedFiles.directory.appendingPathComponent("history.json"))
            try clearReports(); snapshot = .empty; latestAttempt = .empty
            try await TokenVault.shared.save(tokens); connected = true
        } catch { self.error = error.localizedDescription }
    }
    func disconnect() async {
        guard !busy else { return }
        do {
            try await TokenVault.shared.clear(); connected = false
            // Removing local credentials does not silently claim server-side revocation.
        } catch { self.error = error.localizedDescription }
    }
    func synchronize(days: Int? = nil, endingAt end: Date = Date()) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        let start = end.addingTimeInterval(-Double(days ?? selectedDays) * 86400)
        latestAttempt = await HuaweiAPI(config: config).synchronize(from: start, to: end)
        var merged = latestAttempt
        merged.completedAt = latestAttempt.completedAt ?? snapshot.completedAt
        merged.measurements = Normalizer.deduplicate(snapshot.measurements + latestAttempt.measurements)
        merged.documents = snapshot.documents + latestAttempt.documents
        // History is local; no health information is written to UserDefaults or telemetry.
        snapshot = merged; lastAutoSync = Date()
        do { try ProtectedFiles.write(JSONEncoder.pretty.encode(snapshot), to: ProtectedFiles.directory.appendingPathComponent("history.json")) }
        catch { self.error = "Не удалось сохранить историю: " + error.localizedDescription }
    }
    func autoSyncIfNeeded() async {
        guard loaded, connected, config.autoSync, !busy,
              (lastAutoSync ?? .distantPast).timeIntervalSinceNow < -900 else { return }
        await synchronize()
    }
    func createReport() async {
        guard !busy else { return }
        let end = Date()
        await synchronize(days: 1, endingAt: end)
        busy = true; defer { busy = false }
        do {
            try clearReports(); try ProtectedFiles.prepare(exportFolder)
            // Export this exact sync attempt, never silently substitute older cached measurements.
            let files = try ReportExporter.files(snapshot: latestAttempt, now: end)
            for (name, data) in files {
                let url = exportFolder.appendingPathComponent(name)
                try ProtectedFiles.write(data, to: url); exportURLs[name] = url
            }
            let zip = exportFolder.appendingPathComponent("HealthDay-24h.zip")
            try ProtectedFiles.write(StoredZIP.archive(files), to: zip); exportURLs["HealthDay-24h.zip"] = zip
        } catch { self.error = "Не удалось создать отчёт: " + error.localizedDescription }
    }
    func clearReports() throws {
        exportURLs = [:]
        if FileManager.default.fileExists(atPath: exportFolder.path) { try FileManager.default.removeItem(at: exportFolder) }
    }
    func eraseAll() async {
        guard !busy else { return }
        do {
            try await TokenVault.shared.clear(); try SecureStore.delete("pairing")
            if FileManager.default.fileExists(atPath: ProtectedFiles.directory.path) { try FileManager.default.removeItem(at: ProtectedFiles.directory) }
            snapshot = .empty; latestAttempt = .empty; config = ConnectionConfig(); connected = false; exportURLs = [:]
            try ProtectedFiles.prepare(ProtectedFiles.directory)
        } catch { self.error = error.localizedDescription }
    }
}
