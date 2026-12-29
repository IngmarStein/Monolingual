//
//  lipo.swift
//  Monolingual
//
//  Created by Ingmar Stein on 21.04.15.
//
//

import Foundation
import MachO.fat
import OSLog

private let cpuSubtypeMask: cpu_subtype_t = 0xFFFFFF // mask for feature flags

// The maximum section alignment allowed to be specified, as a power of two
private let maxSectionAlign = 15 // 2**15 or 0x8000

/*
 * The structure describing an architecture flag with the string of the flag
 * name, and the cputype and cpusubtype.
 */
private struct ArchFlag: Equatable, Hashable, Sendable {
	var name: String
	var cputype: cpu_type_t
	var cpusubtype: cpu_subtype_t

	static func == (lhs: ArchFlag, rhs: ArchFlag) -> Bool {
		lhs.cputype == rhs.cputype && cpuSubtypeWithMask(lhs.cpusubtype) == cpuSubtypeWithMask(rhs.cpusubtype)
	}

	func hash(into hasher: inout Hasher) {
		hasher.combine(cputype)
		hasher.combine(cpuSubtypeWithMask(cpusubtype))
	}
}

private struct ArchKey: Hashable {
	var cputype: cpu_type_t
	var cpusubtype: cpu_subtype_t

	init(cputype: cpu_type_t, cpusubtype: cpu_subtype_t) {
		self.cputype = cputype
		self.cpusubtype = cpuSubtypeWithMask(cpusubtype)
	}
}

public func == (lhs: fat_arch, rhs: fat_arch) -> Bool {
	lhs.cputype == rhs.cputype && cpuSubtypeWithMask(lhs.cpusubtype) == cpuSubtypeWithMask(rhs.cpusubtype)
}

public func == (lhs: fat_arch_64, rhs: fat_arch_64) -> Bool {
	lhs.cputype == rhs.cputype && cpuSubtypeWithMask(lhs.cpusubtype) == cpuSubtypeWithMask(rhs.cpusubtype)
}

