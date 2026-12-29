//
//  MainView.swift
//  MainView
//
//  Created by Ingmar Stein on 27.09.21.
//  Copyright © 2021 Ingmar Stein. All rights reserved.
//

import SwiftUI
import AppKit
import OSLog
#if canImport(HelperShared)
import HelperShared
#endif

func mach_task_self() -> mach_port_t {
	mach_task_self_
}

struct MainView: View {
	struct ArchitectureInfo {
		let name: String
		let displayName: String
		let cpuType: cpu_type_t
		let cpuSubtype: cpu_subtype_t
	}

	private enum SelectedTab {
		case languages
		case architectures
	}

	@State private var selectedTab: SelectedTab = .languages
	@State private var languages: [LanguageSetting] = []
	@State private var architectures: [ArchitectureSetting] = []
	@State private var languageFilter = ""
	@State private var architectureFilter = ""
	@FocusState private var isFilterFocused: Bool
	@State private var currentArchitecture = "unknown"
	@State private var showingRemoveLanguagesAlert = false
	@State private var showingUnchangedAlert = false
	@State private var showingAllArchitecturesAlert = false

	@State private var blocklist: [BlocklistEntry] = []

	@State private var helperTask = HelperTask()

	private let sipProtectedLocations = ["/System", "/bin"]

	private let logger = Logger()

	private var roots: [Root] {
		// A bundle the user opened with Monolingual is the only root, so that a removal
		// started from it covers nothing else.
		if let application = (NSApp.delegate as? AppDelegate)?.openedApplication {
			return [application]
		} else {
			if let pref = UserDefaults.standard.array(forKey: "Roots") as? [[String: AnyObject]] {
				return pref.map { Root(dictionary: $0) }
			} else {
				return [Root]()
			}
		}
	}

	/// A removal keeps the progress sheet up for as long as it runs, and the alert that
	/// reports how it ended stays on it until the user acknowledges it. A removal that
	/// failed for a reason the app reports itself leaves both off, which takes the sheet
	/// down on its own.
	private var isShowingProgress: Binding<Bool> {
		Binding(get: { helperTask.isRunning || helperTask.outcome != nil },
		        set: { isPresented in
			if !isPresented {
				helperTask.outcome = nil
			}
		})
	}

	/// The rows the filter leaves visible. A filter only ever hides rows: what is checked
	/// stays checked, and a removal still covers the whole list.
	private func filtered<T>(_ items: [T], by query: String, named name: (T) -> String) -> [T] {
		// A stray space is easy to leave behind when pasting, and it matches nothing.
		let query = query.trimmingCharacters(in: .whitespaces)
		guard !query.isEmpty else { return items }
		// `localizedStandardContains` is the comparison the Finder uses: case- and
		// diacritic-insensitive, and aware of the user's locale.
		return items.filter { name($0).localizedStandardContains(query) }
	}

	private var filteredLanguages: [LanguageSetting] {
		filtered(languages, by: languageFilter) { $0.displayName }
	}

	private var filteredArchitectures: [ArchitectureSetting] {
		filtered(architectures, by: architectureFilter) { $0.displayName }
	}

	func removeArchitectures() {
		log.open()

		let version = (Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String) ?? "vUNKNOWN"
		log.message("Monolingual \(version) started\n")
		log.message("Removing architectures:")

		let archs = architectures.filter(\.enabled).map(\.name)
		for arch in archs {
			log.message(" \(arch)", timestamp: false)
		}

		log.message("\nModified files:\n")

		let numArchs = archs.count
		if numArchs == 0 {
			// Asking to remove nothing is answered the same way as a removal that turns out to
			// have nothing to do: say so instead of doing nothing at all.
			showingUnchangedAlert = true
			log.close()
		} else if numArchs == architectures.count {
			showingAllArchitecturesAlert = true
			log.close()
		} else {
			// start things off if we have something to remove!
			let roots = roots

			let includes = roots.filter(\.architectures).map(\.path)
			let excludes = roots.filter { !$0.architectures }.map(\.path) + sipProtectedLocations
			let bl = Set<String>(blocklist.filter(\.architectures).map(\.bundle))

			for item in bl {
				logger.info("Blocking \(item, privacy: .public)")
			}
			for include in includes {
				logger.info("Adding root \(include, privacy: .public)")
			}
			for exclude in excludes {
				logger.info("Excluding root \(exclude, privacy: .public)")
			}

			var request = HelperRequest()
			request.doStrip = UserDefaults.standard.bool(forKey: "Strip")
			request.bundleBlocklist = bl
			request.includes = includes
			request.excludes = excludes
			request.thin = archs

			helperTask.checkAndRunHelper(arguments: request, removal: .architectures)
		}
	}

