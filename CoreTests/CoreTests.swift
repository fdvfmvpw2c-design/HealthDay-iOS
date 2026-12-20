import XCTest
#if canImport(HealthDayCore)
@testable import HealthDayCore
#else
@testable import HealthDay
#endif

final class CoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private func row(source: String = "watch", startOffset: Double = 0, endOffset: Double = 10, value: Double = 20) -> HealthMeasurement {
        HealthMeasurement(id: UUID().uuidString, dataType: "com.huawei.continuous.steps.delta", field: "steps_delta", value: .number(Decimal(value)), unit: "шаг",
            start: start.addingTimeInterval(startOffset), end: start.addingTimeInterval(endOffset), source: source, sourceName: "Test",
            kind: "sample", rawStart: "1700000000000000000", rawEnd: "1700000010000000000", rawDocumentID: UUID())
    }
    func testNanosecondTimestampRemainsExact() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("{\"startTime\":1700000000123456789}".utf8))
        XCTAssertEqual(json["startTime"].text, "1700000000123456789")
        let encoded = try JSONEncoder.pretty.encode(json)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("1700000000123456789"))
        XCTAssertNotNil(HuaweiTime.date(json["startTime"], unit: .nanoseconds))
        XCTAssertNil(HuaweiTime.date(json["startTime"], unit: .milliseconds))
        XCTAssertEqual(HuaweiTime.ns(start), "1700000000000000000")
    }
    func testAbsentFieldIsNotZero() throws {
        let metric = MetricCatalog.all.first { $0.id == "steps" }!
        let s = Summarizer.summarize(metric, rows: [], from: start, to: start.addingTimeInterval(100))
        XCTAssertNil(s.value); XCTAssertEqual(s.measurementCount, 0)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("{\"integerValue\":0}".utf8))
        XCTAssertEqual(json["integerValue"].double, 0)
        XCTAssertNil(json["missing"].double)
    }
    func testOverlapsMultipleSourcesAndBoundaryCrossingAreNotSummed() {
        let metric = MetricCatalog.all.first { $0.id == "steps" }!
        let end = start.addingTimeInterval(100)
        XCTAssertEqual(Summarizer.summarize(metric, rows: [row(), row(startOffset: 10, endOffset: 20)], from: start, to: end).value, 40)
        XCTAssertNil(Summarizer.summarize(metric, rows: [row(), row(source: "phone")], from: start, to: end).value)
        XCTAssertNil(Summarizer.summarize(metric, rows: [row(), row(startOffset: 5, endOffset: 15)], from: start, to: end).value)
        XCTAssertNil(Summarizer.summarize(metric, rows: [row(startOffset: -5)], from: start, to: end).value)
        var derived = row(); derived.kind = "aggregate"
        XCTAssertNil(Summarizer.summarize(metric, rows: [derived], from: start, to: end).value)
    }
    func testNormalizerPreservesUnknownFieldsAndRejectsBadTime() throws {
        let point = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"startTime":1700000000123456789,"endTime":"1700000010000000000","dataTypeName":"com.huawei.new_type","value":[{"fieldName":"new_field","mapValue":[{"key":"unknown","value":17}]}]}
        """.utf8))
        let rows = Normalizer.samples(point, source: "watch", sourceName: "Watch", document: UUID())
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].rawStart, "1700000000123456789")
        XCTAssertEqual(rows[0].value, point["value"].array[0]["mapValue"]); XCTAssertNil(rows[0].unit)
        XCTAssertTrue(Normalizer.samples(.object([:]), source: "watch", sourceName: "Watch", document: UUID()).isEmpty)
    }
    func testCorrectionsReplaceStableSample() {
        var a = row(); var b = a; b.value = .number(25)
        a.value = .number(20)
        XCTAssertEqual(Normalizer.deduplicate([a, b]), [b])
    }
    func testCSVQuotesNewlinesAndDefusesFormulas() {
        XCTAssertEqual(CSV.cell("a,\"b\"\nc"), "\"a,\"\"b\"\"\nc\"")
        XCTAssertEqual(CSV.cell("=HYPERLINK(\"x\")"), "\"'=HYPERLINK(\"\"x\"\")\"")
        XCTAssertTrue(CSV.cell("  @SUM(1)").contains("'"))
        let csv = CSV.measurements([row()]); XCTAssertTrue(csv.contains("raw_document_id")); XCTAssertTrue(csv.contains("1700000000000000000"))
    }
    func testWorkoutMillisecondsAndOriginalPayload() throws {
        let data = Data("""
        {"id":"w1","startTime":1700000000000,"endTime":1700003600000,"activityType":56,"name":"run"}
        """.utf8)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let rows = Normalizer.record(json, document: UUID(), workout: true)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].value, json)
        XCTAssertEqual(rows[0].start, start); XCTAssertEqual(rows[0].metricID, "workout")
    }
    func testReportFilesMissingDataAndArchiveIntegrity() throws {
        let end = start.addingTimeInterval(86400)
        var snapshot = Snapshot(); snapshot.attemptAt = end
        snapshot.issues = [SyncIssue(category: "Test", message: "No permission")]
        let files = try ReportExporter.files(snapshot: snapshot, now: end)
        XCTAssertEqual(Set(files.keys), Set(["summary.json", "measurements.csv", "raw_data.json", "report.md", "instructions.txt"]))
        let json = try JSONDecoder().decode(JSONValue.self, from: files["summary.json"]!)
        XCTAssertEqual(json["syncComplete"], .bool(false)); XCTAssertEqual(json["measurementCount"].double, 0)
        XCTAssertTrue(json["metrics"].array.allSatisfy { $0["value"] == .null })
        let zip = try StoredZIP.archive(files)
        XCTAssertEqual(Array(zip.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(StoredZIP.crc32(Data("123456789".utf8)), 0xcbf43926)
        #if os(macOS)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: temp) }
        try zip.write(to: temp)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); process.arguments = ["-t", temp.path]
        try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        #endif
    }
}