private let archFlags: [ArchFlag] = [
	ArchFlag(name: "any", cputype: CPU_TYPE_ANY, cpusubtype: CPU_SUBTYPE_MULTIPLE),
	ArchFlag(name: "little", cputype: CPU_TYPE_ANY, cpusubtype: CPU_SUBTYPE_LITTLE_ENDIAN),
	ArchFlag(name: "big", cputype: CPU_TYPE_ANY, cpusubtype: CPU_SUBTYPE_BIG_ENDIAN),

	// 64-bit Mach-O architectures

	// architecture families
	ArchFlag(name: "ppc64", cputype: CPU_TYPE_POWERPC64, cpusubtype: CPU_SUBTYPE_POWERPC_ALL),
	ArchFlag(name: "x86_64", cputype: CPU_TYPE_X86_64, cpusubtype: CPU_SUBTYPE_X86_64_ALL),
	ArchFlag(name: "x86_64h", cputype: CPU_TYPE_X86_64, cpusubtype: CPU_SUBTYPE_X86_64_H),
	ArchFlag(name: "arm64", cputype: CPU_TYPE_ARM64, cpusubtype: CPU_SUBTYPE_ARM64_ALL),
	ArchFlag(name: "arm64v8", cputype: CPU_TYPE_ARM64, cpusubtype: CPU_SUBTYPE_ARM64_V8),
	ArchFlag(name: "arm64e", cputype: CPU_TYPE_ARM64, cpusubtype: CPU_SUBTYPE_ARM64E),
	// The hardware-checked pointer arithmetic slice, a sibling of arm64e rather than a
	// replacement: a fat file can hold both, and removing one leaves the other.
	ArchFlag(name: "arm64e.x1", cputype: CPU_TYPE_ARM64, cpusubtype: CPU_SUBTYPE_ARM64E_X1),
	/* specific architecture implementations */
	ArchFlag(name: "ppc970-64", cputype: CPU_TYPE_POWERPC64, cpusubtype: CPU_SUBTYPE_POWERPC_970),

	// 32-bit Mach-O architectures

	// architecture families
	ArchFlag(name: "ppc", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_ALL),
	ArchFlag(name: "x86", cputype: CPU_TYPE_X86, cpusubtype: CPU_SUBTYPE_X86_ALL),
	ArchFlag(name: "i386", cputype: CPU_TYPE_I386, cpusubtype: CPU_SUBTYPE_X86_ALL),
	ArchFlag(name: "m68k", cputype: CPU_TYPE_MC680x0, cpusubtype: CPU_SUBTYPE_MC680x0_ALL),
	ArchFlag(name: "hppa", cputype: CPU_TYPE_HPPA, cpusubtype: CPU_SUBTYPE_HPPA_ALL),
	ArchFlag(name: "sparc", cputype: CPU_TYPE_SPARC, cpusubtype: CPU_SUBTYPE_SPARC_ALL),
	ArchFlag(name: "m88k", cputype: CPU_TYPE_MC88000, cpusubtype: CPU_SUBTYPE_MC88000_ALL),
	ArchFlag(name: "i860", cputype: CPU_TYPE_I860, cpusubtype: CPU_SUBTYPE_I860_ALL),
	ArchFlag(name: "arm", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_ALL),
	// specific architecture implementations
	ArchFlag(name: "ppc601", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_601),
	ArchFlag(name: "ppc603", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_603),
	ArchFlag(name: "ppc603e", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_603e),
	ArchFlag(name: "ppc603ev", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_603ev),
	ArchFlag(name: "ppc604", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_604),
	ArchFlag(name: "ppc604e", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_604e),
	ArchFlag(name: "ppc750", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_750),
	ArchFlag(name: "ppc7400", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_7400),
	ArchFlag(name: "ppc7450", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_7450),
	ArchFlag(name: "ppc970", cputype: CPU_TYPE_POWERPC, cpusubtype: CPU_SUBTYPE_POWERPC_970),
	ArchFlag(name: "m68030", cputype: CPU_TYPE_MC680x0, cpusubtype: CPU_SUBTYPE_MC68030_ONLY),
	ArchFlag(name: "m68040", cputype: CPU_TYPE_MC680x0, cpusubtype: CPU_SUBTYPE_MC68040),
	ArchFlag(name: "hppa7100LC", cputype: CPU_TYPE_HPPA, cpusubtype: CPU_SUBTYPE_HPPA_7100LC),
	ArchFlag(name: "armv4t", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V4T),
	ArchFlag(name: "armv5", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V5TEJ),
	ArchFlag(name: "xscale", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_XSCALE),
	ArchFlag(name: "armv6", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V6),
	ArchFlag(name: "armv6m", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V6M),
	ArchFlag(name: "armv7", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7),
	ArchFlag(name: "armv7f", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7F),
	ArchFlag(name: "armv7s", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7S),
	ArchFlag(name: "armv7k", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7K),
	ArchFlag(name: "armv7m", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7M),
	ArchFlag(name: "armv7em", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V7EM),
	ArchFlag(name: "armv8m", cputype: CPU_TYPE_ARM, cpusubtype: CPU_SUBTYPE_ARM_V8M_MAIN),
	ArchFlag(name: "arm64_32", cputype: CPU_TYPE_ARM64_32, cpusubtype: CPU_SUBTYPE_ARM64_32_V8)
]

private func getArchFromFlag(_ name: String) -> ArchFlag? {
	archFlags.first { $0.name == name }
}

/*
 * rnd() rounds v to a multiple of r.
 */
private func rnd<T: BinaryInteger>(v: T, r: T) -> T {
	let r2 = r - 1
	let v2 = v + r2
	return v2 & ~r2
}

private func cpuSubtypeWithMask(_ subtype: cpu_subtype_t) -> cpu_subtype_t {
	subtype & cpuSubtypeMask
}

public final class Lipo: Sendable {
	// Thin files from the input file to operate on
	private struct ThinFile {
		var data: Data
		var cputype: cpu_type_t
		var cpusubtype: cpu_subtype_t
		var offset: UInt64
		var size: UInt64
		var align: UInt32
	}