	private func checkAndRemove() {
		if checkRoots() {
			removeLanguages()
		}
	}

	private func checkRoots() -> Bool {
		var languageEnabled = false
		let roots = roots
		for root in roots where root.languages {
			languageEnabled = true
			break
		}

		if !languageEnabled {
			showingUnchangedAlert = true
		}

		return languageEnabled
	}

	private func removeLanguages() {
		log.open()
		let version = (Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String) ?? "vUNKNOWN"
		log.message("Monolingual \(version) started\n")
		log.message("Removing languages:")

		let roots = roots

		let includes = roots.filter(\.languages).map(\.path)
		let excludes = roots.filter { !$0.languages }.map(\.path) + sipProtectedLocations
		let bl = blocklist.filter(\.languages).map(\.bundle)

		for item in bl {
			logger.info("Blocklisting \(item, privacy: .public)")
		}
		for include in includes {
			logger.info("Adding root \(include, privacy: .public)")
		}
		for exclude in excludes {
			logger.info("Excluding root \(exclude, privacy: .public)")
		}

		var rCount = 0
		var folders = Set<String>()
		for language in languages where language.enabled {
			for path in language.folders {
				folders.insert(path)
				log.message(" \(path)", timestamp: false)
				rCount += 1
			}
		}
		if UserDefaults.standard.bool(forKey: "NIB") {
			folders.insert("designable.nib")
		}

		log.message("\n", timestamp: false)
		if UserDefaults.standard.bool(forKey: "Trash") {
			log.message("Trashed files:\n")
		} else {
			log.message("Deleted files:\n")
		}

		if rCount > 0 {
			// start things off if we have something to remove!

			var request = HelperRequest()
			request.trash = UserDefaults.standard.bool(forKey: "Trash")
			request.uid = getuid()
			request.bundleBlocklist = Set<String>(bl)
			request.includes = includes
			request.excludes = excludes
			request.directories = folders

			helperTask.checkAndRunHelper(arguments: request, removal: .languages(languages))
		} else {
			// Same as on the architectures tab: nothing selected is reported rather than
			// passing for a run that did something.
			showingUnchangedAlert = true
			log.close()
		}
	}

