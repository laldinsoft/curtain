import XCTest
@testable import CurtainCore

final class OptionsAndRestoreTests: XCTestCase {
    func testOptionsDefaultOnAndRoundTrip() {
        let name = "curtain-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(CurtainOptions(defaults: defaults), CurtainOptions())
        var o = CurtainOptions()
        o[.keepAwake] = false
        o[.dimDisplay] = false
        o.save(to: defaults)
        let back = CurtainOptions(defaults: defaults)
        XCTAssertTrue(back.keyboardLightOff)
        XCTAssertFalse(back.dimDisplay)
        XCTAssertFalse(back.keepAwake)
        XCTAssertTrue(back.autoCheckUpdates)
        XCTAssertTrue(back.autoInstallUpdates)
    }

    func testUpdateSwitchesDefaultOnAndRoundTrip() {
        let name = "curtain-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        // Someone upgrading from 0.3.0 has saved the three old keys only; the new ones default on.
        defaults.set(false, forKey: "keepAwake")
        let old = CurtainOptions(defaults: defaults)
        XCTAssertFalse(old.keepAwake)
        XCTAssertTrue(old.autoCheckUpdates)
        XCTAssertTrue(old.installsUpdatesAutomatically)

        var o = old
        o[.autoInstallUpdates] = false
        o.save(to: defaults)
        XCTAssertFalse(CurtainOptions(defaults: defaults).autoInstallUpdates)
        XCTAssertTrue(CurtainOptions(defaults: defaults).autoCheckUpdates)

        // With checking off, nothing installs by itself, whatever the install switch says.
        o = CurtainOptions(autoCheckUpdates: false, autoInstallUpdates: true)
        XCTAssertFalse(o.installsUpdatesAutomatically)
        XCTAssertEqual(CurtainOptions.Key.allCases.count, 5)
    }

    private func tempStore() -> RestoreStore {
        RestoreStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("curtain-tests-\(UUID().uuidString)/restore.json"))
    }

    func testRestoreRoundTrip() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        XCTAssertNil(store.load())
        let record = RestoreRecord(savedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                   displays: [.init(id: 1, brightness: 0.334)],
                                   keyboards: [.init(id: 95_158_272, brightness: 0.228, autoBrightness: true)])
        try store.save(record)
        XCTAssertEqual(store.load(), record)
        store.clear()
        XCTAssertNil(store.load())
    }

    func testDamagedRecordIsDropped() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testEmptyRecord() {
        XCTAssertTrue(RestoreRecord().isEmpty)
        XCTAssertFalse(RestoreRecord(keyboards: [.init(id: 1, brightness: 0, autoBrightness: false)]).isEmpty)
    }
}
