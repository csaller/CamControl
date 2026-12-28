//
//  ProfileStore.swift
//  Persists per-camera settings and named profiles to one JSON file, keyed by
//  `USBDevice.persistenceKey` (`vendor-product-serial`, port-independent — ADR-0002).
//
//  Each camera entry (`CameraSettings`) holds its list of named `CameraProfile`s, the
//  currently active profile ID (if any), the `reapplyOnConnect` flag, and a fallback
//  `defaultSnapshot` used when reapply is on with no named profile active. The whole map
//  is loaded once at construction and held in memory; mutations rewrite the file
//  atomically. I/O is best-effort and silent: a missing/corrupt file reads as empty,
//  a failed write is logged and swallowed — no error ever reaches the UI.
//

import Foundation
import os

private let log = Logger(subsystem: "net.codecrete.CamControl", category: "ProfileStore")

/// A single named profile (preset) belonging to one camera.
/// `snapshot` maps `ControlID.rawValue` → native value (only currently-supported controls;
/// auto pairs contribute both Auto and manual values).
struct CameraProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var snapshot: [String: Int64]

    init(id: UUID = UUID(), name: String, snapshot: [String: Int64]) {
        self.id = id
        self.name = name
        self.snapshot = snapshot
    }

    init(id: UUID = UUID(), name: String, snapshot: [ControlID: Int64]) {
        self.init(id: id, name: name, snapshot: Self.encodeSnapshot(snapshot))
    }

    /// The snapshot with its keys decoded back to `ControlID`s; unknown keys (from a
    /// newer schema or hand-edited file) are dropped.
    var decodedSnapshot: [ControlID: Int64] {
        Self.decodeSnapshot(snapshot)
    }

    static func encodeSnapshot(_ snapshot: [ControlID: Int64]) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key.rawValue, $0.value) })
    }

    static func decodeSnapshot(_ snapshot: [String: Int64]) -> [ControlID: Int64] {
        Dictionary(uniqueKeysWithValues: snapshot.compactMap { key, value in
            ControlID(rawValue: key).map { ($0, value) }
        })
    }
}

/// All persisted state for a single camera, keyed by `USBDevice.persistenceKey`.
struct CameraSettings: Codable, Equatable, Sendable {
    var profiles: [CameraProfile] = []
    var activeProfileID: UUID? = nil
    var reapplyOnConnect: Bool = false
    /// Snapshot persisted when `reapplyOnConnect` is on without an active named profile.
    var defaultSnapshot: [String: Int64]? = nil

    /// The currently active named profile, if `activeProfileID` matches one in `profiles`.
    var activeProfile: CameraProfile? {
        guard let id = activeProfileID else { return nil }
        return profiles.first { $0.id == id }
    }

    /// The snapshot to write on connect: the active named profile's snapshot if one is
    /// selected, otherwise `defaultSnapshot`.
    var effectiveSnapshot: [ControlID: Int64]? {
        if let active = activeProfile {
            return active.decodedSnapshot
        }
        return defaultSnapshot.map(CameraProfile.decodeSnapshot)
    }

    /// True when nothing meaningful remains to persist for this camera.
    var isEmpty: Bool {
        profiles.isEmpty && !reapplyOnConnect && defaultSnapshot == nil
    }
}

/// Loads/saves all camera settings from a single `profiles.json`. Synchronous, main-actor:
/// the file is tiny, so blocking writes are imperceptible and avoid async partial-write
/// races. One instance lives at app scope, shared by `AppModel` and `ReapplyService` —
/// the whole map is cached in memory, so two instances would go stale against each other.
final class ProfileStore {
    /// Schema v2 top-level file shape.
    private struct ContainerV2: Codable {
        var version: Int
        var cameras: [String: CameraSettings]
    }

    /// Legacy schema v1 types, kept for transparent migration on load.
    private struct LegacyProfileV1: Codable {
        var snapshot: [String: Int64]
        var reapplyOnConnect: Bool
    }

    private struct ContainerV1: Codable {
        var version: Int
        var profiles: [String: LegacyProfileV1]
    }

    private struct VersionProbe: Codable {
        var version: Int
    }

    private static let currentVersion = 2

    private let url: URL
    private var cameras: [String: CameraSettings]

    /// `directory` is injectable for tests; production uses Application Support/CamControl.
    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CamControl", isDirectory: true)
        self.url = dir.appendingPathComponent("profiles.json")
        self.cameras = Self.load(from: url)
    }

    private static func load(from url: URL) -> [String: CameraSettings] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        do {
            let probe = try decoder.decode(VersionProbe.self, from: data)
            switch probe.version {
            case 2:
                return try decoder.decode(ContainerV2.self, from: data).cameras
            case 1:
                let v1 = try decoder.decode(ContainerV1.self, from: data)
                return v1.profiles.mapValues { legacy in
                    CameraSettings(
                        profiles: [],
                        activeProfileID: nil,
                        reapplyOnConnect: legacy.reapplyOnConnect,
                        defaultSnapshot: legacy.reapplyOnConnect ? legacy.snapshot : nil)
                }
            default:
                log.notice("profiles.json version \(probe.version, privacy: .public) unsupported; ignoring")
                return [:]
            }
        } catch {
            log.error("decode profiles.json failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    // MARK: - Access

    func settings(for key: String) -> CameraSettings {
        cameras[key] ?? CameraSettings()
    }

    /// Mutates the settings for `key` and persists the result. Drops the entry if it
    /// becomes empty.
    @discardableResult
    func update(for key: String, _ transform: (inout CameraSettings) -> Void) -> CameraSettings {
        var entry = cameras[key] ?? CameraSettings()
        transform(&entry)
        if entry.isEmpty {
            cameras.removeValue(forKey: key)
        } else {
            cameras[key] = entry
        }
        persist()
        return entry
    }

    func delete(for key: String) {
        cameras.removeValue(forKey: key)
        persist()
    }

    private func persist() {
        let container = ContainerV2(version: Self.currentVersion, cameras: cameras)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(container).write(to: url, options: .atomic)
        } catch {
            log.error("write profiles.json failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