	private func loadData() {
		let currentLocale = Locale.current

		// never check the user's preferred languages, English and the user's locale by default
		let userLanguages = Set<String>(Locale.preferredLanguages.flatMap { language -> [String] in
			let components = language.components(separatedBy: "-")
			if components.count == 1 {
				return [components[0]]
			} else {
				return [components[0], components.joined(separator: "_")]
			}
		} + ["en", currentLocale.identifier, currentLocale.language.languageCode?.identifier ?? ""])

		let knownLocales: [String] = ["ach", "an", "ast", "ay", "bi", "co", "fur", "gd", "gn", "ia", "jv", "ku", "la", "mi", "md", "no", "oc", "qu", "sa", "sd", "se", "su", "tet", "tk_Cyrl", "tl", "tlh", "tt", "wa", "yi", "zh_CN", "zh_TW"]
		// add some known locales not contained in availableLocaleIdentifiers
		let availableLocalizations = Set<String>(Locale.availableIdentifiers + knownLocales)

		let systemLocale = Locale(identifier: "en_US_POSIX")
		languages = [String](availableLocalizations).map { localeIdentifier -> LanguageSetting in
			var folders = ["\(localeIdentifier).lproj"]
			let locale = Locale(identifier: localeIdentifier)
			if let language = locale.language.languageCode?.identifier, let region = locale.region?.identifier {
				if let variantCode = locale.variant?.identifier {
					// e.g. en_US_POSIX
					folders.append("\(language)-\(region)_\(variantCode).lproj")
					folders.append("\(language)_\(region)_\(variantCode).lproj")
				} else if let script = locale.language.script?.identifier {
					// e.g. zh_Hans_SG
					folders.append("\(language)-\(script)-\(region).lproj")
					folders.append("\(language)_\(script)_\(region).lproj")
				} else {
					folders.append("\(language)-\(region).lproj")
					folders.append("\(language)_\(region).lproj")
				}
			} else if let language = locale.language.languageCode?.identifier, let script = locale.language.script?.identifier {
				// e.g. zh_Hans
				folders.append("\(language)-\(script).lproj")
				folders.append("\(language)_\(script).lproj")
			} else if let displayName = systemLocale.localizedString(forIdentifier: localeIdentifier) {
				folders.append("\(displayName).lproj")
			}
			// Deliberately not NSLocalizedString: the key is assembled at runtime, and the
			// string extractor warns about a key it cannot resolve. The handful of these
			// that are needed (locale_md, for one) are kept by hand in Localizable.xcstrings.
			let key = "locale_" + localeIdentifier
			let displayName = currentLocale.localizedString(forIdentifier: localeIdentifier) ?? Bundle.main.localizedString(forKey: key, value: nil, table: nil)
			let setting = LanguageSetting(enabled: !userLanguages.contains(localeIdentifier), folders: folders, displayName: displayName)
			return setting
		}.sorted { $0.displayName < $1.displayName }

		let archs = [
			ArchitectureInfo(name: "arm", displayName: "ARM", cpuType: CPU_TYPE_ARM, cpuSubtype: CPU_SUBTYPE_ARM_ALL),
			ArchitectureInfo(name: "arm64", displayName: "ARM64", cpuType: CPU_TYPE_ARM64, cpuSubtype: CPU_SUBTYPE_ARM64_ALL),
			ArchitectureInfo(name: "arm64v8", displayName: "ARM64v8", cpuType: CPU_TYPE_ARM64, cpuSubtype: CPU_SUBTYPE_ARM64_V8),
			ArchitectureInfo(name: "arm64e", displayName: "ARM64E", cpuType: CPU_TYPE_ARM64, cpuSubtype: CPU_SUBTYPE_ARM64E),
			// Reports its own subtype on the Macs that support it, so without a row of its own
			// the current architecture there would be "unknown".
			ArchitectureInfo(name: "arm64e.x1", displayName: "ARM64E.x1", cpuType: CPU_TYPE_ARM64, cpuSubtype: CPU_SUBTYPE_ARM64E_X1),
			ArchitectureInfo(name: "ppc", displayName: "PowerPC", cpuType: CPU_TYPE_POWERPC, cpuSubtype: CPU_SUBTYPE_POWERPC_ALL),
			ArchitectureInfo(name: "ppc750", displayName: "PowerPC G3", cpuType: CPU_TYPE_POWERPC, cpuSubtype: CPU_SUBTYPE_POWERPC_750),
			ArchitectureInfo(name: "ppc7400", displayName: "PowerPC G4", cpuType: CPU_TYPE_POWERPC, cpuSubtype: CPU_SUBTYPE_POWERPC_7400),
			ArchitectureInfo(name: "ppc7450", displayName: "PowerPC G4+", cpuType: CPU_TYPE_POWERPC, cpuSubtype: CPU_SUBTYPE_POWERPC_7450),
			ArchitectureInfo(name: "ppc970", displayName: "PowerPC G5", cpuType: CPU_TYPE_POWERPC, cpuSubtype: CPU_SUBTYPE_POWERPC_970),
			ArchitectureInfo(name: "ppc64", displayName: "PowerPC 64-bit", cpuType: CPU_TYPE_POWERPC64, cpuSubtype: CPU_SUBTYPE_POWERPC_ALL),
			ArchitectureInfo(name: "ppc970-64", displayName: "PowerPC G5 64-bit", cpuType: CPU_TYPE_POWERPC64, cpuSubtype: CPU_SUBTYPE_POWERPC_970),
			ArchitectureInfo(name: "x86", displayName: "Intel 32-bit", cpuType: CPU_TYPE_X86, cpuSubtype: CPU_SUBTYPE_X86_ALL),
			ArchitectureInfo(name: "x86_64", displayName: "Intel 64-bit", cpuType: CPU_TYPE_X86_64, cpuSubtype: CPU_SUBTYPE_X86_64_ALL),
			ArchitectureInfo(name: "x86_64h", displayName: "Intel 64-bit (Haswell)", cpuType: CPU_TYPE_X86_64, cpuSubtype: CPU_SUBTYPE_X86_64_H)
		]

		var infoCount = mach_msg_type_number_t(MemoryLayout<host_basic_info_data_t>.size / MemoryLayout<integer_t>.size) // HOST_BASIC_INFO_COUNT
		let hostInfoPointer = host_basic_info_t.allocate(capacity: 1)
		// `allocate` hands back uninitialized memory, and it is `host_info` that fills it in, so a
		// call that fails would leave the read below reading whatever happened to be there.
		hostInfoPointer.initialize(to: host_basic_info_data_t())
		let myMachHostSelf = mach_host_self()
		let ret = hostInfoPointer.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { pointer in
				host_info(myMachHostSelf, HOST_BASIC_INFO, pointer, &infoCount)
		}
		mach_port_deallocate(mach_task_self(), myMachHostSelf)
		var hostInfo = hostInfoPointer.move()
		hostInfoPointer.deallocate()

		if hostInfo.cpu_type == CPU_TYPE_X86 {
			// fix host_info
			var x8664: Int = 0
			var x8664Size = Int(MemoryLayout<Int>.size)
			let sysctlResult = sysctlbyname("hw.optional.x86_64", &x8664, &x8664Size, nil, 0)
			if sysctlResult == 0 {
				if x8664 != 0 {
					hostInfo = host_basic_info_data_t(
						max_cpus: hostInfo.max_cpus,
						avail_cpus: hostInfo.avail_cpus,
						memory_size: hostInfo.memory_size,
						cpu_type: CPU_TYPE_X86_64,
						cpu_subtype: (hostInfo.cpu_subtype == CPU_SUBTYPE_X86_64_H) ? CPU_SUBTYPE_X86_64_H : CPU_SUBTYPE_X86_64_ALL,
						cpu_threadtype: hostInfo.cpu_threadtype,
						physical_cpu: hostInfo.physical_cpu,
						physical_cpu_max: hostInfo.physical_cpu_max,
						logical_cpu: hostInfo.logical_cpu,
						logical_cpu_max: hostInfo.logical_cpu_max,
						max_mem: hostInfo.max_mem
					)
				}
			}
		}

		var curArch = NSLocalizedString("unknown", comment: "")
		architectures = archs.map { arch in
			let enabled = ret == KERN_SUCCESS && hostInfo.cpu_type != arch.cpuType
			let architecture = ArchitectureSetting(enabled: enabled, name: arch.name, displayName: arch.displayName)
			if hostInfo.cpu_type == arch.cpuType, hostInfo.cpu_subtype == arch.cpuSubtype {
				curArch = arch.displayName
			}
			return architecture
		}
		currentArchitecture = curArch

		// load blocklist from asset catalog
		if let blocklist = NSDataAsset(name: "blocklist") {
			let decoder = PropertyListDecoder()
			self.blocklist = (try? decoder.decode([BlocklistEntry].self, from: blocklist.data)) ?? []
		}
	}

