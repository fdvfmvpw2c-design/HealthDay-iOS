import Foundation

enum Normalizer {
    // Unknown types and fields remain available in the history and in raw_data.json.
    static func samples(_ point: JSONValue, source: String, sourceName: String, document: UUID,
                        fallbackType: String = "", kind: String = "sample", unit: TimeUnit = .nanoseconds) -> [HealthMeasurement] {
        guard let start = HuaweiTime.date(point["startTime"], unit: unit),
              let end = HuaweiTime.date(point["endTime"], unit: unit), end >= start else { return [] }
        let type = point["dataTypeName"].text ?? fallbackType
        let values = point["value"].array
        return values.enumerated().map { index, field in
            let name = field["fieldName"].text ?? "unknown_field_\(index)"
            let keys = ["floatValue", "integerValue", "longValue", "stringValue", "doubleValue", "mapValue"]
            let value = keys.map { field[$0] }.first { $0 != .null } ?? field
            let rawStart = point["startTime"].text ?? ""
            let rawEnd = point["endTime"].text ?? ""
            let stable = [source, type, rawStart, rawEnd, name].joined(separator: "|")
            return HealthMeasurement(id: stable, dataType: type, field: name, value: value,
                unit: MetricCatalog.unit(type: type, field: name), start: start, end: end, source: source,
                sourceName: sourceName, kind: kind, timeZone: point["timeZone"].text,
                rawStart: rawStart, rawEnd: rawEnd, rawDocumentID: document)
        }
    }
    static func record(_ record: JSONValue, document: UUID, workout: Bool) -> [HealthMeasurement] {
        let unit: TimeUnit = workout ? .milliseconds : .nanoseconds
        let type = workout ? "healthday.workout" : (record["dataTypeName"].text ?? "unknown.healthRecord")
        let source = record["dataCollectorId"].text ?? record["originalDataCollectorId"].text ?? record["collectorId"].text ?? (workout ? "Huawei:workouts" : "Huawei:healthRecords")
        let sourceName = record["appInfo"]["appName"].text ?? "Huawei Health"
        var result = samples(record, source: source, sourceName: sourceName, document: document,
                             fallbackType: type, kind: workout ? "workout" : "healthRecord", unit: unit)
        if let start = HuaweiTime.date(record["startTime"], unit: unit), let end = HuaweiTime.date(record["endTime"], unit: unit), end >= start {
            let recordID = record["id"].text ?? "\(record["startTime"].text ?? "")-\(record["endTime"].text ?? "")"
            result.append(HealthMeasurement(id: "\(source)|\(type)|\(recordID)|record", dataType: type,
                field: "record", value: record, unit: nil, start: start, end: end, source: source, sourceName: sourceName,
                kind: workout ? "workout" : "healthRecord", timeZone: record["timeZone"].text,
                rawStart: record["startTime"].text ?? "", rawEnd: record["endTime"].text ?? "", rawDocumentID: document))
        }
        // Traverse associated sample datasets; record envelope remains intact as well.
        func visit(_ node: JSONValue, path: String, inheritedSource: String) {
            switch node {
            case .object(let o):
                let nestedSource = node["dataCollectorId"].text ?? inheritedSource
                if o["dataTypeName"] != nil, o["startTime"] != nil, o["endTime"] != nil, o["value"] != nil {
                    result += samples(node, source: nestedSource, sourceName: sourceName, document: document,
                                      kind: path.lowercased().contains("summary") ? "aggregate" : "sample")
                } else {
                    for (key, value) in o { visit(value, path: path + "." + key, inheritedSource: nestedSource) }
                }
            case .array(let a): for item in a { visit(item, path: path, inheritedSource: inheritedSource) }
            default: break
            }
        }
        for key in ["subData", "sampleSets", "dataSet", "dataSets", "activitySummary", "activityDetail", "healthRecordSummary", "healthRecordDetail"] {
            visit(record[key], path: key, inheritedSource: source)
        }
        return result
    }
    static func deduplicate(_ rows: [HealthMeasurement]) -> [HealthMeasurement] {
        // Later fetched values replace corrected values with the same stable identity.
        var map: [String: HealthMeasurement] = [:]; for row in rows { map[row.id] = row }
        return map.values.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }
}
