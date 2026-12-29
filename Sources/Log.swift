//
//  Log.swift
//  Monolingual
//
//  Created by Ingmar Stein on 14.07.14.
//
//

import Foundation

@MainActor
final class Log {
	static var realHomeDirectory: String {
		if let pw = getpwuid(getuid()) {
			return String(cString: pw.pointee.pw_dir)
		} else {
			return FileManager.default.homeDirectoryForCurrentUser.path
		}
	}

	lazy var logFileURL: URL = {
		URL(fileURLWithPath: "\(Log.realHomeDirectory)/Library/Logs/Monolingual.log", isDirectory: false)
	}()

	var logFile: OutputStream?

	let dateFormatter = ISO8601DateFormatter()

	func open() {
		// Opening a log that is already open would drop the stream that is being written to,
		// leaking its file descriptor and splitting one run's entries over two handles.
		guard logFile == nil else { return }

		let logsDirectory = logFileURL.deletingLastPathComponent()
		try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

		logFile = OutputStream(url: logFileURL, append: true)
		logFile?.open()
	}

	func message(_ message: String, timestamp: Bool = true) {
		guard let logFile else { return }
		let entry = timestamp ? "\(dateFormatter.string(from: Date())) \(message)" : message
		let data = [UInt8](entry.utf8)
		var offset = 0
		while offset < data.count {
			let written = data.withUnsafeBytes { bytes in
				guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
					return -1
				}
				return logFile.write(base.advanced(by: offset), maxLength: data.count - offset)
			}
			guard written > 0 else { break }
			offset += written
		}
	}

	func close() {
		logFile?.close()
		logFile = nil
	}

	isolated deinit {
		close()
	}
}

@MainActor let log = Log()
