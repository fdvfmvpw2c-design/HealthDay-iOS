import Foundation

actor HuaweiAPI {
    let config: ConnectionConfig
    private let root = URL(string: "https://health-api.cloud.huawei.com/healthkit/v2/")!
    private var snapshot = Snapshot.empty
    private var responseBytes = 0
    init(config: ConnectionConfig) { self.config = config }

    func synchronize(from: Date, to: Date) async -> Snapshot {
        snapshot = Snapshot(); snapshot.attemptAt = Date(); snapshot.rangeStart = from; snapshot.rangeEnd = to
        responseBytes = 0
        do {
            guard from < to, to.timeIntervalSince(from) <= 31 * 86400 else { throw AppError.message("Период запроса должен быть от 1 секунды до 31 дня") }
            let tokens = try await TokenVault.shared.tokens()
            snapshot.grantedScopes = tokens?.scopes ?? []
            guard tokens != nil else { throw AppError.message("Huawei ID ещё не подключён") }
            guard !config.clientID.isEmpty else { throw AppError.message("Не настроен Client ID Huawei") }
            let collectors = try await listCollectors()
            var recordTypes = Set(config.recordTypes)
            let effectiveScopes = (tokens?.scopes.isEmpty == false ? tokens?.scopes : config.scopes) ?? []
            if effectiveScopes.contains("https://www.huawei.com/healthkit/sleep.read") { recordTypes.insert("com.huawei.health.record.sleep") }
            for collector in collectors {
                try Task.checkCancellation()
                let type = collector["collectorDataType"]["name"].text ?? ""
                if type == "com.huawei.continuous.sleep.fragment" || type == "com.huawei.sleep.on_off_bed_record" {
                    recordTypes.insert("com.huawei.health.record.sleep"); continue
                }
                if type.contains("health.record") || type.contains("ecg_record") {
                    recordTypes.insert(type); continue
                }
                do { try await readSamples(collector, from: from, to: to) }
                catch { addIssue(error, category: type.isEmpty ? "Источник" : type) }
            }
            for type in recordTypes.sorted() {
                try Task.checkCancellation()
                do { try await readRecords(type: type, from: from, to: to) }
                catch { addIssue(error, category: type) }
            }
            let hasWorkoutScope = effectiveScopes.contains { $0.contains("activityrecord") && $0.hasSuffix(".read") }
            if hasWorkoutScope {
                do { try await readWorkouts(from: from, to: to) }
                catch { addIssue(error, category: "Тренировки") }
            }
            if collectors.isEmpty && recordTypes.isEmpty && !hasWorkoutScope {
                snapshot.issues.append(SyncIssue(category: "Данные", message: "API не вернул видимых источников. Проверьте scopes, облачную синхронизацию и согласие в Huawei Health"))
            }
        } catch { addIssue(error, category: "Подключение") }
        snapshot.measurements = Normalizer.deduplicate(snapshot.measurements)
        snapshot.complete = snapshot.issues.isEmpty
        if snapshot.complete { snapshot.completedAt = Date() }
        return snapshot
    }
    private func addIssue(_ error: Error, category: String) {
        snapshot.issues.append(SyncIssue(category: category, message: error.localizedDescription))
    }
    private func request(path: [String], query: [URLQueryItem] = []) async throws -> (JSONValue, UUID) {
        try Task.checkCancellation()
        guard responseBytes < 50_000_000 else { throw AppError.message("Достигнут лимит 50 МБ на синхронизацию; сократите период. Отчёт неполный") }
        var url = root
        for component in path { url.appendPathComponent(component) }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.queryItems = query.isEmpty ? nil : query
        guard let endpoint = parts.url else { throw AppError.message("Ошибка параметров запроса") }
        var refreshed = false
        for attempt in 0..<4 {
            try Task.checkCancellation()
            var req = URLRequest(url: endpoint)
            req.setValue("Bearer " + (try await TokenVault.shared.access(config: config)), forHTTPHeaderField: "Authorization")
            req.setValue(config.clientID, forHTTPHeaderField: "x-client-id")
            req.setValue("1.0.0", forHTTPHeaderField: "x-version")
            req.setValue(UUID().uuidString, forHTTPHeaderField: "x-caller-trace-id")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await Network.session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw AppError.message("Нет ответа Huawei") }
            responseBytes += data.count
            guard responseBytes <= 50_000_000, data.count <= 10_000_000 else { throw AppError.message("Ответ превышает безопасный размер; сократите период. Синхронизация неполная") }
            if http.statusCode == 401 && !refreshed {
                _ = try await TokenVault.shared.access(config: config, force: true); refreshed = true; continue
            }
            if (http.statusCode == 429 || (500...599).contains(http.statusCode)) && attempt < 3 {
                let retry = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? pow(2, Double(attempt + 1))
                guard retry <= 30 else { throw AppError.message("Huawei просит повторить позже; синхронизация остановлена (HTTP \(http.statusCode))") }
                try await Task.sleep(nanoseconds: UInt64(max(1, retry) * 1_000_000_000)); continue
            }
            let document = RawDocument(endpoint: endpoint.absoluteString, status: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? "[Response was not UTF-8]")
            snapshot.documents.append(document)
            guard (200...299).contains(http.statusCode) else {
                let text: String
                switch http.statusCode {
                case 401: text = "Сеанс Huawei истёк; подключите Huawei ID повторно"
                case 403: text = "Доступ запрещён: проверьте одобренные scopes и согласие в Huawei Health"
                case 429: text = "Превышен лимит запросов Huawei; повторите позже"
                case 400: text = "Huawei отклонил параметры или запрос исторических данных"
                default: text = "Ошибка Huawei HTTP \(http.statusCode)"
                }
                throw AppError.message(text)
            }
            if http.value(forHTTPHeaderField: "x-health-app-privacy") == "2" {
                throw AppError.message("В Huawei Health не разрешено открытие данных для Health Service Kit")
            }
            let body = try JSONDecoder().decode(JSONValue.self, from: data)
            guard body["error"] == .null else { throw AppError.message("Huawei вернул ошибку внутри ответа; исходный ответ сохранён локально") }
            return (body, document.id)
        }
        throw AppError.message("Не удалось обновить авторизацию Huawei")
    }
    private func listCollectors() async throws -> [JSONValue] {
        var result: [JSONValue] = [], cursor: String?, seen = Set<String>()
        for _ in 0..<1000 {
            let (body, _) = try await request(path: ["dataCollectors"], query: cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
            guard case .array(let items) = body["dataCollector"] else { throw AppError.message("Неизвестная структура списка источников Huawei") }
            result += items
            guard let next = body["cursor"].text, !next.isEmpty else { return result }
            guard seen.insert(next).inserted else { throw AppError.message("Huawei повторил курсор источников; список неполный") }
            cursor = next
        }
        throw AppError.message("Превышен предел страниц источников")
    }
    private func readSamples(_ collector: JSONValue, from: Date, to: Date) async throws {
        guard let id = collector["collectorId"].text else { throw AppError.message("Источник без collectorId") }
        let name = collector["name"].text ?? collector["deviceInfo"]["modelNum"].text ?? collector["appInfo"]["appName"].text ?? "Huawei Health"
        var cursor: String?, seen = Set<String>()
        for _ in 0..<1000 {
            var query = [URLQueryItem(name: "limit", value: "2000")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let (body, doc) = try await request(path: ["dataCollectors", id, "sampleSets", HuaweiTime.ns(from) + "-" + HuaweiTime.ns(to)], query: query)
            guard case .array(let points) = body["samplePoints"] else { throw AppError.message("В ответе нет samplePoints; формат Huawei не распознан") }
            var invalid = 0
            for point in points {
                let normalized = Normalizer.samples(point, source: id, sourceName: name, document: doc,
                    fallbackType: collector["collectorDataType"]["name"].text ?? "",
                    kind: (collector["collectorDataType"]["name"].text ?? "").contains("statistics") ? "aggregate" : "sample")
                if normalized.isEmpty { invalid += 1 }
                snapshot.measurements += normalized
            }
            if invalid > 0 { snapshot.issues.append(SyncIssue(category: "Формат", message: "Не разобрано точек: \(invalid). Они сохранены в raw_data.json")) }
            guard let next = body["cursor"].text, !next.isEmpty else { return }
            guard seen.insert(next).inserted else { throw AppError.message("Повторный курсор измерений; данные неполные") }
            cursor = next
        }
        throw AppError.message("Превышен предел страниц измерений")
    }
    private func readRecords(type: String, from: Date, to: Date) async throws {
        var query = [
            URLQueryItem(name: "startTime", value: HuaweiTime.ns(from)), URLQueryItem(name: "endTime", value: HuaweiTime.ns(to)),
            URLQueryItem(name: "dataType", value: type)]
        if type == "com.huawei.health.record.sleep" {
            query += ["com.huawei.continuous.sleep.fragment", "com.huawei.sleep.on_off_bed_record"].map { URLQueryItem(name: "subDataType", value: $0) }
        }
        let (body, doc) = try await request(path: ["healthRecords"], query: query)
        guard case .array(let records) = body["healthRecords"] else { throw AppError.message("Формат healthRecords не распознан") }
        for record in records { snapshot.measurements += Normalizer.record(record, document: doc, workout: false) }
        if body["hasMoreData"].isTrue || !(body["cursor"].text ?? "").isEmpty {
            throw AppError.message("Huawei вернул продолжение healthRecords, не описанное выбранным методом. Данные неполные; сократите период")
        }
    }
    private func readWorkouts(from: Date, to: Date) async throws {
        var cursor: String?, seen = Set<String>()
        for _ in 0..<1000 {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [
                URLQueryItem(name: "startTime", value: HuaweiTime.ms(from)), URLQueryItem(name: "endTime", value: HuaweiTime.ms(to))]
            let (body, doc) = try await request(path: ["activityRecords"], query: query)
            for record in body["activityRecord"].array { snapshot.measurements += Normalizer.record(record, document: doc, workout: true) }
            guard body["hasMoreData"].isTrue else { return }
            guard let next = body["cursor"].text, !next.isEmpty, seen.insert(next).inserted else { throw AppError.message("Нет корректного курсора тренировок; список неполный") }
            cursor = next
        }
        throw AppError.message("Превышен предел страниц тренировок")
    }
}
