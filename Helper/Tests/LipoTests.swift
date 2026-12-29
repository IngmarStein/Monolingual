//
//  LipoTests.swift
//  Helper Tests
//

import Darwin
import Foundation
import MachO.fat
import XCTest
#if canImport(LipoCore)
import LipoCore
#endif

final class LipoTests: XCTestCase {
	private var directory: URL!

	override func setUpWithError() throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("monolingual-lipo-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: directory)
	}

	private var resources: URL {
		#if SWIFT_PACKAGE
		return Bundle.module.resourceURL!
		#else
		return Bundle(for: type(of: self)).resourceURL!
		#endif
	}

	private func copyFixture(_ name: String, as targetName: String? = nil) throws -> URL {
		let destination = directory.appendingPathComponent(targetName ?? name)
		try FileManager.default.copyItem(at: resources.appendingPathComponent(name), to: destination)
		return destination
	}

	private func lstatInfo(_ url: URL) throws -> stat {
		var status = stat()
		guard lstat(url.path, &status) == 0 else {
			throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
		}
		return status
	}

	func testUnknownArchitectureReturnsNil() {
		XCTAssertNil(Lipo(archs: ["not-a-real-arch"]))
	}

	func testUntouchedFatBinaryIsNotRewritten() throws {
		let binary = try copyFixture("hello2")
		let contentsBefore = try Data(contentsOf: binary)
		let statBefore = try lstatInfo(binary)
		usleep(20_000)

		let lipo = try XCTUnwrap(Lipo(archs: ["arm64"]))
		var sizeDiff = -1
		XCTAssertTrue(lipo.run(path: binary.path, sizeDiff: &sizeDiff))
		XCTAssertEqual(sizeDiff, 0)

		let statAfter = try lstatInfo(binary)
		XCTAssertEqual(statAfter.st_ino, statBefore.st_ino, "untouched binary should not have been replaced")
		XCTAssertEqual(statAfter.st_mtimespec.tv_sec, statBefore.st_mtimespec.tv_sec)
		XCTAssertEqual(statAfter.st_mtimespec.tv_nsec, statBefore.st_mtimespec.tv_nsec)
		XCTAssertEqual(try Data(contentsOf: binary), contentsBefore)
	}

	func testRemovingAllArchitecturesFailsWithoutModifyingFile() throws {
		let binary = try copyFixture("hello2")
		let contentsBefore = try Data(contentsOf: binary)

		let lipo = try XCTUnwrap(Lipo(archs: ["i386", "x86_64"]))
		var sizeDiff = 0
		XCTAssertFalse(lipo.run(path: binary.path, sizeDiff: &sizeDiff))
		XCTAssertEqual(try Data(contentsOf: binary), contentsBefore)
	}

	func testDuplicateArchitectureFlagsStillThin() throws {
		let binary = try copyFixture("hello2")
		let lipo = try XCTUnwrap(Lipo(archs: ["i386", "i386"]))
		var sizeDiff = 0
		XCTAssertTrue(lipo.run(path: binary.path, sizeDiff: &sizeDiff))
		XCTAssertGreaterThan(sizeDiff, 0)
	}

	func testSymlinkIsNotFollowedOrRewritten() throws {
		let target = try copyFixture("hello2", as: "victim")
		let link = directory.appendingPathComponent("link")
		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
		let contentsBefore = try Data(contentsOf: target)

		let lipo = try XCTUnwrap(Lipo(archs: ["i386"]))
		var sizeDiff = 0
		XCTAssertFalse(lipo.run(path: link.path, sizeDiff: &sizeDiff))
		XCTAssertEqual(try Data(contentsOf: target), contentsBefore)
	}