	private var activeFilter: Binding<String> {
		Binding(
			get: { selectedTab == .languages ? languageFilter : architectureFilter },
			set: { newValue in
				if selectedTab == .languages {
					languageFilter = newValue
				} else {
					architectureFilter = newValue
				}
			}
		)
	}

	var body: some View {
		TabView(selection: $selectedTab) {
			VStack(alignment: .leading) {
				Text("Select the items you wish to remove:")
				Table(filteredLanguages) {
					TableColumn("Remove language") { setting in
						// Looked up in the unfiltered list: the filter hides rows, it does not
						// renumber them, and a toggle has to keep writing through to the setting
						// it belongs to.
						if let index = languages.firstIndex(where: { $0.id == setting.id }) {
							Toggle(setting.displayName, isOn: $languages[index].enabled)
								.toggleStyle(.checkbox)
								// English is never removable: the system needs it, and its
								// removal is one of the ways an installation gets broken beyond
								// repair (see the "never remove the English language files"
								// entry in the help). Variants such as "U.S. English" are not
								// matched here and stay removable.
								.disabled(setting.folders.contains("en.lproj"))
						}
					}
				}
				// The heading above already says what the single column is for, and the
				// header row would just be a redundant bar.
				.tableColumnHeaders(.hidden)
				.overlay {
					if filteredLanguages.isEmpty {
						Text("No matches").foregroundStyle(.secondary)
					}
				}
				HStack {
					Spacer()
					Button("Remove …") {
						// Display a warning first
						showingRemoveLanguagesAlert = true
					}
					.alert("Are you sure you want to remove these languages?", isPresented: $showingRemoveLanguagesAlert) {
						Button("Cancel", role: .cancel) {}
						Button("Continue", role: .destructive) {
							checkAndRemove()
						}
					} message: {
						Text("You will not be able to restore them without reinstalling macOS.")
					}
				}.padding()
			}
			.padding()
			.tabItem {
				Text("Languages")
			}
			.tag(SelectedTab.languages)
			VStack(alignment: .leading) {
				Text("Select the items you wish to remove:")
				Table(filteredArchitectures) {
					TableColumn("Remove architecture") { setting in
						if let index = architectures.firstIndex(where: { $0.id == setting.id }) {
							Toggle(setting.displayName, isOn: $architectures[index].enabled)
								.toggleStyle(.checkbox)
						}
					}
				}
				.tableColumnHeaders(.hidden)
				.overlay {
					if filteredArchitectures.isEmpty {
						Text("No matches").foregroundStyle(.secondary)
					}
				}
				HStack {
					Text("Current architecture: \(currentArchitecture)")
					Spacer()
					Button("Remove …") {
						removeArchitectures()
					}
				}.padding()
			}
			.padding()
			.tabItem {
				Text("Architectures")
			}
			.tag(SelectedTab.architectures)
		}
		// Grouped tabs sit in the window body rather than the title bar, leaving the toolbar
		// for the search field alone. Keeping a single searchable modifier on the TabView and
		// omitting the redundant window title lets the window narrow to 360 points without
		// dropping the search field or triggering a toolbar overflow chevron.
		.tabViewStyle(.grouped)
		.searchable(text: activeFilter, placement: .toolbar)
		.searchFocused($isFilterFocused)
		.toolbar(removing: .title)
		.padding()
		.frame(minWidth: 360)
		// Attached here rather than to the button that starts a removal, so that the sheet
		// reports a removal from either tab. The architecture tab has no confirmation alert
		// of its own, but it does produce an outcome like any other run.
		.sheet(isPresented: isShowingProgress) {
			ProgressView(task: helperTask)
		}
		// Neither of these is about the languages tab alone: a removal that covers nothing and
		// a removal of every architecture are both decided across tabs, so they present on top
		// of whichever one the user is on.
		.alert("Monolingual is stopping without making any changes.", isPresented: $showingUnchangedAlert) {
			Button("OK", role: .cancel) {}
		} message: {
			Text("Your OS has not been modified.")
		}
		.alert("Removing all architectures will make macOS inoperable.", isPresented: $showingAllArchitecturesAlert) {
			Button("OK", role: .cancel) {}
		} message: {
			Text("Please keep at least one architecture and try again.")
		}
		.alert(helperTask.installationFailure?.title ?? "", isPresented: Binding(
			get: { helperTask.installationFailure != nil },
			set: { isPresented in
				if !isPresented {
					helperTask.installationFailure = nil
				}
			}
		)) {
			if helperTask.installationFailure?.canOpenSystemSettings == true {
				Button("Open System Settings") {
					HelperInstaller.openSystemSettingsLoginItems()
				}
			}
			Button("OK", role: .cancel) {}
		} message: {
			Text(helperTask.installationFailure?.message ?? "")
		}
		.task {
			// The window opens with the search field ready for typing, which is the behavior
			// the list had before 2.0 and the reason the filter is here at all: open the app,
			// type a language, watch it narrow.
			isFilterFocused = true
			loadData()
			// Load the remote blocklist asynchronously, and only ever let it replace the
			// blocklist from the asset catalog. The URL below answered with a 404 and an HTML
			// body at one point, which reset the blocklist to nil and crashed the next removal.
			//
			// It is the list of bundles the privileged helper refuses to touch, so losing it
			// means losing that protection rather than a list going stale: a truncated body, an
			// empty list, or a redirect to somewhere other than the published URL all leave the
			// bundled blocklist in place.
			if let (data, response) = try? await URLSession.shared.data(from: Self.blocklistURL),
			   let http = response as? HTTPURLResponse,
			   http.statusCode == 200,
			   http.url?.scheme == "https",
			   http.url?.host == Self.blocklistHost,
			   data.count < 1_000_000,
			   let entries = try? PropertyListDecoder().decode([BlocklistEntry].self, from: data),
			   !entries.isEmpty {
				blocklist = entries
			}
		}
	}

	private static let blocklistURL = URL(string: "https://ingmarstein.github.io/Monolingual/blocklist.plist")!
	private static let blocklistHost = "ingmarstein.github.io"
}

struct MainView_Previews: PreviewProvider {
	static var previews: some View {
		MainView()
	}
}
