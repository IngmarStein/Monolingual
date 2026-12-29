//
//  HelperContextTests.swift
//  Helper Tests
//

import Darwin
import Foundation
import XCTest
@testable import HelperShared

final class HelperContextTests: XCTestCase {
	private var directory: URL!

	override func setUpWithError() throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("monolingual-ctx-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: directory)
	}

	func testIsExcludedRespectsPathBoundaries() {
		var request = HelperRequest()
		request.uid = getuid()
		request.excludes = ["/bin", "/Library/Logs/"]
		let context = HelperContext(request, rootless: true)

		XCTAssertTrue(context.isExcluded(URL(fileURLWithPath: "/bin")))
		XCTAssertTrue(context.isExcluded(URL(fileURLWithPath: "/bin/ls")))
		XCTAssertFalse(context.isExcluded(URL(fileURLWithPath: "/binary")))
		XCTAssertFalse(context.isExcluded(URL(fileURLWithPath: "/bin2/tool")))

		XCTAssertTrue(context.isExcluded(URL(fileURLWithPath: "/Library/Logs")))
		XCTAssertTrue(context.isExcluded(URL(fileURLWithPath: "/Library/Logs/app.log")))
		XCTAssertFalse(context.isExcluded(URL(fileURLWithPath: "/Library/Logs2/app.log")))

		context.excludeDirectory(URL(fileURLWithPath: "/opt/keep"))
		XCTAssertTrue(context.isExcluded(URL(fileURLWithPath: "/opt/keep/sub")))
		XCTAssertFalse(context.isExcluded(URL(fileURLWithPath: "/opt/keeper")))
	}

	func testDirectoryBlocklistReadsBundleInfoPlistWithoutMatchingPlainFolders() throws {
		let blockedApp = directory.appendingPathComponent("Blocked.app")
		let allowedApp = directory.appendingPathComponent("Allowed.app")
		let plainFolder = directory.appendingPathComponent("PlainFolder")

		try FileManager.default.createDirectory(at: blockedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: allowedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)

		XCTAssertTrue((["CFBundleIdentifier": "com.example.blocked"] as NSDictionary)
			.write(to: blockedApp.appendingPathComponent("Contents/Info.plist"), atomically: true))
		XCTAssertTrue((["CFBundleIdentifier": "com.example.allowed"] as NSDictionary)
			.write(to: allowedApp.appendingPathComponent("Contents/Info.plist"), atomically: true))

		var request = HelperRequest()
		request.uid = getuid()
		request.bundleBlocklist = ["com.example.blocked"]
		let context = HelperContext(request, rootless: true)

		XCTAssertTrue(context.isDirectoryBlocklisted(blockedApp))
		XCTAssertFalse(context.isDirectoryBlocklisted(allowedApp))
		XCTAssertFalse(context.isDirectoryBlocklisted(plainFolder))
	}

	func testRemoveDoesNotReportProgressWhenDeletionFails() throws {
		let lproj = directory.appendingPathComponent("fr.lproj")
		let strings = lproj.appendingPathComponent("Localizable.strings")
		try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
		try Data("hello".utf8).write(to: strings)

		// Lock the directory so `removeItem` fails to unlink the file inside it.
		XCTAssertEqual(chflags(lproj.path, UInt32(UF_IMMUTABLE)), 0)
		defer { _ = chflags(lproj.path, 0) }

		var request = HelperRequest()
		request.uid = getuid()
		request.trash = false
		let context = HelperContext(request, rootless: true)
		let progress = Progress(totalUnitCount: 1)
		context.progress = progress

		context.remove(lproj)

		XCTAssertTrue(FileManager.default.fileExists(atPath: strings.path), "locked file should remain on disk")
		XCTAssertNil(progress.fileCompletedCount, "failed deletion must not be counted as removed")
		XCTAssertEqual(progress.completedUnitCount, 0, "failed deletion must not report saved bytes")
	}

	func testCheckRootlessDoesNotTouchSystemVolume() {
		XCTAssertTrue(Helper().checkRootless())
		XCTAssertFalse(FileManager.default.fileExists(atPath: "/System/Monolingual.sip"))
	}
}
