import Foundation

struct MetricSummary: Codable {
    var metric: String
    var title: String
    var measurementCount: Int
    var sourceCount: Int
    var value: Double?
    var unit: String?
    var method: String
    var warning: String?
}

enum Summarizer {
    static func rows(_ snapshot: Snapshot, from: Date, to: Date) -> [HealthMeasurement] {
        // Include intersecting intervals; totals below reject intervals crossing report bounds.
        snapshot.measurements.filter { $0.start < to && $0.end >= from }
    }
    static func summarize(_ metric: Metric, rows: [HealthMeasurement], from: Date, to: Date) -> MetricSummary {
        let matching = rows.filter { $0.metricID == metric.id }
        let candidates = matching.filter { metric.primaryFields.contains($0.field) && ($0.kind == "sample" || (metric.id == "sleepQuality" && $0.kind == "healthRecord")) && $0.number != nil }
        let sources = Set(matching.map(\.source))
        var s = MetricSummary(metric: metric.id, title: metric.title, measurementCount: matching.count,
            sourceCount: sources.count, value: nil, unit: metric.unit,
            method: "Сохранены отдельные поля и исходные записи", warning: nil)
        guard !matching.isEmpty else { s.method = "Измерения не получены"; return s }
        if metric.record {
            s.method = "Записей: \(matching.filter { $0.field == "record" }.count). Поля и фазы — в истории"
            return s
        }
        guard !candidates.isEmpty else { s.unit = nil; return s }
        guard Set(candidates.map(\.source)).count == 1 else {
            s.warning = "Несколько источников: общий итог не вычислен, чтобы избежать двойного учёта"
            return s
        }
        if metric.sumDeltas {
            let sorted = candidates.sorted { $0.start < $1.start }
            guard sorted.allSatisfy({ $0.start >= from && $0.end <= to }) else {
                s.warning = "Есть интервалы за границами периода: точный итог неизвестен"; return s
            }
            for pair in zip(sorted, sorted.dropFirst()) where pair.0.end > pair.1.start {
                s.warning = "Перекрывающиеся интервалы: точный итог неизвестен"; return s
            }
            s.value = candidates.compactMap(\.number).reduce(0, +)
            s.method = "Сумма полученных непересекающихся интервалов; покрытие периода не гарантировано"
        } else {
            s.value = candidates.max(by: { $0.start < $1.start })?.number
            s.method = "Последнее полученное измерение в выбранном периоде"
        }
        return s
    }
}
