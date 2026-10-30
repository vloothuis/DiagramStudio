import AppKit
import SwiftUI

/// Get Styles in Settings > Checks: the catalogue of Vale packages, Add
/// from URL, Check for Updates and the installed packages. A download is
/// checked and read first; the user then sees its licence and whether a
/// published checksum checked it, and installs it or not. See
/// ValePackages.swift.
struct GetStylesSheet: View {
    @ObservedObject var store: ValePackageStore
    @ObservedObject var checks: ChecksLibrary
    /// Selects an installed style in Settings > Checks.
    var select: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    /// What is downloading: a catalogue entry's id, or `url`.
    @State private var busy: String?
    @State private var failures: [String: String] = [:]
    /// A checked download that waits for Install.
    @State private var pending: ValePackageDownload?
    @State private var address = ""
    /// The zip files of a release, when it has several.
    @State private var choice: (source: ValePackageSource, assets: [String])?
    @State private var task: Task<Void, Never>?

    private static let urlKey = "url" // Not localised: key
    /// The size of the sheet when the window has room for it. It can be
    /// smaller, down to the size in `body`; the lists then scroll.
    static let idealSize = CGSize(width: 660, height: 600)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pending {
                InstallConfirmation(download: pending, existing: pending.styleNames.filter { name in checks.userStyles.contains { $0.name == name } },
                                    cancel: { self.pending = nil }, install: { install(pending) })
            } else {
                browser
            }
        }
        .frame(minWidth: 600, idealWidth: Self.idealSize.width, minHeight: 440, idealHeight: Self.idealSize.height)
        .onDisappear { task?.cancel() }
    }

    // MARK: Browser

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Get Styles").font(.title2)
                Text("Vale styles that others publish on GitHub. They are not part of Diagram Studio: it downloads a style only when you install it, and checks the file against the SHA-256 checksum that GitHub publishes. Nothing in a style runs.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()
            List {
                Section("Catalogue") {
                    ForEach(store.catalogue.packages) { entry in
                        CatalogueRow(entry: entry, package: store.installed(entry.id), newVersion: store.updates[entry.id], busy: busy == entry.id,
                                     failure: failures[entry.id], install: { get(entry) }, update: { update(entry.id) }, remove: { uninstall(entry.id) },
                                     show: { select(entry.id); dismiss() })
                    }
                }
                let others = checks.packages.filter { package in !store.catalogue.packages.contains { $0.id == package.style } }
                if !others.isEmpty {
                    Section("Added from URL") {
                        ForEach(others, id: \.style) { package in
                            AddedRow(package: package, newVersion: store.updates[package.style], busy: busy == package.style, failure: failures[package.style],
                                     update: { update(package.style) }, remove: { uninstall(package.style) }, show: { select(package.style); dismiss() })
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            footer
                .padding(16)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Add from URL", text: $address, prompt: Text(verbatim: "https://github.com/owner/style"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addFromURL)
                    .accessibilityLabel("GitHub repository or zip file address")
                Button("Add from URL\u{2026}", action: addFromURL)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || busy != nil)
                if busy == Self.urlKey { ProgressView().controlSize(.small) }
            }
            if let choice {
                HStack {
                    Text("The release has several zip files. Choose one:")
                    ForEach(choice.assets, id: \.self) { name in
                        Button(name) { download(asset: name, of: choice.source) }
                    }
                    Button("Cancel") { self.choice = nil }
                }
                .accessibilityElement(children: .contain)
            }
            if let failure = failures[Self.urlKey] {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Check for Updates") { task = Task { await store.checkForUpdates() } }
                    .disabled(store.isCheckingForUpdates || checks.packages.isEmpty)
                if store.isCheckingForUpdates { ProgressView().controlSize(.small) }
                Text(updateStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Check for style updates weekly", isOn: Binding(get: { store.checksWeekly }, set: { store.checksWeekly = $0 }))
                    .help("Diagram Studio asks GitHub for new releases of your installed styles once a week, when it starts. It installs nothing without you.")
            }
            if let failure = store.updateFailure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                Text("Styles are downloaded from GitHub and are not included in Diagram Studio. Each has its own licence.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var updateStatus: String {
        if store.isCheckingForUpdates { return String(localized: "Checking\u{2026}") }
        guard let date = store.lastCheck else { return String(localized: "Updates are only checked when you ask.") }
        let when = date.formatted(.relative(presentation: .named))
        let count = store.updates.count
        return count == 0 ? String(localized: "No updates. Checked \(when).") : String(localized: "Updates for \(count) styles. Checked \(when).")
    }

    // MARK: Actions

    private func get(_ entry: ValePackageCatalog.Entry) {
        run(entry.id) { try await store.download(entry) }
    }

    private func update(_ style: String) {
        guard let package = store.installed(style) else { return }
        run(style) { try await store.downloadUpdate(package) }
    }

    private func addFromURL() {
        let text = address
        failures[Self.urlKey] = nil
        choice = nil
        let source: ValePackageSource
        do { source = try ValePackageSource.parse(text, allowsLoopback: store.client.allowsLoopback) } catch {
            failures[Self.urlKey] = error.localizedDescription
            return
        }
        busy = Self.urlKey
        task = Task {
            defer { busy = nil }
            do {
                if let found = try await store.assets(of: source), found.assets.count > 1 {
                    choice = (source, found.assets.map(\.name))
                    return
                }
                pending = try await store.download(source, requiresDigest: false)
            } catch {
                if !Task.isCancelled { failures[Self.urlKey] = error.localizedDescription }
            }
        }
    }

    private func download(asset: String, of source: ValePackageSource) {
        guard case .github(let repository, _, let tag) = source else { return }
        choice = nil
        run(Self.urlKey) { try await store.download(.github(repository, asset: asset, tag: tag), requiresDigest: false) }
    }

    private func run(_ key: String, _ work: @escaping @MainActor () async throws -> ValePackageDownload) {
        guard busy == nil else { return }
        busy = key
        failures[key] = nil
        task = Task {
            defer { busy = nil }
            do {
                pending = try await work()
            } catch {
                if !Task.isCancelled { failures[key] = error.localizedDescription }
            }
        }
    }

    private func install(_ download: ValePackageDownload) {
        do {
            let names = try store.install(download)
            pending = nil
            address = ""
            if let first = names.first { select(first) }
        } catch {
            pending = nil
            failures[download.catalogueID ?? Self.urlKey] = error.localizedDescription
        }
    }

    private func uninstall(_ style: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move the style \(style) to the Trash?")
        alert.informativeText = String(localized: "Its settings go too. You can install it again from here.")
        alert.addButton(withTitle: String(localized: "Move to Trash"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try store.uninstall(style) } catch { failures[style] = error.localizedDescription }
    }
}

/// The names of the licences in the catalogue.
enum LicenceName {
    static func title(_ spdx: String) -> String {
        switch spdx {
        case "MIT": String(localized: "MIT License")
        case "BSD-3-Clause": String(localized: "BSD 3-Clause License")
        case "Apache-2.0": String(localized: "Apache License 2.0")
        default: spdx
        }
    }
}

/// A package of the catalogue, with Install, Update or its version.
private struct CatalogueRow: View {
    let entry: ValePackageCatalog.Entry
    let package: InstalledPackage?
    let newVersion: String?
    let busy: Bool
    let failure: String?
    let install: () -> Void
    let update: () -> Void
    let remove: () -> Void
    let show: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: entry.name).font(.headline)
                Text(verbatim: entry.description)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Text(verbatim: ChecksText.languages(entry.languages) + " \u{00B7} " + LicenceName.title(entry.licence))
                        .foregroundStyle(.secondary)
                    Link("Website", destination: entry.homepage)
                    Link("Source", destination: entry.repositoryURL)
                }
                .font(.caption)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            PackageState(name: entry.name, package: package, update: newVersion, busy: busy, install: install, updateAction: update, remove: remove, show: show)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: entry.name))
    }
}

