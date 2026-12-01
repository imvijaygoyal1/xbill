//
//  HangReportStoreTests.swift
//  xBillTests
//
//  HANG-01. MetricKit hands the app hang reports; the store keeps them on the phone so a person
//  can choose to share them. `MXHangDiagnostic` has no public initializer, so the store takes the
//  report's JSON — exactly what `jsonRepresentation()` returns — and these tests feed it directly.
//

import Foundation
import Testing
@testable import xBill

@Suite("Hang report store")
struct HangReportStoreTests {

    private func makeStore(max: Int = 3) -> (HangReportStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HangReportStoreTests-\(UUID().uuidString)")
        return (HangReportStore(directory: dir, maxReports: max), dir)
    }

    private func json(_ tag: String) -> Data { Data("{\"tag\":\"\(tag)\"}".utf8) }
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 86_400) }

    @Test("no reports until one arrives")
    func emptyByDefault() {
        let (store, _) = makeStore()
        #expect(store.reportURLs().isEmpty)
    }

    @Test("a saved report is listed and holds exactly the JSON MetricKit gave")
    func savesVerbatim() throws {
        let (store, _) = makeStore()
        try store.save(json("a"), receivedAt: day(1))
        let urls = store.reportURLs()
        #expect(urls.count == 1)
        #expect(try Data(contentsOf: urls[0]) == json("a"))
    }

    @Test("reports are listed newest first")
    func newestFirst() throws {
        let (store, _) = makeStore()
        try store.save(json("old"), receivedAt: day(1))
        try store.save(json("new"), receivedAt: day(3))
        try store.save(json("mid"), receivedAt: day(2))
        let tags = try store.reportURLs().map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(tags == ["{\"tag\":\"new\"}", "{\"tag\":\"mid\"}", "{\"tag\":\"old\"}"])
    }

    /// The store must not grow without bound on a phone that hangs often.
    @Test("only the newest reports are kept, up to the cap")
    func pruneKeepsNewest() throws {
        let (store, _) = makeStore(max: 2)
        for n in 1...5 { try store.save(json("\(n)"), receivedAt: day(n)) }
        let tags = try store.reportURLs().map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(tags == ["{\"tag\":\"5\"}", "{\"tag\":\"4\"}"])
    }

    /// Two payloads can arrive with the same timestamp; neither may overwrite the other.
    @Test("two reports at the same moment are both kept")
    func sameTimestampBothKept() throws {
        let (store, _) = makeStore()
        try store.save(json("x"), receivedAt: day(1))
        try store.save(json("y"), receivedAt: day(1))
        #expect(store.reportURLs().count == 2)
    }

    /// Only files the store wrote are offered for sharing, so a stray file in the directory can
    /// never be sent by accident.
    @Test("files the store did not write are not listed")
    func ignoresForeignFiles() throws {
        let (store, dir) = makeStore()
        try store.save(json("a"), receivedAt: day(1))
        try Data("secret".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        #expect(store.reportURLs().count == 1)
    }
}