	private struct FatArchEntry {
		var cputype: cpu_type_t
		var cpusubtype: cpu_subtype_t
		var offset: UInt64
		var size: UInt64
		var align: UInt32
	}

	private struct ParsedFat {
		var fat64: Bool
		var originalSize: Int
		var thinFiles: [ThinFile]
	}

	private let removeArchFlags: Set<ArchFlag>
	private let logger = Logger()

	public init?(archs: [String]) {
		var flags = Set<ArchFlag>()
		flags.reserveCapacity(archs.count)

		for flag in archs {
			guard let arch = getArchFromFlag(flag) else {
				logger.error("unknown architecture specification flag: \(flag, privacy: .public)")
				return nil
			}
			if !flags.insert(arch).inserted {
				logger.error("-remove \(arch.name, privacy: .public) specified multiple times")
			}
		}

		removeArchFlags = flags
	}

	public func run(path: String, sizeDiff: inout Int) -> Bool {
		guard let parsed = processInputFile(at: path) else {
			return false
		}

		// Filter out architectures requested for removal.
		let remaining = parsed.thinFiles.filter { thinFile in
			!removeArchFlags.contains {
				$0.cputype == thinFile.cputype && cpuSubtypeWithMask($0.cpusubtype) == cpuSubtypeWithMask(thinFile.cpusubtype)
			}
		}

		// Nothing matched the removal list: leave the file untouched on disk rather than
		// rewriting and replacing it unnecessarily.
		if remaining.count == parsed.thinFiles.count {
			sizeDiff = 0
			return true
		}

		if remaining.isEmpty {
			logger.error("-remove's specified would result in an empty fat file")
			return false
		}

		var newsize = 0
		guard createFat(from: remaining, fat64: parsed.fat64, replacing: path, newsize: &newsize) else {
			return false
		}

		sizeDiff = parsed.originalSize - newsize
		return true
	}

	private func fatHeaderFromFile(_ fatHeader: fat_header) -> fat_header {
		fat_header(magic: UInt32(bigEndian: fatHeader.magic), nfat_arch: UInt32(bigEndian: fatHeader.nfat_arch))
	}

	private func fatHeaderToFile(_ fatHeader: fat_header) -> fat_header {
		fat_header(magic: fatHeader.magic.bigEndian, nfat_arch: fatHeader.nfat_arch.bigEndian)
	}

	private func fatArchFromFile(_ fatArch: fat_arch) -> FatArchEntry {
		FatArchEntry(
			cputype: cpu_type_t(bigEndian: fatArch.cputype),
			cpusubtype: cpu_subtype_t(bigEndian: fatArch.cpusubtype),
			offset: UInt64(UInt32(bigEndian: fatArch.offset)),
			size: UInt64(UInt32(bigEndian: fatArch.size)),
			align: UInt32(bigEndian: fatArch.align)
		)
	}

	private func fatArch64FromFile(_ fatArch: fat_arch_64) -> FatArchEntry {
		FatArchEntry(
			cputype: cpu_type_t(bigEndian: fatArch.cputype),
			cpusubtype: cpu_subtype_t(bigEndian: fatArch.cpusubtype),
			offset: UInt64(bigEndian: fatArch.offset),
			size: UInt64(bigEndian: fatArch.size),
			align: UInt32(bigEndian: fatArch.align)
		)
	}

	private func fatArchToFile(_ fatArch: fat_arch) -> fat_arch {
		fat_arch(
			cputype: fatArch.cputype.bigEndian,
			cpusubtype: fatArch.cpusubtype.bigEndian,
			offset: fatArch.offset.bigEndian,
			size: fatArch.size.bigEndian,
			align: fatArch.align.bigEndian
		)
	}

	private func fatArch64ToFile(_ fatArch: fat_arch_64) -> fat_arch_64 {
		fat_arch_64(
			cputype: fatArch.cputype.bigEndian,
			cpusubtype: fatArch.cpusubtype.bigEndian,
			offset: fatArch.offset.bigEndian,
			size: fatArch.size.bigEndian,
			align: fatArch.align.bigEndian,
			reserved: fatArch.reserved.bigEndian
		)
	}

