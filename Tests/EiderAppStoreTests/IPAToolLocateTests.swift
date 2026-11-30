import Foundation
import XCTest
@testable import EiderAppStore

final class IPAToolLocateTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ipatool-locate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeTool(executable: Bool) throws -> URL {
        let tool = directory.appendingPathComponent("ipatool")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: tool.path)
        return tool
    }

    func testFindsAnExecutableIpatoolOnPath() throws {
        let tool = try makeTool(executable: true)
        let found = IPATool.locate(environment: ["PATH": "/nonexistent:\(directory.path)"])
        XCTAssertEqual(found?.executable.standardizedFileURL, tool.standardizedFileURL)
    }

    func testIgnoresAFileThatIsNotExecutable() throws {
        _ = try makeTool(executable: false)
        // Only this directory on PATH, and the search directories hold no ipatool
        // on a CI runner, so a non-executable file must not be picked up.
        let found = IPATool.locate(environment: ["PATH": directory.path])
        XCTAssertNotEqual(found?.executable.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
    }
}
