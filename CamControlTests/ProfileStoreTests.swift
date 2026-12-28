//
//  ProfileStoreTests.swift
//  Tests for the profile file: persistence across store instances, named profiles,
//  v1-to-v2 migration, tolerance of missing/corrupt/foreign-version files, and the
//  ControlID ⇄ string key mapping.
//

import Foundation
import Testing

/// A fresh, empty directory per test, so stores never share a `profiles.json`.
private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("ProfileStoreTests-\(UUID().uuidString)", isDirectory: true)
}

private func writeFile(_ text: String, in directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: directory.appendingPathComponent("profiles.json"))
}

private let key = "413c-c015-SN123"
private let standingProfile = CameraProfile(
    name: "Standing",
    snapshot: [.brightness: -5, .whiteBalanceAuto: 1])
private let sittingProfile = CameraProfile(
    name: "Sitting",
    snapshot: [.zoom: 150, .tilt: -36000])

struct ProfileStoreTests {
    // MARK: - Persistence

    @Test func missingFileReadsAsEmptySettings() {
        let store = ProfileStore(directory: temporaryDirectory())
        #expect(store.settings(for: key) == CameraSettings())
    }

    @Test func namedProfilesPersistAcrossInstances() {
        let dir = temporaryDirectory()
        let store = ProfileStore(directory: dir)
        store.update(for: key) { settings in
            settings.profiles = [standingProfile, sittingProfile]
            settings.activeProfileID = sittingProfile.id
            settings.reapplyOnConnect = true
        }

        let reloaded = ProfileStore(directory: dir).settings(for: key)
        #expect(reloaded.profiles == [standingProfile, sittingProfile])
        #expect(reloaded.activeProfileID == sittingProfile.id)
        #expect(reloaded.activeProfile == sittingProfile)
        #expect(reloaded.reapplyOnConnect == true)
        #expect(reloaded.effectiveSnapshot == [.zoom: 150, .tilt: -36000])
    }

    @Test func updateReplacesAndRenamesProfiles() {
        let dir = temporaryDirectory()
        let store = ProfileStore(directory: dir)
        store.update(for: key) { settings in
            settings.profiles = [standingProfile]
            settings.activeProfileID = standingProfile.id
        }
        store.update(for: key) { settings in
            settings.profiles[0].name = "Desk Up"
            settings.profiles[0].snapshot = CameraProfile.encodeSnapshot([.zoom: 200])
        }

        let reloaded = ProfileStore(directory: dir).settings(for: key)
        #expect(reloaded.profiles.count == 1)
        #expect(reloaded.profiles[0].name == "Desk Up")
        #expect(reloaded.profiles[0].decodedSnapshot == [.zoom: 200])
    }

    @Test func deleteRemovesOnlyThatCamera() {
        let dir = temporaryDirectory()
        let store = ProfileStore(directory: dir)
        store.update(for: key) { $0.profiles = [standingProfile] }
        store.update(for: "other") { $0.profiles = [sittingProfile] }
        store.delete(for: key)

        let reloaded = ProfileStore(directory: dir)
        #expect(reloaded.settings(for: key).isEmpty)
        #expect(reloaded.settings(for: "other").profiles == [sittingProfile])
    }

    @Test func effectiveSnapshotFallsBackToDefaultSnapshot() {
        let settings = CameraSettings(
            profiles: [standingProfile],
            activeProfileID: nil,
            reapplyOnConnect: true,
            defaultSnapshot: CameraProfile.encodeSnapshot([.contrast: 42]))
        #expect(settings.activeProfile == nil)
        #expect(settings.effectiveSnapshot == [.contrast: 42])
    }

    // MARK: - Migration & unreadable files

    @Test func migratesVersionOneFile() throws {
        let dir = temporaryDirectory()
        try writeFile("""
            {"version": 1, "profiles": {"\(key)": {"snapshot": {"brightness": -5}, "reapplyOnConnect": true}}}
            """, in: dir)
        let loaded = ProfileStore(directory: dir).settings(for: key)
        #expect(loaded.profiles.isEmpty)
        #expect(loaded.activeProfileID == nil)
        #expect(loaded.reapplyOnConnect == true)
        #expect(loaded.effectiveSnapshot == [.brightness: -5])
    }

    @Test func corruptFileReadsAsEmpty() throws {
        let dir = temporaryDirectory()
        try writeFile("{ not json", in: dir)
        #expect(ProfileStore(directory: dir).settings(for: key).isEmpty)
    }

    @Test func unsupportedVersionReadsAsEmpty() throws {
        let dir = temporaryDirectory()
        try writeFile("""
            {"version": 3, "cameras": {"\(key)": {"profiles": [], "reapplyOnConnect": true}}}
            """, in: dir)
        #expect(ProfileStore(directory: dir).settings(for: key).isEmpty)
    }

    // MARK: - Snapshot keys

    @Test func snapshotIsStoredUnderRawValues() {
        #expect(standingProfile.snapshot == ["brightness": -5, "whiteBalanceAuto": 1])
    }

    @Test func decodedSnapshotRoundTrips() {
        #expect(standingProfile.decodedSnapshot == [.brightness: -5, .whiteBalanceAuto: 1])
    }

    @Test func decodedSnapshotDropsUnknownKeys() {
        let p = CameraProfile(name: "Test", snapshot: ["brightness": 3, "iris": 40])
        #expect(p.decodedSnapshot == [.brightness: 3])
    }
}
