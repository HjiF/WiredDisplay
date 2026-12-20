import Foundation
import WDHostCore
import XCTest

final class AudioDriverBackendTests: XCTestCase {
    func testDefaultBackendIsHAL() {
        XCTAssertEqual(AudioDriverBackend.defaultBackend, .hal)
        XCTAssertEqual(AudioDriverBackend.resolved(from: nil), .hal)
        XCTAssertEqual(AudioDriverBackend.resolved(from: ""), .hal)
        XCTAssertEqual(AudioDriverBackend.resolved(from: "unknown"), .hal)
        XCTAssertEqual(AudioDriverBackend.resolved(from: "HAL"), .hal)
    }

    func testResolvedExplicitPreferences() {
        XCTAssertEqual(AudioDriverBackend.resolved(from: "hal"), .hal)
        XCTAssertEqual(AudioDriverBackend.resolved(from: "driverKit"), .driverKit)
    }

    func testHALUIDsMatchLegacyDriverExactly() {
        XCTAssertEqual(AudioDriverBackend.hal.uid(for: .speaker), "dev.wireddisplay.audio.speaker")
        XCTAssertEqual(AudioDriverBackend.hal.uid(for: .speakerTap), "dev.wireddisplay.audio.speaker.tap")
        XCTAssertEqual(AudioDriverBackend.hal.uid(for: .microphone), "dev.wireddisplay.audio.microphone")
        XCTAssertEqual(AudioDriverBackend.hal.uid(for: .microphoneFeed), "dev.wireddisplay.audio.microphone.feed")
    }

    func testDriverKitUIDsAreDistinctAndMatchPlan() {
        XCTAssertEqual(AudioDriverBackend.driverKit.uid(for: .speaker), "app.wireddisplay.dext.audio.speaker")
        XCTAssertEqual(AudioDriverBackend.driverKit.uid(for: .speakerTap), "app.wireddisplay.dext.audio.speaker.tap")
        XCTAssertEqual(AudioDriverBackend.driverKit.uid(for: .microphone), "app.wireddisplay.dext.audio.microphone")
        XCTAssertEqual(AudioDriverBackend.driverKit.uid(for: .microphoneFeed), "app.wireddisplay.dext.audio.microphone.feed")
    }

    func testAllEightUIDsAreMutuallyDisjoint() {
        let all = AudioDriverBackend.hal.allUIDs + AudioDriverBackend.driverKit.allUIDs
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(Set(all).count, 8)
    }

    func testDisplayNamesPreventDuplicatesDuringCoexistence() {
        XCTAssertEqual(AudioDriverBackend.hal.displayName(for: .speaker), "iPad Speaker")
        XCTAssertEqual(AudioDriverBackend.hal.displayName(for: .speakerTap), "iPad Speaker Tap")
        XCTAssertEqual(AudioDriverBackend.hal.displayName(for: .microphone), "iPad Microphone")
        XCTAssertEqual(AudioDriverBackend.hal.displayName(for: .microphoneFeed), "iPad Microphone Feed")

        XCTAssertEqual(AudioDriverBackend.driverKit.displayName(for: .speaker), "iPad Speaker (DriverKit)")
        XCTAssertEqual(AudioDriverBackend.driverKit.displayName(for: .speakerTap), "iPad Speaker Tap (DriverKit)")
        XCTAssertEqual(AudioDriverBackend.driverKit.displayName(for: .microphone), "iPad Microphone (DriverKit)")
        XCTAssertEqual(AudioDriverBackend.driverKit.displayName(for: .microphoneFeed), "iPad Microphone Feed (DriverKit)")

        let names = AudioDriverBackend.allCases.flatMap { backend in
            WiredAudioDeviceRole.allCases.map { backend.displayName(for: $0) }
        }
        XCTAssertEqual(Set(names).count, 8)
    }

    func testRoleVisibilityMatchesArchitecture() {
        XCTAssertFalse(WiredAudioDeviceRole.speaker.isHidden)
        XCTAssertTrue(WiredAudioDeviceRole.speakerTap.isHidden)
        XCTAssertFalse(WiredAudioDeviceRole.microphone.isHidden)
        XCTAssertTrue(WiredAudioDeviceRole.microphoneFeed.isHidden)
    }

    func testMatchAndOwnershipRoundTrip() {
        for backend in AudioDriverBackend.allCases {
            for role in WiredAudioDeviceRole.allCases {
                let uid = backend.uid(for: role)
                XCTAssertTrue(backend.owns(uid: uid))
                XCTAssertEqual(backend.role(forUID: uid), role)

                let other: AudioDriverBackend = backend == .hal ? .driverKit : .hal
                XCTAssertFalse(other.owns(uid: uid))
                XCTAssertNil(other.role(forUID: uid))

                let matched = AudioDriverBackend.match(uid: uid)
                XCTAssertEqual(matched?.backend, backend)
                XCTAssertEqual(matched?.role, role)
                XCTAssertTrue(AudioDriverBackend.isWiredDisplayDevice(uid: uid))
            }
        }
    }

    func testUnrelatedUIDsAreNotMatched() {
        for uid in ["", "BuiltInSpeakerDevice", "dev.wireddisplay.audio.other", "app.wireddisplay.dext.audio.other"] {
            XCTAssertFalse(AudioDriverBackend.hal.owns(uid: uid))
            XCTAssertFalse(AudioDriverBackend.driverKit.owns(uid: uid))
            XCTAssertNil(AudioDriverBackend.match(uid: uid))
            XCTAssertFalse(AudioDriverBackend.isWiredDisplayDevice(uid: uid))
        }
    }

    func testCodableRoundTripAndExtensionBundleID() throws {
        XCTAssertEqual(AudioDriverBackend.driverKitExtensionBundleID, "app.wireddisplay.host.audio")
        for backend in AudioDriverBackend.allCases {
            let data = try JSONEncoder().encode(backend)
            let decoded = try JSONDecoder().decode(AudioDriverBackend.self, from: data)
            XCTAssertEqual(decoded, backend)
        }
    }
}
