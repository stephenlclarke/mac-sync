import Foundation
@testable import MacSyncCore
import XCTest

final class IncomingSyncTests: XCTestCase {
    func testExportedIdentityAdvertisesNoFilesToOlderReceivers() throws {
        let peer = try SyncPeer(name: "alpha")
        defer { peer.remove() }
        try peer.write("do not import this automatically"); try peer.sync()
        let index = peer.snapshot.appendingPathComponent("sync-index.ndjson")
        let lines = try String(contentsOf: index, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(lines.first).utf8)) as? [String: Any])
        XCTAssertEqual(header["format"] as? Int, 1)
        XCTAssertEqual(header["machine"] as? String, peer.name)
        XCTAssertNotNil(try UUID(uuidString: XCTUnwrap(header["device"] as? String)))
        let unchanged = try Data(contentsOf: index)
        try peer.sync()
        XCTAssertEqual(try Data(contentsOf: index), unchanged)
        XCTAssertEqual(try peer.read(), "do not import this automatically")
    }

    func testDifferentPeerFilesNeverReplaceLocalOrCreateReviews() throws {
        let a = try SyncPeer(name: "alpha")
        let b = try SyncPeer(name: "bravo")
        defer { a.remove(); b.remove() }
        try a.write("keep alpha"); try a.sync()
        try b.write("keep bravo"); try b.sync()
        try a.importPeer(b); try b.importPeer(a)
        for _ in 0 ..< 2 {
            try a.sync(); try b.sync()
            XCTAssertEqual(try a.read(), "keep alpha")
            XCTAssertEqual(try b.read(), "keep bravo")
            XCTAssertTrue(try a.engine().changes().isEmpty)
            XCTAssertTrue(try b.engine().changes().isEmpty)
        }
    }

    func testPeerFilesAreNotCreatedOrDeletedOnThisMac() throws {
        let a = try SyncPeer(name: "alpha")
        let b = try SyncPeer(name: "bravo")
        defer { a.remove(); b.remove() }
        try a.write("peer only"); try a.sync()
        try b.importPeer(a); try b.sync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.file.path))
        try b.write("keep local"); try b.sync()
        try FileManager.default.removeItem(at: a.file)
        try a.sync(); try b.importPeer(a); try b.sync()
        XCTAssertEqual(try b.read(), "keep local")
        XCTAssertTrue(try b.engine().changes().isEmpty)
    }

    func testMalformedPeerMetadataDoesNotBlockOwnSync() throws {
        let a = try SyncPeer(name: "alpha")
        let b = try SyncPeer(name: "bravo")
        defer { a.remove(); b.remove() }
        try a.write("other Mac"); try a.sync(); try b.importPeer(a)
        try Data("broken metadata\n".utf8).write(to: b.repository.appendingPathComponent("machines/alpha/sync-index.ndjson"))
        try b.write("keep local"); try b.sync()
        XCTAssertEqual(try b.read(), "keep local")
        XCTAssertTrue(try b.engine().changes().isEmpty)
    }

    func testCloudFolderKeepsMachineFilesSeparate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("isolated-cloud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try SyncPeer(name: "alpha", cloudFolder: folder)
        let b = try SyncPeer(name: "bravo", cloudFolder: folder)
        defer { a.remove(); b.remove() }
        try a.write("alpha"); try a.sync()
        try b.write("bravo"); try b.sync()
        try a.sync(); try b.sync()
        XCTAssertEqual(try a.read(), "alpha")
        XCTAssertEqual(try b.read(), "bravo")
        XCTAssertTrue(try a.engine().changes().isEmpty)
        XCTAssertTrue(try b.engine().changes().isEmpty)
    }

    func testLegacyPeerReviewsRetireWithoutChangingFilesAndKeepEvidence() throws {
        let peer = try SyncPeer(name: "alpha")
        defer { peer.remove() }
        try peer.write("keep this Mac"); try peer.sync()
        let path = IncomingSyncEngine.reviewLedgerPath(repository: peer.repository.path, status: peer.status.path, machine: peer.name)
        let database = try SyncStateDatabase(path: path)
        let remote = SyncFileVersion(path: ".settings/file", kind: .file, digest: String(repeating: "a", count: 64),
                                     clock: [UUID().uuidString: 1])
        let change = try IncomingSyncChange(id: "legacy", machine: "bravo", revision: "old",
                                            path: remote.path, reason: "Both Macs changed this file", deletion: false,
                                            encodedVersion: JSONEncoder().encode(remote))
        try database.put("change:legacy", change)
        try peer.sync()
        XCTAssertEqual(try peer.read(), "keep this Mac")
        XCTAssertTrue(try peer.engine().changes().isEmpty)
        let retired = try XCTUnwrap(database.get("retired-peer-review:legacy", as: IncomingSyncChange.self))
        XCTAssertEqual(retired.reason, change.reason)
        XCTAssertEqual(retired.encodedVersion, change.encodedVersion)
        try peer.sync()
        XCTAssertNotNil(try database.get("retired-peer-review:legacy", as: IncomingSyncChange.self))
        XCTAssertTrue(try peer.engine().changes().isEmpty)
    }

    func testSnapshotNameCollisionStillFailsClosed() throws {
        let a = try SyncPeer(name: "alpha")
        let b = try SyncPeer(name: "alpha")
        defer { a.remove(); b.remove() }
        try a.write("other Mac"); try a.sync()
        try b.importPeer(a); try b.write("keep local")
        XCTAssertNotEqual(b.run(), 0)
        XCTAssertEqual(try b.read(), "keep local")
    }
}

