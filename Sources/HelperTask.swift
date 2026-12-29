//
//  HelperTask.swift
//  Monolingual
//
//  Created by Ingmar Stein on 30.12.21.
//  Copyright © 2021 Ingmar Stein. All rights reserved.
//

import Foundation
import AppKit
import UserNotifications
import OSLog
import XPC
#if canImport(HelperShared)
import HelperShared
#endif

import Observation

/// Receives what the helper reports on the listener `HelperTask` opens.
///
/// The point of it is the session the listener accepts: `XPCPeerHandler` is the only form of
/// `accept` that hands one out while it is still inactive, and an inactive session is the only
/// one a peer requirement can be attached to. Everything else is the handler the listener
/// registered, verbatim.
private struct ProgressPeerHandler: XPCPeerHandler {
	typealias Input = XPCDictionary
	typealias Output = XPCDictionary

	let receive: @Sendable (XPCDictionary) -> Void

	func handleIncomingRequest(_ dictionary: XPCDictionary) -> XPCDictionary? {
		receive(dictionary)
		return nil
	}
}

@MainActor @Observable class HelperTask {
	/// How a removal ended, for the alert that reports it.
	enum Outcome {
		case completed
		case cancelled
	}

	/// What a run removes. The progress messages are worded for it: a removal of languages
	/// names the language a file belongs to, stripping architectures does not.
	enum Removal {
		case languages([LanguageSetting])
		case architectures
	}

	/// The session to the privileged helper.
	private var session: XPCSession?
	/// The listener the helper reports progress and the result on.
	private var progressListener: XPCListener?
	private var progressResetTimer: Timer?
	/// True while installing/connecting before `isRunning` flips on, preventing overlapping runs.
	private var isStarting = false
	/// Maps each `.lproj` folder name to its localized display name for fast progress formatting.
	private var languageNameByFolder: [String: String] = [:]
	private let logger = Logger()
	private let installer = HelperInstaller()
	/// Asking for permission to notify is a prompt, so it is left for the first notification.
	private var askedForNotificationPermission = false
	var text = ""
	var file = ""
	var byteCount: Int64 = 0
	var isRunning = false
	/// Set once a removal is over, and cleared when the user acknowledges the alert it brings up.
	var outcome: Outcome?

	/// Set when the privileged helper is unavailable, for instance because it still has to be
	/// allowed in System Settings.
	var installationFailure: HelperInstallationFailure?

	/// What the running removal is removing.
	private var removal: Removal = .languages([])

	/// Starts a removal. `removal` says what it covers, which is what its progress messages are
	/// worded for.
	func checkAndRunHelper(arguments: HelperRequest, removal: Removal) {
		guard !isStarting, !isRunning else {
			return
		}

		isStarting = true
		self.removal = removal
		switch removal {
		case let .languages(languages):
			var lookup: [String: String] = [:]
			lookup.reserveCapacity(languages.count * 2)
			for language in languages {
				for folder in language.folders where lookup[folder] == nil {
					lookup[folder] = language.displayName
				}
			}
			languageNameByFolder = lookup
		case .architectures:
			languageNameByFolder = [:]
		}

		// Anything the previous removal reported is acknowledged by now, and a leftover
		// outcome would present its alert again over this run.
		outcome = nil

		Task {
			defer {
				isStarting = false
				// If startup failed before `performRemoval` took ownership of the run, close the
				// log opened by the caller rather than leaking the file descriptor.
				if !isRunning {
					log.close()
				}
			}

			do {
				try await installer.installIfNeeded()
			} catch let failure as HelperInstallationFailure {
				logger.error("Helper is unavailable: \(failure.message, privacy: .public)")
				installationFailure = failure
				return
			} catch {
				logger.error("Helper is unavailable: \(error.localizedDescription, privacy: .public)")
				installationFailure = .registrationFailed(error)
				return
			}

			await runHelper(arguments: arguments)
		}
	}

	// MARK: - Talking to the helper