/// A package from Add from URL.
private struct AddedRow: View {
    let package: InstalledPackage
    let newVersion: String?
    let busy: Bool
    let failure: String?
    let update: () -> Void
    let remove: () -> Void
    let show: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: package.style).font(.headline)
                Text(verbatim: package.source.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if !package.verified {
                    Label("Installed without a checksum", systemImage: "exclamationmark.shield")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            PackageState(name: package.style, package: package, update: newVersion, busy: busy, install: {}, updateAction: update, remove: remove, show: show)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: package.style))
    }
}

/// Install, Update to a version, or the installed version with Show and
/// Move to Trash.
private struct PackageState: View {
    let name: String
    let package: InstalledPackage?
    let update: String?
    let busy: Bool
    let install: () -> Void
    let updateAction: () -> Void
    let remove: () -> Void
    let show: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Downloading \(name)"))
            } else if let update {
                Button(String(localized: "Update to \(update)\u{2026}"), action: updateAction)
                    .accessibilityLabel(String(localized: "Update \(name) to \(update)"))
            } else if package == nil {
                Button("Install\u{2026}", action: install)
                    .accessibilityLabel(String(localized: "Install \(name)"))
            }
            if let package {
                Text(package.version.map { String(localized: "Installed \($0)") } ?? String(localized: "Installed"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Show", action: show)
                        .accessibilityLabel(String(localized: "Show \(name) in Settings > Checks"))
                    Button("Move to Trash", action: remove)
                        .accessibilityLabel(String(localized: "Move \(name) to the Trash"))
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .fixedSize()
    }
}

/// The step before Install: what was downloaded, whether a published
/// checksum checked it, and its licence.
private struct InstallConfirmation: View {
    let download: ValePackageDownload
    let existing: [String]
    let cancel: () -> Void
    let install: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Install \(ListFormatter.localizedString(byJoining: download.styleNames))?"))
                .font(.title2)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Source").foregroundStyle(.secondary)
                    Text(verbatim: download.source.title).textSelection(.enabled)
                }
                if let version = download.version {
                    GridRow {
                        Text("Version").foregroundStyle(.secondary)
                        Text(verbatim: version)
                    }
                }
                GridRow {
                    Text("Rules").foregroundStyle(.secondary)
                    Text("\(download.ruleCount) rules")
                }
                GridRow {
                    Text("Licence").foregroundStyle(.secondary)
                    Text(download.licence.map(LicenceName.title) ?? String(localized: "Unknown. Read the repository’s licence before you install."))
                }
            }
            if download.isVerified {
                Label("Checked: the download matches the SHA-256 checksum that GitHub publishes.", systemImage: "checkmark.shield")
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Not verified. Nothing published a SHA-256 checksum for this file, so Diagram Studio cannot tell whether it is the file that its author published. Install it only if you trust the address.",
                      systemImage: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: "SHA-256: " + download.digest) // Not localised: name of the algorithm
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if !existing.isEmpty {
                Label(String(localized: "This replaces your style \(ListFormatter.localizedString(byJoining: existing)). Its settings stay."), systemImage: "arrow.triangle.2.circlepath")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Licence text").font(.headline)
            GroupBox {
                ScrollView {
                    Text(verbatim: download.licenceText ?? String(localized: "The download has no licence file."))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity)
            .accessibilityLabel("Licence text")
            Text("Diagram Studio copies the rules into your styles folder and runs nothing in them.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(download.isVerified ? String(localized: "Install") : String(localized: "Install Without Verification"), action: install)
                    .keyboardShortcut(download.isVerified ? .defaultAction : nil)
            }
        }
        .padding(20)
    }
}