final class SyncPathExclusionsTests: XCTestCase {
    func testCommonRsyncExclusionsAndAdvancedFiltersFailClosed() throws {
        let fixture = try BackupFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("exclude-patterns")
        try fixture.write("# comment\n*.pem\n.git/\n*/History/\nconfig/private.key\n", to: file)
        let rules = try SyncPathExclusions(file: file.path)
        XCTAssertFalse(rules.requiresManualCopy)
        for path in [".settings/key.pem", ".settings/.git/config", ".settings/editor/History/item", ".settings/config/private.key"] {
            XCTAssertTrue(rules.excludes(path, selection: [".settings"]))
        }
        XCTAssertFalse(rules.excludes(".settings/normal.txt", selection: [".settings"]))
        XCTAssertFalse(rules.excludes(".settings/History", selection: [".settings"]))
        try fixture.write("+ keep\n*\n", to: file)
        XCTAssertTrue(try SyncPathExclusions(file: file.path).excludes(".settings/normal.txt", selection: [".settings"]))
    }
}

struct SyncPeer {
    let root: URL
    let name: String
    let cloudFolder: URL?
    var home: URL {
        root.appendingPathComponent("home")
    }

    var repository: URL {
        root.appendingPathComponent("data")
    }

    var status: URL {
        root.appendingPathComponent("status")
    }

    var file: URL {
        home.appendingPathComponent(".settings/file")
    }

    var snapshot: URL {
        repository.appendingPathComponent("machines/\(name)")
    }

    var environment: [String: String] {
        var values = ["HOME": home.path, "TMPDIR": root.appendingPathComponent("tmp").path, "USER": "test", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                      // Clones do not retain repository-local identity. Keep fixtures independent of the user's Git setup.
                      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
                      "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid",
                      "GIT_CONFIG_NOSYSTEM": "1", "MAC_SYNC_MACHINE": name, "MAC_SYNC_MACHINES_REPO": repository.path, "MAC_SYNC_STATUS_DIR": status.path,
                      "MAC_SYNC_DYNAMIC_REFS": "0", "MAC_SYNC_HOMEBREW": "0", "MAC_SYNC_VSCODE_EXTENSIONS": "0", "MAC_SYNC_GITHUB_REPOS": "0", "MAC_SYNC_SECRETS": "0", "MAC_SYNC_QUIET": "1"]
        if let cloudFolder {
            values["MAC_SYNC_STORAGE_KIND"] = "cloudFolder"; values["MAC_SYNC_CLOUD_FOLDER"] = cloudFolder.path
        }
        return values
    }

    init(name: String, cloudFolder: URL? = nil) throws {
        self.name = name
        self.cloudFolder = cloudFolder
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sync-peer-\(UUID().uuidString)")
        for directory in [home, repository, status, root.appendingPathComponent("tmp"), snapshot.appendingPathComponent("config")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for args in [["init", "-b", "main"], ["config", "user.name", "Test"], ["config", "user.email", "test@example.invalid"]] {
            let result = ProcessRunner(environment: environment).run("git", ["-C", repository.path] + args)
            XCTAssertEqual(result.status, 0)
        }
        try Data(".settings\n".utf8).write(to: snapshot.appendingPathComponent("config/sync-paths.txt"))
    }

    func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func read() throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    func run() -> Int {
        MacSyncApp(arguments: ["mac-sync", "sync"], environment: environment).run()
    }

    func sync() throws {
        XCTAssertEqual(run(), 0)
    }

    func engine() throws -> IncomingSyncEngine {
        try IncomingSyncEngine(repository: repository.path, status: status.path, home: home.path, machine: name, environment: environment)
    }

    func importPeer(_ peer: Self) throws {
        let target = repository.appendingPathComponent("machines/\(peer.name)")
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.copyItem(at: peer.snapshot, to: target)
        // Local generated commits stand in for the transport, so conflicts
        // refer to immutable source bytes just as they do after a Git fetch.
        let runner = ProcessRunner(environment: environment)
        _ = runner.run("git", ["-C", repository.path, "add", "--all"])
        _ = runner.run("git", ["-C", repository.path, "commit", "-m", "test: import peer"])
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