	/// Sends a message and waits for the helper's reply, or returns nil if it does not answer.
	private func request(_ message: HelperMessage) async -> HelperReply? {
		guard let session else {
			return nil
		}

		do {
			let reply: HelperReply = try await withCheckedThrowingContinuation { continuation in
				do {
					try session.send(message: HelperWire.dictionary(for: message)) { result in
						switch result {
						case let .success(dictionary):
							continuation.resume(with: Result { try HelperWire.message(HelperReply.self, in: dictionary) })
						case let .failure(error):
							continuation.resume(throwing: error)
						}
					}
				} catch {
					continuation.resume(throwing: error)
				}
			}
			return reply
		} catch {
			logger.error("The helper did not answer: \(error.localizedDescription, privacy: .public)")
			return nil
		}
	}

	/// Sends a message and cancels the connection if the helper does not answer within `timeout`.
	private func requestWithTimeout(_ message: HelperMessage, timeout: Duration = .seconds(10)) async -> HelperReply? {
		let timeoutTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: timeout)
			guard let self, !Task.isCancelled, !self.isRunning else { return }
			self.logger.error("Helper did not answer within \(timeout, privacy: .public)")
			self.installationFailure = .helperUnreachable
			// Cancelling lets the request that is still waiting give up, rather than hanging
			// on a helper that never answers.
			self.closeConnection()
		}
		defer { timeoutTask.cancel() }

		return await request(message)
	}

	/// Sends a message the helper does not answer.
	private func send(_ message: HelperMessage) {
		guard let session else {
			return
		}

		do {
			try session.send(message: HelperWire.dictionary(for: message))
		} catch {
			logger.error("Could not send a message to the helper: \(error.localizedDescription, privacy: .public)")
		}
	}

	/// Opens the connection to the helper, which XPC only accepts from the helper this app
	/// ships with.
	private func connectToHelper() -> Bool {
		// Anything left over from an earlier attempt is closed first: XPC crashes when an
		// active session is released without being cancelled.
		closeConnection()

		do {
			// The requirement is settled before the session is activated — XPC only accepts it
			// on a session that is not active yet — so there is no `activate()` to call here.
			session = try XPCSession(machService: HelperService.machServiceName,
			                         options: .privileged,
			                         requirement: HelperService.helperPeerRequirement,
			                         cancellationHandler: { [weak self] error in
				Task { @MainActor in
					self?.connectionDidEnd(error)
				}
			})

			return true
		} catch {
			logger.error("Could not connect to the helper: \(error.localizedDescription, privacy: .public)")
			return false
		}
	}

	/// Opens the listener the helper reports progress and the result on.
	private func openProgressListener() -> XPCListener {
		// An anonymous listener listens as soon as it is created, and releasing one is safe;
		// there is no `activate()` to call, and calling one would be a misuse crash.
		//
		// Only the helper this app ships with may report on it. An anonymous listener takes no
		// requirement of its own — the only initializer that has one is for a service — and a
		// requirement can only be attached to a session that is not active yet, so it goes on the
		// session the listener accepts, which is what `accept`'s handler form is for.
		XPCListener { [weak self] request in
			request.accept { session in
				session.setPeerRequirement(HelperService.helperPeerRequirement)
				return ProgressPeerHandler { dictionary in
					guard let reply = try? HelperWire.message(HelperReply.self, in: dictionary) else {
						return
					}
					Task { @MainActor in
						self?.receive(reply)
					}
				}
			}
		}
	}

	/// Closes both connections. Clearing the session first keeps the cancellation handler from
	/// reporting a connection we closed ourselves.
	private func closeConnection() {
		let session = self.session
		self.session = nil
		progressListener?.cancel()
		progressListener = nil
		session?.cancel(reason: "finished")
	}

	/// The session to the helper ended. A helper that has finished a removal exits, and that is
	/// what ends the session, so this is how every run ends; only a connection that goes away
	/// while a removal is running is a failure.
	private func connectionDidEnd(_ error: XPCRichError) {
		guard session != nil else {
			return
		}
		session = nil

		guard isRunning else {
			logger.debug("The helper exited: \(String(describing: error), privacy: .public)")
			return
		}

		logger.error("Lost the connection to the helper: \(String(describing: error), privacy: .public)")
		// It went away mid-removal, so there is no result left to wait for.
		installationFailure = .helperUnreachable
		progressDidEnd(outcome: nil)
	}

	// MARK: - Running a request

	private func runHelper(arguments: HelperRequest) async {
		if !connectToHelper() {
			// A registration goes stale when the app it was made from is rebuilt or moved: Service
			// Management keeps reporting the daemon as registered, but there is no helper behind
			// the service any more, and connecting to it fails. Registering the daemon again is
			// what brings the helper in this bundle back, so it is tried once here rather than
			// reported.
			if let failure = await registerOwnHelper(replacing: nil) {
				installationFailure = installationFailure ?? failure
				return
			}
		}

		// Either attempt above leaves its own session in place, so the removal runs on the
		// connection that was just established.
		guard session != nil else {
			installationFailure = installationFailure ?? .helperUnreachable
			return
		}

		let reply = await requestWithTimeout(.version)

		// The helper lives inside the app bundle and therefore reports the version of the
		// app. Anything else means another copy of Monolingual registered its helper under
		// the same name, or that a helper installed by an older version is still answering.
		// Registering this bundle's helper is what puts that right, so it is tried once here
		// rather than reported: only a helper that keeps answering with another version is
		// worth an alert.
		guard case let .version(helperVersion)? = reply else {
			installationFailure = installationFailure ?? .helperUnreachable
			return
		}
		if helperVersion != HelperInstaller.appVersion, let failure = await registerOwnHelper(replacing: helperVersion) {
			// A helper the timeout gave up on is already reported as unreachable, which is
			// what went wrong; only a failure of the attempt itself is still to be reported.
			installationFailure = installationFailure ?? failure
			return
		}

		await performRemoval(arguments: arguments)
	}

	/// Registers the helper in this app bundle in place of the one that answered with `version`,
	/// or of a registration that has no helper behind it when `version` is nil, and asks the
	/// service once more which helper it is running. Returns the failure to report, or nil when
	/// the service now answers with this bundle's helper.
	private func registerOwnHelper(replacing version: String?) async -> HelperInstallationFailure? {
		if let version {
			logger.notice("The helper reports version \(version, privacy: .public); registering the one in this bundle")
		} else {
			logger.notice("The registered helper does not answer; registering the one in this bundle")
		}

		// What is recorded says the registration is this version's, which is what keeps
		// `installIfNeeded` from renewing it. Forgetting it is what makes it register the
		// daemon again — the only way to get the bundled helper answering.
		HelperInstaller.forgetRegisteredVersion()
		closeConnection()

		do {
			try await installer.installIfNeeded()
		} catch let failure as HelperInstallationFailure {
			// Registering this bundle's helper is a registration of its own as far as the
			// system is concerned, so it can end up waiting for the administrator's approval
			// just like the first one did.
			return failure
		} catch {
			return .registrationFailed(error)
		}

		guard connectToHelper(), case let .version(registered)? = await requestWithTimeout(.version) else {
			return .helperUnreachable
		}
		guard registered == HelperInstaller.appVersion else {
			logger.error("The helper still reports version \(registered, privacy: .public)")
			return .outdatedHelper(registered)
		}
		return nil
	}

	private func performRemoval(arguments: HelperRequest) async {
		guard let session else {
			installationFailure = .helperUnreachable
			return
		}
		let listener = openProgressListener()
		progressListener = listener

		byteCount = 0
		text = NSLocalizedString("Removing...", comment: "")
		file = ""
		isRunning = true
		ProcessInfo.processInfo.disableSuddenTermination()

		do {
			// The endpoint and the request travel as two messages: `XPCSession.send` requires
			// all values of a dictionary to have the same type.
			try session.send(message: HelperWire.dictionary(carrying: listener.endpoint))
		} catch {
			logger.error("Could not send the progress endpoint: \(error.localizedDescription, privacy: .public)")
			installationFailure = .helperUnreachable
			progressDidEnd(outcome: nil)
			return
		}

		let reply = await request(.process(arguments))
		guard case .accepted? = reply else {
			logger.error("The helper did not accept the request")
			installationFailure = .helperUnreachable
			progressDidEnd(outcome: nil)
			return
		}

		notify(title: NSLocalizedString("Monolingual started", comment: ""),
		       body: NSLocalizedString("Started removing files", comment: ""))
	}

	/// Handles a reply that arrives over the progress connection.
	private func receive(_ reply: HelperReply) {
		switch reply {
		case let .progress(file, size, appName):
			byteCount += Int64(size)
			processProgress(file: URL(fileURLWithPath: file, isDirectory: false), size: size, appName: appName)
		case let .finished(exitCode):
			logger.info("Helper finished with exit code: \(exitCode, privacy: .public)")
			logger.info("Files removed. Space saved: \(self.byteCount)")
			progressDidEnd(outcome: exitCode == Int(EXIT_SUCCESS) ? .completed : .cancelled)
		case .version, .accepted:
			// Those answer a request directly, and are handled where it is sent.
			logger.error("Unexpected reply on the progress connection")
		}
	}

	/// Ends the run and shuts the helper down. `outcome` is nil for a run that failed for a
	/// reason already reported through `installationFailure`, which brings up its own alert.
	private func progressDidEnd(outcome: Outcome?) {
		guard isRunning else {
			return
		}

		isRunning = false
		progressResetTimer?.invalidate()
		progressResetTimer = nil

		// The listener has done its job, but the session is deliberately left open: exiting is
		// also what stops a removal that is still running, so the message has to reach the
		// helper before the connection goes away. The helper exits on it, and that is what ends
		// the session.
		progressListener?.cancel()
		progressListener = nil
		send(.exit(outcome == .completed ? Int(EXIT_SUCCESS) : Int(EXIT_FAILURE)))

		// A helper that does not get around to exiting must not keep the session alive, so it
		// is closed anyway after a while — unless a newer run has replaced it by then.
		let endingSession = session
		Task {
			try? await Task.sleep(for: .seconds(10))
			guard session === endingSession else { return }
			closeConnection()
		}

		self.outcome = outcome

		if outcome == .completed {
			notify(title: NSLocalizedString("Monolingual finished", comment: ""),
			       body: NSLocalizedString("Finished removing files", comment: ""))
		}

		log.close()

		ProcessInfo.processInfo.enableSuddenTermination()
	}

	public func cancel() {
		text = NSLocalizedString("Canceling operation...", comment: "")
		file = ""

		logger.info("Cancelled. Space saved: \(self.byteCount)")

		progressDidEnd(outcome: .cancelled)
	}

	private func notify(title: String, body: String) {
		let center = UNUserNotificationCenter.current()
		let content = UNMutableNotificationContent()
		content.title = title
		content.body = body

		// A trigger listing every component of the current date never matches again, so the
		// system would drop the notification without ever showing it. A nil trigger is how a
		// notification is delivered right away.
		let request = UNNotificationRequest(identifier: UUID().uuidString,
		                                    content: content,
		                                    trigger: nil)

		// The system drops a notification the user has not allowed, and asking for that
		// permission is a prompt — so it is asked for on the first notification, which is
		// the one a removal starting posts.
		Task {
			if !askedForNotificationPermission {
				askedForNotificationPermission = true
				do {
					guard try await center.requestAuthorization(options: [.alert, .sound]) else {
						logger.info("Not showing a notification: Monolingual is not allowed to notify")
						return
					}
				} catch {
					logger.error("Could not ask for permission to notify: \(error.localizedDescription, privacy: .public)")
					return
				}
			}

			do {
				try await center.add(request)
			} catch {
				logger.error("Could not show a notification: \(error.localizedDescription, privacy: .public)")
			}
		}
	}

	private func processProgress(file: URL, size: Int, appName: String?) {
		log.message("\(file.path): \(size)\n")

		let message: String
		switch removal {
		case .architectures:
			message = NSLocalizedString("Removing architecture from universal binary", comment: "")
		case .languages:
			// A file belongs to a language when one of its path components is a folder that
			// language owns.
			let lookup = languageNameByFolder
			let displayName = file.pathComponents.lazy.compactMap { lookup[$0] }.first

			switch (displayName, appName) {
			case let (displayName?, app?):
				message = String(format: NSLocalizedString("Removing language %@ from %@…", comment: ""), displayName, app)
			case let (displayName?, nil):
				message = String(format: NSLocalizedString("Removing language %@…", comment: ""), displayName)
			default:
				message = String(format: NSLocalizedString("Removing %@…", comment: ""), file.absoluteString)
			}
		}

		self.text = message
		self.file = file.path

		self.progressResetTimer?.invalidate()
		self.progressResetTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
			Task { @MainActor [weak self] in
				guard let self, self.isRunning else { return }
				self.text = NSLocalizedString("Removing...", comment: "")
				self.file = ""
			}
		}
	}
}