	/// Checks the input file and breaks it down into thin slices for later operations.
	private func processInputFile(at fileName: String) -> ParsedFat? {
		var status = stat()
		guard lstat(fileName, &status) == 0 else {
			logger.error("can't stat input file '\(fileName, privacy: .public)': \(String(cString: strerror(errno)), privacy: .public)")
			return nil
		}
		guard status.st_mode & S_IFMT == S_IFREG else {
			return nil
		}

		let inputData: Data
		do {
			inputData = try Data(contentsOf: URL(fileURLWithPath: fileName, isDirectory: false), options: [.alwaysMapped, .uncached])
		} catch {
			logger.error("can't map input file '\(fileName, privacy: .public)': \(error.localizedDescription, privacy: .public)")
			return nil
		}

		let size = inputData.count
		guard size >= MemoryLayout<fat_header>.size else {
			return nil
		}

		return inputData.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> ParsedFat? in
			let magic = buffer.loadUnaligned(as: UInt32.self)
			let fat64: Bool
			if magic == FAT_MAGIC || magic == FAT_CIGAM {
				fat64 = false
			} else if magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64 {
				fat64 = true
			} else {
				return nil
			}

			let fatHeader = fatHeaderFromFile(buffer.loadUnaligned(as: fat_header.self))
			let entryCount = Int(fatHeader.nfat_arch)
			let entryStride = fat64 ? MemoryLayout<fat_arch_64>.size : MemoryLayout<fat_arch>.size
			let (entriesSize, multOverflow) = entryCount.multipliedReportingOverflow(by: entryStride)
			let (headerAndEntriesSize, addOverflow) = entriesSize.addingReportingOverflow(MemoryLayout<fat_header>.size)
			if multOverflow || addOverflow || headerAndEntriesSize > size {
				logger.error("truncated or malformed fat file (fat_arch structs would extend past the end of the file) \(fileName, privacy: .public)")
				return nil
			}

			var fatArchs: [FatArchEntry] = []
			fatArchs.reserveCapacity(entryCount)
			for index in 0 ..< entryCount {
				let byteOffset = MemoryLayout<fat_header>.size + index * entryStride
				if fat64 {
					fatArchs.append(fatArch64FromFile(buffer.loadUnaligned(fromByteOffset: byteOffset, as: fat_arch_64.self)))
				} else {
					fatArchs.append(fatArchFromFile(buffer.loadUnaligned(fromByteOffset: byteOffset, as: fat_arch.self)))
				}
			}

			guard !fatArchs.isEmpty else {
				logger.error("fat file contains no architectures \(fileName, privacy: .public)")
				return nil
			}

			var fatArchSet = Set<ArchKey>()
			fatArchSet.reserveCapacity(fatArchs.count)
			for fatArch in fatArchs {
				// Both are read out of the file, so the sum is not formed: it overflows — and
				// traps — on a crafted fat_arch, and the helper processes files it does not own.
				// Subtracting instead cannot overflow, given the first comparison.
				if fatArch.offset > UInt64(size) || fatArch.size > UInt64(size) - fatArch.offset {
					logger.error("truncated or malformed fat file (offset plus size of cputype (\(fatArch.cputype, privacy: .public)) cpusubtype (\(cpuSubtypeWithMask(fatArch.cpusubtype), privacy: .public)) extends past the end of the file) \(fileName, privacy: .public)")
					return nil
				}
				if fatArch.align > UInt32(maxSectionAlign) {
					logger.error("align (2^\(fatArch.align, privacy: .public)) too large of fat file \(fileName, privacy: .public) (cputype (\(fatArch.cputype, privacy: .public)) cpusubtype (\(cpuSubtypeWithMask(fatArch.cpusubtype), privacy: .public))) (maximum 2^\(maxSectionAlign, privacy: .public))")
					return nil
				}
				if (fatArch.offset % UInt64(1 << fatArch.align)) != 0 {
					logger.error("offset \(fatArch.offset, privacy: .public) of fat file \(fileName, privacy: .public) (cputype (\(fatArch.cputype, privacy: .public)) cpusubtype (\(cpuSubtypeWithMask(fatArch.cpusubtype), privacy: .public))) not aligned on its alignment (2^\(fatArch.align, privacy: .public))")
					return nil
				}
				let key = ArchKey(cputype: fatArch.cputype, cpusubtype: fatArch.cpusubtype)
				if !fatArchSet.insert(key).inserted {
					logger.error("fat file \(fileName, privacy: .public) contains two of the same architecture (cputype (\(fatArch.cputype, privacy: .public)) cpusubtype (\(cpuSubtypeWithMask(fatArch.cpusubtype), privacy: .public)))")
					return nil
				}
			}

			let thinFiles = fatArchs.map { fatArch in
				// The upper bound is checked against `size`, so the sum fits in an `Int`.
				let data = inputData.subdata(in: Int(fatArch.offset) ..< Int(fatArch.offset + fatArch.size))
				return ThinFile(
					data: data,
					cputype: fatArch.cputype,
					cpusubtype: fatArch.cpusubtype,
					offset: fatArch.offset,
					size: fatArch.size,
					align: fatArch.align
				)
			}

			return ParsedFat(fat64: fat64, originalSize: size, thinFiles: thinFiles)
		}
	}

	private func writeValue<T>(_ value: T, to fileHandle: FileHandle, path: String, description: String) -> Bool {
		var copy = value
		do {
			try withUnsafeBytes(of: &copy) { bytes in
				try fileHandle.write(contentsOf: bytes)
			}
			return true
		} catch {
			logger.error("can't write \(description, privacy: .public) to output file: \(path, privacy: .public)")
			return false
		}
	}

	private func writeFatArch(_ thinFile: ThinFile, fat64: Bool, to fileHandle: FileHandle, path: String) -> Bool {
		if fat64 {
			let fatArch = fatArch64ToFile(fat_arch_64(
				cputype: thinFile.cputype,
				cpusubtype: thinFile.cpusubtype,
				offset: thinFile.offset,
				size: thinFile.size,
				align: thinFile.align,
				reserved: 0
			))
			return writeValue(fatArch, to: fileHandle, path: path, description: "fat arch")
		} else {
			let fatArch = fatArchToFile(fat_arch(
				cputype: thinFile.cputype,
				cpusubtype: thinFile.cpusubtype,
				offset: UInt32(thinFile.offset),
				size: UInt32(thinFile.size),
				align: thinFile.align
			))
			return writeValue(fatArch, to: fileHandle, path: path, description: "fat arch")
		}
	}

	/// Creates a fat (or thin, when one slice remains) output file and replaces `fileName`.
	private func createFat(from inputThinFiles: [ThinFile], fat64: Bool, replacing fileName: String, newsize: inout Int) -> Bool {
		// The output is written next to the file it replaces, so that the replace below stays on
		// one volume. `mkstemp` picks the name and creates the file exclusively, without following
		// a symbolic link: the helper runs as root over directories a user can write to, where a
		// predictable name — or a link planted at it — would otherwise redirect the write.
		var template = Array("\(fileName).lipo.XXXXXX".utf8CString)
		let fd = mkstemp(&template)
		if fd == -1 {
			logger.error("can't create temporary output file next to \(fileName, privacy: .public)")
			return false
		}
		let temporaryFile = template.withUnsafeBufferPointer { buffer in
			String(cString: buffer.baseAddress!)
		}
		let fileHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

		// None of the failures below cleans up after itself, and a half-written file left inside
		// an app bundle is worse than the failure that came with it.
		var didReplace = false
		defer {
			if !didReplace {
				try? FileManager.default.removeItem(atPath: temporaryFile)
			}
		}

		// Sort the slices by alignment to save space in the output file.
		var thinFiles = inputThinFiles
		if thinFiles.count > 1 {
			thinFiles.sort { $0.align < $1.align }
		}

		let nthinFiles = thinFiles.count
		if nthinFiles > 1 {
			// Order the ARM64 and x86_64h fat_arch entries last, matching cctools lipo.
			let arm64Arch = thinFiles.firstIndex { $0.cputype == CPU_TYPE_ARM64 }
			let x8664hArch = thinFiles.firstIndex {
				$0.cputype == CPU_TYPE_X86_64 && cpuSubtypeWithMask($0.cpusubtype) == CPU_SUBTYPE_X86_64_H
			}

			let magic = fat64 ? FAT_MAGIC_64 : FAT_MAGIC
			let fatHeader = fatHeaderToFile(fat_header(magic: magic, nfat_arch: UInt32(nthinFiles)))
			let entryStride = fat64 ? MemoryLayout<fat_arch_64>.size : MemoryLayout<fat_arch>.size
			var offset = UInt64(MemoryLayout<fat_header>.size + nthinFiles * entryStride)

			for index in thinFiles.indices {
				offset = rnd(v: offset, r: UInt64(1 << thinFiles[index].align))
				thinFiles[index].offset = offset
				let (nextOffset, overflow) = offset.addingReportingOverflow(thinFiles[index].size)
				if overflow {
					logger.error("fat file layout overflow for \(fileName, privacy: .public)")
					return false
				}
				offset = nextOffset
			}

			// Those offsets go back into 32-bit fields below when the input was a 32-bit fat file.
			// The checks in processInputFile bound each slice by the file's size, not their sum, so
			// the layout of a file that is over 4 GiB — of two slices pointing at the same bytes,
			// say — can land past what the field holds, and the conversion would trap rather than
			// fail on a file the helper does not own.
			if !fat64, thinFiles.contains(where: { $0.offset + $0.size > UInt64(UInt32.max) }) {
				logger.error("fat file is too large for a 32-bit fat header \(fileName, privacy: .public)")
				return false
			}

			guard writeValue(fatHeader, to: fileHandle, path: temporaryFile, description: "fat header") else {
				return false
			}

			for (index, thinFile) in thinFiles.enumerated() where index != arm64Arch && index != x8664hArch {
				guard writeFatArch(thinFile, fat64: fat64, to: fileHandle, path: temporaryFile) else {
					return false
				}
			}
			if let arm64Arch {
				guard writeFatArch(thinFiles[arm64Arch], fat64: fat64, to: fileHandle, path: temporaryFile) else {
					return false
				}
			}
			if let x8664hArch {
				guard writeFatArch(thinFiles[x8664hArch], fat64: fat64, to: fileHandle, path: temporaryFile) else {
					return false
				}
			}
		}

		for thinFile in thinFiles {
			if nthinFiles != 1 {
				do {
					try fileHandle.seek(toOffset: thinFile.offset)
				} catch {
					logger.error("can't seek in output file: \(temporaryFile, privacy: .public)")
					return false
				}
			}
			do {
				try fileHandle.write(contentsOf: thinFile.data)
			} catch {
				logger.error("can't write to output file: \(temporaryFile, privacy: .public)")
				return false
			}
		}

		do {
			newsize = Int(try fileHandle.seekToEnd())
		} catch {
			logger.error("can't seek in output file: \(temporaryFile, privacy: .public)")
			return false
		}

		do {
			try fileHandle.close()
		} catch {
			logger.warning("can't close output file: \(temporaryFile, privacy: .public)")
		}

		let temporaryURL = URL(fileURLWithPath: temporaryFile, isDirectory: false)
		let inputURL = URL(fileURLWithPath: fileName, isDirectory: false)
		do {
			try FileManager.default.replaceItem(at: inputURL, withItemAt: temporaryURL, backupItemName: nil, options: [], resultingItemURL: nil)
			didReplace = true
		} catch {
			logger.error("can't move temporary file: '\(temporaryFile, privacy: .public)' to file '\(fileName, privacy: .public)': \(error.localizedDescription)")
			return false
		}

		return true
	}
}
