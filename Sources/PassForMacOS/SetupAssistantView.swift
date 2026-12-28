import AppKit
import PassCore
import SwiftUI

/// Walks a new user through everything the app needs: Homebrew, then GnuPG, pass and pinentry-mac,
/// the passphrase prompt, a secret key, then a store. Each step can be skipped, and steps already
/// done show as done. The last step is the usual Create or Clone a Store sheet.
struct SetupAssistantSheet: View {
    typealias Step = SetupAssistant.Step

    /// Opens at this step instead of the first one left to do (the demo capture uses it).
    var initialStep: Step?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .tools
    @State private var status: SetupAssistant.Status?
    @State private var keys: [StoreSetup.SecretKey]?
    @State private var chosenKey: String?
    @State private var newKey: StoreSetup.NewKey?
    @State private var isCreatingKey = false
    @State private var log: [String] = []
    @State private var isInstalling = false
    @State private var installTask: Task<Void, Never>?
    @State private var problem: String?
    @State private var didChooseStartingStep = false

    var body: some View {
        Group {
            if step == .store {
                StoreSetupSheet(preferredKey: chosenKey, onBack: { step = .key })
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch step {
                            case .tools: toolsStep
                            case .prompt: promptStep
                            case .key: keyStep
                            case .store: EmptyView()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let problem {
                        Label(problem, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    footer
                }
                .padding(20)
                .frame(width: 600, height: 560)
            }
        }
        .task {
            await recheck()
            if !didChooseStartingStep {
                didChooseStartingStep = true
                // Open at the first thing left to do; with everything done, at the start.
                if let first = initialStep ?? status?.firstIncompleteStep { step = first }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Terminal (the Homebrew installer, or the pinentry command).
            if !isInstalling { Task { await recheck() } }
        }
        .onDisappear { installTask?.cancel() }
        .sheet(isPresented: $isCreatingKey) {
            NewKeySheet { key in
                Task {
                    newKey = key
                    chosenKey = key.fingerprint
                    await recheck()
                }
            }
        }
    }

    // MARK: Frame

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Set Up Pass for macOS").font(.title2.bold())
            HStack(spacing: 6) {
                ForEach(Step.allCases) { item in
                    if item != .tools {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    Button { if !isInstalling { step = item } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: status?.isDone(item) == true ? "checkmark.circle.fill" : "\(item.rawValue + 1).circle")
                                .foregroundStyle(status?.isDone(item) == true ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            Text(item.title)
                                .fontWeight(item == step ? .semibold : .regular)
                                .foregroundStyle(item == step ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstalling)
                    .accessibilityLabel("Step \(item.rawValue + 1), \(item.title)\(status?.isDone(item) == true ? ", done" : "")")
                }
            }
            .font(.callout)
        }
    }

    private var footer: some View {
        HStack {
            if step != .tools {
                Button("Back") { move(-1) }.disabled(isInstalling)
            }
            if isInstalling {
                ProgressView().controlSize(.small)
                Text("Installing…").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Not Now") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isInstalling)
            let done = status?.isDone(step) == true
            Button(done ? "Continue" : "Skip") { move(1) }
                .keyboardShortcut(done ? .defaultAction : nil)
                .disabled(isInstalling)
        }
    }

    private func move(_ offset: Int) {
        problem = nil
        if let next = Step(rawValue: step.rawValue + offset) { step = next }
    }

    // MARK: Step 1: tools

    @ViewBuilder private var toolsStep: some View {
        Text("Pass for macOS uses the same tools as pass in Terminal. Homebrew installs them; it’s the usual way to add command-line tools to a Mac.")
            .fixedSize(horizontal: false, vertical: true)

        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                row(done: status?.homebrew != nil, title: "Homebrew",
                    detail: status?.homebrew.map { "Installed at \(StoreSetupSheet.tilde($0))." } ?? "Not installed.")
                ForEach(SetupAssistant.formulae) { formula in
                    row(done: status?.installed.contains(formula.name) == true, title: formula.name, detail: formula.purpose)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }

        if let status {
            if status.homebrew == nil, !status.missingFormulae.isEmpty {
                homebrewInstaller
            } else if !status.missingFormulae.isEmpty {
                let names = status.missingFormulae.map(\.name)
                Button("Install \(ListFormatter.localizedString(byJoining: names))") { install(status.missingFormulae) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstalling)
                Text("Runs brew install \(names.joined(separator: " ")). It takes a few minutes and needs no password.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Everything’s installed.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }

        if !log.isEmpty { installLog }
    }

    private var homebrewInstaller: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("First install Homebrew. Its installer needs your Mac login password, so it runs in Terminal, where you type it: Pass for macOS never sees it. Come back here when it finishes.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Install Homebrew in Terminal…", action: openHomebrewInstaller)
                    .buttonStyle(.borderedProminent)
                Button("Check Again") { Task { await recheck() } }
            }
            CommandBox(command: SetupAssistant.homebrewInstallCommand)
            Text("This is the command from brew.sh. If you use MacPorts or GPG Suite instead, install gnupg and pass with those and choose Check Again.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var installLog: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(log.enumerated()), id: \.offset) { index, line in
                        Text(line).id(index)
                    }
                }
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .frame(height: 150)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .onChange(of: log.count) { proxy.scrollTo(log.count - 1, anchor: .bottom) }
        }
    }

    private func install(_ formulae: [SetupAssistant.Formula]) {
        problem = nil
        log = []
        isInstalling = true
        let configuration = model.configuration
        installTask = Task {
            defer { isInstalling = false }
            let lines = LineSink()
            let drain = Task { @MainActor in
                for await line in lines.stream {
                    log.append(line)
                    if log.count > 1000 { log.removeFirst(log.count - 1000) }
                }
            }
            do {
                try await SetupAssistant.install(formulae, configuration: configuration) { lines.send($0) }
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
            lines.finish()
            await drain.value
            await recheck()
        }
    }

    private func openHomebrewInstaller() {
        problem = nil
        do {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("PassForMacOS-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let script = folder.appendingPathComponent("Install Homebrew.command")
            try SetupAssistant.homebrewTerminalScript().write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
                ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            problem = "Couldn’t open Terminal: \(error.localizedDescription) Copy the command below into Terminal instead."
        }
    }

    // MARK: Step 2: passphrase prompt

    @ViewBuilder private var promptStep: some View {
        Text("Your key has a passphrase. gpg asks for it in a window of its own (pinentry-mac), so Pass for macOS never sees it.")
            .fixedSize(horizontal: false, vertical: true)
        let check = Diagnostics.pinentryCheck(gnupgHome: model.configuration.effectiveGnupgHome)
        if check.status == .ok {
            Label(check.detail, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if status?.installed.contains("pinentry-mac") != true {
            Label("pinentry-mac isn’t installed yet. Go back to install it first.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else {
            Text("gpg needs to be told to use it, in ~/.gnupg/gpg-agent.conf. Pass for macOS doesn’t change your gpg settings itself: copy this command, run it in Terminal, then choose Check Again.")
                .fixedSize(horizontal: false, vertical: true)
            if let fix = check.fixCommand { CommandBox(command: fix) }
            HStack {
                Button("Open Terminal") {
                    if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                Button("Check Again") { Task { await recheck() } }
            }
        }
    }

    // MARK: Step 3: key

    @ViewBuilder private var keyStep: some View {
        Text("Entries are encrypted for a GnuPG key. Its public half can be shared; the secret half, protected by your passphrase, is what decrypts.")
            .fixedSize(horizontal: false, vertical: true)
        if model.configuration.tools.gpg == nil {
            Label("GnuPG isn’t installed yet. Go back to install it first.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else if let keys {
            if keys.isEmpty {
                Text("You don’t have a key yet. Create one now, or if you already have one on another Mac, import it in Terminal (gpg --import) and choose Check Again.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Create a Key…") { isCreatingKey = true }.buttonStyle(.borderedProminent)
                    Button("Check Again") { Task { await recheck() } }
                }
            } else {
                Picker("Encrypt the new store for", selection: Binding(get: { chosenKey ?? keys[0].fingerprint }, set: { chosenKey = $0 })) {
                    ForEach(keys) { key in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(key.name)
                            Text(key.shortID).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .tag(key.fingerprint)
                    }
                }
                .pickerStyle(.radioGroup)
                Button("Create a New Key…") { isCreatingKey = true }
            }
            if let newKey {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Created a key for \(newKey.userID).", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Back up your secret key somewhere safe (gpg --export-secret-keys --armor \(newKey.fingerprint)): without it, nobody can read the store.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } else {
            ProgressView()
        }
    }

    // MARK: Checking

    private func recheck() async {
        await model.reloadTools()
        let found = await StoreSetup.secretKeys(configuration: model.configuration)
        keys = found
        if chosenKey == nil || !found.contains(where: { $0.fingerprint == chosenKey }) { chosenKey = found.first?.fingerprint }
        status = SetupAssistant.status(configuration: model.configuration, hasSecretKey: !found.isEmpty)
    }

    private func row(done: Bool, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "Not done")
    }
}

/// A shell command with a Copy button. Not a secret, so it's copied without auto-clear.
struct CommandBox: View {
    let command: String

    var body: some View {
        HStack(alignment: .top) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        }
    }
}

/// Hands brew's output lines from its reading thread to the main actor, in order.
private final class LineSink: Sendable {
    let stream: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    init() { (stream, continuation) = AsyncStream.makeStream(of: String.self) }
    func send(_ line: String) { continuation.yield(line) }
    func finish() { continuation.finish() }
}