	func testFat64BinaryThinning() throws {
		let slice1 = Data(repeating: 0xAA, count: 64)
		let slice2 = Data(repeating: 0xBB, count: 96)
		let align: UInt32 = 4 // 16-byte alignment
		let headerSize = MemoryLayout<fat_header>.size + 2 * MemoryLayout<fat_arch_64>.size // 8 + 64 = 72
		let offset1: UInt64 = 80 // aligned to 16
		let offset2: UInt64 = 144 // 80 + 64 = 144, aligned to 16

		var data = Data()
		var header = fat_header(magic: FAT_MAGIC_64.bigEndian, nfat_arch: UInt32(2).bigEndian)
		var arch1 = fat_arch_64(
			cputype: CPU_TYPE_X86_64.bigEndian,
			cpusubtype: CPU_SUBTYPE_X86_64_ALL.bigEndian,
			offset: offset1.bigEndian,
			size: UInt64(slice1.count).bigEndian,
			align: align.bigEndian,
			reserved: 0
		)
		var arch2 = fat_arch_64(
			cputype: CPU_TYPE_ARM64.bigEndian,
			cpusubtype: CPU_SUBTYPE_ARM64_ALL.bigEndian,
			offset: offset2.bigEndian,
			size: UInt64(slice2.count).bigEndian,
			align: align.bigEndian,
			reserved: 0
		)

		withUnsafeBytes(of: &header) { data.append(contentsOf: $0) }
		withUnsafeBytes(of: &arch1) { data.append(contentsOf: $0) }
		withUnsafeBytes(of: &arch2) { data.append(contentsOf: $0) }
		XCTAssertEqual(data.count, headerSize)
		data.append(Data(count: Int(offset1) - data.count))
		data.append(slice1)
		data.append(Data(count: Int(offset2) - data.count))
		data.append(slice2)

		let fat64File = directory.appendingPathComponent("fat64")
		try data.write(to: fat64File)

		let lipo = try XCTUnwrap(Lipo(archs: ["x86_64"]))
		var sizeDiff = 0
		XCTAssertTrue(lipo.run(path: fat64File.path, sizeDiff: &sizeDiff))
		XCTAssertEqual(try Data(contentsOf: fat64File), slice2)
		XCTAssertEqual(sizeDiff, data.count - slice2.count)
	}

	func testMalformedFatHeadersFailSafely() throws {
		let lipo = try XCTUnwrap(Lipo(archs: ["x86_64"]))

		// 1. Zero architectures
		var emptyHeader = fat_header(magic: FAT_MAGIC.bigEndian, nfat_arch: 0)
		let emptyURL = directory.appendingPathComponent("empty")
		try withUnsafeBytes(of: &emptyHeader) { try Data($0).write(to: emptyURL) }
		var diff = 0
		XCTAssertFalse(lipo.run(path: emptyURL.path, sizeDiff: &diff))

		// 2. Truncated arch table (claims 100 slices in an 8-byte file)
		var truncatedHeader = fat_header(magic: FAT_MAGIC.bigEndian, nfat_arch: UInt32(100).bigEndian)
		let truncatedURL = directory.appendingPathComponent("truncated")
		try withUnsafeBytes(of: &truncatedHeader) { try Data($0).write(to: truncatedURL) }
		XCTAssertFalse(lipo.run(path: truncatedURL.path, sizeDiff: &diff))

		// 3. Slice offset + size overflows past EOF
		var overflowData = Data()
		var oneHeader = fat_header(magic: FAT_MAGIC.bigEndian, nfat_arch: UInt32(1).bigEndian)
		var overflowArch = fat_arch(
			cputype: CPU_TYPE_X86_64.bigEndian,
			cpusubtype: CPU_SUBTYPE_X86_64_ALL.bigEndian,
			offset: UInt32(0xFFFF_F000).bigEndian,
			size: UInt32(0x0000_2000).bigEndian,
			align: UInt32(12).bigEndian
		)
		withUnsafeBytes(of: &oneHeader) { overflowData.append(contentsOf: $0) }
		withUnsafeBytes(of: &overflowArch) { overflowData.append(contentsOf: $0) }
		let overflowURL = directory.appendingPathComponent("overflow")
		try overflowData.write(to: overflowURL)
		XCTAssertFalse(lipo.run(path: overflowURL.path, sizeDiff: &diff))

		// 4. Excessive alignment (> 15)
		var badAlignData = Data()
		var badAlignArch = fat_arch(
			cputype: CPU_TYPE_X86_64.bigEndian,
			cpusubtype: CPU_SUBTYPE_X86_64_ALL.bigEndian,
			offset: UInt32(0).bigEndian,
			size: UInt32(0).bigEndian,
			align: UInt32(20).bigEndian
		)
		withUnsafeBytes(of: &oneHeader) { badAlignData.append(contentsOf: $0) }
		withUnsafeBytes(of: &badAlignArch) { badAlignData.append(contentsOf: $0) }
		let badAlignURL = directory.appendingPathComponent("bad-align")
		try badAlignData.write(to: badAlignURL)
		XCTAssertFalse(lipo.run(path: badAlignURL.path, sizeDiff: &diff))
	}
}
