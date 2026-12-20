import Foundation

// Decimal retains Huawei's 19-digit nanosecond timestamps; raw HTTP bodies are also retained verbatim.
enum JSONValue: Codable, Equatable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Decimal), bool(Bool), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode(Decimal.self) { self = .number(x) }
        else if let x = try? c.decode([String: JSONValue].self) { self = .object(x) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
    subscript(_ key: String) -> JSONValue { if case .object(let x) = self { return x[key] ?? .null }; return .null }
    var array: [JSONValue] { if case .array(let x) = self { return x }; return [] }
    var text: String? {
        switch self { case .string(let x): return x
        case .number(let x): return NSDecimalNumber(decimal: x).stringValue
        default: return nil }
    }
    var double: Double? {
        guard let t = text, let v = Double(t), v.isFinite else { return nil }; return v
    }
    var isTrue: Bool { self == .bool(true) }
    var pretty: String { (try? String(data: JSONEncoder.pretty.encode(self), encoding: .utf8)) ?? "null" }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601; return e
    }
}
extension JSONDecoder {
    static var dates: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

enum TimeUnit { case nanoseconds, milliseconds }
enum HuaweiTime {
    static func date(_ value: JSONValue, unit: TimeUnit) -> Date? {
        guard let n = value.double else { return nil }
        let seconds = n / (unit == .nanoseconds ? 1_000_000_000 : 1_000)
        guard seconds >= 946_684_800, seconds < 4_102_444_800 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
    static func ns(_ date: Date) -> String {
        // Request bounds use milliseconds, represented exactly as a nanosecond integer.
        String(Int64((date.timeIntervalSince1970 * 1000).rounded(.down))) + "000000"
    }
    static func ms(_ date: Date) -> String { String(Int64((date.timeIntervalSince1970 * 1000).rounded(.down))) }
}

struct HealthMeasurement: Codable, Identifiable, Equatable {
    var id: String
    var dataType: String
    var field: String
    var value: JSONValue
    var unit: String?
    var start: Date
    var end: Date
    var source: String
    var sourceName: String
    var kind: String // sample, healthRecord, workout, aggregate
    var timeZone: String?
    var rawStart: String
    var rawEnd: String
    var rawDocumentID: UUID
    var metricID: String {
        if dataType == "com.huawei.health.record.sleep" && field == "sleep_score" { return "sleepQuality" }
        return MetricCatalog.match(dataType)?.id ?? dataType
    }
    var number: Double? { value.double }
}

struct RawDocument: Codable, Identifiable {
    var id = UUID()
    var endpoint: String
    var fetchedAt = Date()
    var status: Int
    var body: String // Exact original UTF-8 body, including unknown fields and number spelling.
}

struct SyncIssue: Codable, Identifiable {
    var id = UUID()
    var category: String
    var message: String
    var endpoint: String?
}

struct Snapshot: Codable {
    var schemaVersion = 1
    var measurements: [HealthMeasurement] = []
    var documents: [RawDocument] = []
    var issues: [SyncIssue] = []
    var attemptAt: Date?
    var completedAt: Date?
    var rangeStart: Date?
    var rangeEnd: Date?
    var origin = "Huawei Health REST"
    var complete = false
    var grantedScopes: [String] = []
    static let empty = Snapshot()
}

struct Metric: Identifiable {
    var id: String
    var title: String
    var icon: String
    var typeFragments: [String]
    var primaryFields: [String]
    var unit: String?
    var sumDeltas = false
    var record = false
}

enum MetricCatalog {
    static let all: [Metric] = [
        Metric(id: "steps", title: "Шаги", icon: "figure.walk", typeFragments: ["steps.delta"], primaryFields: ["steps_delta"], unit: "шаг", sumDeltas: true),
        Metric(id: "distance", title: "Расстояние", icon: "location", typeFragments: ["distance.delta"], primaryFields: ["distance_delta"], unit: "м", sumDeltas: true),
        Metric(id: "energy", title: "Энергия", icon: "flame", typeFragments: ["calories.burnt"], primaryFields: ["calories"], unit: "ккал", sumDeltas: true),
        Metric(id: "heart", title: "Пульс", icon: "heart.fill", typeFragments: ["instantaneous.heart_rate", "exercise_heart_rate"], primaryFields: ["bpm", "heart_rate"], unit: "уд/мин"),
        Metric(id: "sleep", title: "Сон и фазы", icon: "moon.zzz", typeFragments: ["sleep"], primaryFields: [], unit: nil, record: true),
        Metric(id: "sleepQuality", title: "Качество сна", icon: "moon.stars", typeFragments: [], primaryFields: ["sleep_score"], unit: "балл"),
        Metric(id: "stress", title: "Стресс", icon: "waveform.path", typeFragments: ["stress"], primaryFields: ["score"], unit: "балл"),
        Metric(id: "oxygen", title: "Кислород SpO₂", icon: "lungs", typeFragments: ["spo2", "oxygen_saturation"], primaryFields: ["saturation", "spo2"], unit: "%"),
        Metric(id: "hrv", title: "Вариабельность пульса", icon: "waveform.path.ecg", typeFragments: ["hrv", "heart_rate_variability"], primaryFields: ["heartRateVariabilityRMSSD"], unit: "мс"),
        Metric(id: "weight", title: "Вес", icon: "scalemass", typeFragments: ["body_weight"], primaryFields: ["body_weight", "weight"], unit: "кг"),
        Metric(id: "workout", title: "Тренировки", icon: "figure.run", typeFragments: ["healthday.workout"], primaryFields: [], unit: nil, record: true),
        Metric(id: "pressure", title: "Давление", icon: "gauge.with.dots.needle.67percent", typeFragments: ["blood_pressure"], primaryFields: [], unit: nil),
        Metric(id: "glucose", title: "Глюкоза", icon: "drop", typeFragments: ["blood_glucose"], primaryFields: [], unit: nil),
        Metric(id: "temperature", title: "Температура", icon: "thermometer.medium", typeFragments: ["body_temperature"], primaryFields: [], unit: nil),
        Metric(id: "body", title: "Состав тела", icon: "figure.stand", typeFragments: ["body_fat", "body_water", "muscle", "body.mass", "bmi"], primaryFields: [], unit: nil),
        Metric(id: "respiration", title: "Дыхание", icon: "wind", typeFragments: ["respiratory", "breathing"], primaryFields: [], unit: nil),
        Metric(id: "ecg", title: "ЭКГ и события сердца", icon: "heart.text.clipboard", typeFragments: ["ecg", "tachycardia", "bradycardia", "arrhythmia"], primaryFields: [], unit: nil, record: true),
        Metric(id: "cycle", title: "Данные цикла", icon: "calendar", typeFragments: ["menstrual", "menstruation"], primaryFields: [], unit: nil, record: true),
        Metric(id: "activity", title: "Другие показатели", icon: "chart.bar.xaxis", typeFragments: ["steps.rate", "speed", "power", "height", "resistance", "vo2", "altitude", "pedaling", "intensity"], primaryFields: [], unit: nil)
    ]
    static func match(_ type: String) -> Metric? { all.first { m in m.typeFragments.contains { type.lowercased().contains($0) } } }
    static func unit(type: String, field: String) -> String? {
        if type == "com.huawei.health.record.sleep" {
            if ["all_sleep_time", "light_sleep_time", "deep_sleep_time", "dream_time", "awake_time"].contains(field) { return "мин" }
            if ["sleep_score", "deep_sleep_part"].contains(field) { return "балл" }
            if ["fall_asleep_time", "wakeup_time", "go_bed_time", "prepare_sleep_time", "off_bed_time"].contains(field) { return "мс UTC" }
            if field == "wakeup_count" { return "раз" }
        }
        guard let m = match(type), m.primaryFields.contains(field) else { return nil }; return m.unit
    }
}
