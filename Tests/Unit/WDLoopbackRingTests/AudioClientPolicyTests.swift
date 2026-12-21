import WDLoopbackRingBridge
import XCTest

/// CL-020: only the host's bundle ID may start IO on the hidden tap and feed devices.
final class AudioClientPolicyTests: XCTestCase {
    private var table = WDClientTable()
    private var ids = WDHostBundleIDs()
    private let tap: UInt32 = 10
    private let feed: UInt32 = 12

    override func setUp() {
        super.setUp()
        table = WDClientTable()
        wd_host_ids_reset(&ids)
    }

    func testOnlyTheHostBundleIDMatches() {
        XCTAssertTrue(wd_host_ids_contains(&ids, "dev.wireddisplay.host"))
        XCTAssertFalse(wd_host_ids_contains(&ids, "dev.wireddisplay.host.evil"))
        XCTAssertFalse(wd_host_ids_contains(&ids, "DEV.WIREDDISPLAY.HOST"))
        XCTAssertFalse(wd_host_ids_contains(&ids, ""))
        XCTAssertFalse(wd_host_ids_contains(&ids, nil))
    }

    func testTheBuildsOwnHostIDIsAddedOnce() {
        wd_host_ids_add(&ids, "org.example.host")
        wd_host_ids_add(&ids, "org.example.host")
        wd_host_ids_add(&ids, "")
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(wd_host_ids_contains(&ids, "org.example.host"))
    }

    func testTheListIsBounded() {
        for i in 0..<10 { wd_host_ids_add(&ids, "org.example.host\(i)") }
        XCTAssertEqual(ids.count, UInt32(WD_MAX_HOST_BUNDLE_IDS))
        XCTAssertFalse(wd_host_ids_contains(&ids, "org.example.host9"))
    }

    func testAnUnknownOrUntrustedClientIsRefused() {
        XCTAssertFalse(wd_clients_is_trusted(&table, tap, 7), "never added")
        XCTAssertTrue(wd_clients_add(&table, tap, 7, false))
        XCTAssertFalse(wd_clients_is_trusted(&table, tap, 7))
        XCTAssertTrue(wd_clients_add(&table, tap, 8, true))
        XCTAssertTrue(wd_clients_is_trusted(&table, tap, 8))
        XCTAssertFalse(wd_clients_is_trusted(&table, feed, 8), "trust is per device")
    }

    func testRemovedClientsLoseTrust() {
        XCTAssertTrue(wd_clients_add(&table, feed, 3, true))
        wd_clients_remove(&table, feed, 3)
        XCTAssertFalse(wd_clients_is_trusted(&table, feed, 3))
    }

    func testAFullTableRefusesNewClientsButKeepsTheHost() {
        XCTAssertTrue(wd_clients_add(&table, tap, 1, true))
        for id in 2...UInt32(WD_CLIENT_TABLE_CAPACITY) {
            XCTAssertTrue(wd_clients_add(&table, tap, id, false))
        }
        XCTAssertFalse(wd_clients_add(&table, tap, 999, true), "no room: the caller refuses it")
        XCTAssertFalse(wd_clients_is_trusted(&table, tap, 999))
        XCTAssertTrue(wd_clients_is_trusted(&table, tap, 1))
    }
}
