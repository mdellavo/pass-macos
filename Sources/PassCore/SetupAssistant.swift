import Foundation

/// What the setup assistant installs and checks, in order: the tools (Homebrew, then GnuPG, pass and
/// pinentry-mac), the passphrase prompt, a secret key, then a store.
///
/// The app runs `brew install` itself (it needs no administrator rights). The Homebrew installer
/// needs the login password, so it runs in Terminal where the user types it; the app never sees it.
/// Config files (gpg-agent.conf) are never edited: the assistant shows the command to copy.
public enum SetupAssistant {
    public enum Step: Int, CaseIterable, Identifiable, Sendable, Comparable {
        case tools, prompt, key, store
        public var id: Self { self }
        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .tools: "Install the Tools"
            case .prompt: "Passphrase Prompt"
            case .key: "Your Key"
            case .store: "Password Store"
            }
        }
    }

    /// A Homebrew formula the app needs, and the command that shows it is installed.
    public struct Formula: Identifiable, Sendable, Equatable {
        public let name: String
        public let command: String
        public let purpose: String
        public var id: String { name }
    }

    public static let formulae = [
        Formula(name: "gnupg", command: "gpg", purpose: "Encrypts and decrypts your entries."),
        Formula(name: "pass", command: "pass", purpose: "The password store itself."),
        Formula(name: "pinentry-mac", command: "pinentry-mac", purpose: "Asks for your key’s passphrase in a window."),
    ]

    /// What is in place so far.
    public struct Status: Sendable, Equatable {
        public var homebrew: URL?
        /// Formulae whose command was found.
        public var installed: Set<String>
        public var promptReady: Bool
        public var hasSecretKey: Bool
        public var hasStore: Bool

        public init(homebrew: URL?, installed: Set<String>, promptReady: Bool, hasSecretKey: Bool, hasStore: Bool) {
            self.homebrew = homebrew
            self.installed = installed
            self.promptReady = promptReady
            self.hasSecretKey = hasSecretKey
            self.hasStore = hasStore
        }

        public var missingFormulae: [Formula] { formulae.filter { !installed.contains($0.name) } }

        public func isDone(_ step: Step) -> Bool {
            switch step {
            case .tools: missingFormulae.isEmpty
            case .prompt: promptReady
            case .key: hasSecretKey
            case .store: hasStore
            }
        }

        /// Where the assistant opens: the first step not done yet.
        public var firstIncompleteStep: Step? { Step.allCases.first { !isDone($0) } }
    }

    public static func status(configuration: PassConfiguration, hasSecretKey: Bool,
                              fileManager: FileManager = .default) -> Status {
        let directories = configuration.tools.searchDirectories
        func found(_ command: String) -> Bool {
            directories.contains { fileManager.isExecutableFile(atPath: ($0 as NSString).appendingPathComponent(command)) }
        }
        let store = configuration.storeURL
        return Status(
            homebrew: homebrew(fileManager: fileManager),
            installed: Set(formulae.filter { found($0.command) }.map(\.name)),
            promptReady: Diagnostics.pinentryCheck(gnupgHome: configuration.effectiveGnupgHome).status == .ok,
            hasSecretKey: hasSecretKey,
            hasStore: StorePaths.recipients(forFolder: "", in: store) != nil
        )
    }

    // MARK: Homebrew

    /// Apple silicon, then Intel.
    public static let homebrewLocations = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    public static func homebrew(fileManager: FileManager = .default) -> URL? {
        homebrewLocations.first { fileManager.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Homebrew's own installer, from brew.sh.
    public static let homebrewInstallCommand =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    /// A Terminal script (`.command` file) that runs the Homebrew installer, so the user types their
    /// password into Terminal and sees everything it does.
    public static func homebrewTerminalScript() -> String {
        """
        #!/bin/bash
        clear
        echo "Installing Homebrew for Pass for macOS."
        echo "Homebrew's installer asks for your Mac login password: type it here, in Terminal."
        echo
        \(homebrewInstallCommand)
        status=$?
        echo
        if [ $status -eq 0 ]; then
          echo "Homebrew is installed. Go back to Pass for macOS to continue; you can close this window."
        else
          echo "The Homebrew installer stopped (status $status). See https://brew.sh for help."
        fi

        """
    }

    public static func installArguments(_ formulae: [Formula]) -> [String] {
        ["install", "--formula"] + formulae.map(\.name)
    }

    /// The environment for brew: no prompts, no hints, and the app's usual `PATH`.
    public static func brewEnvironment(_ configuration: PassConfiguration) -> [String: String] {
        var env = configuration.processEnvironment()
        env["NONINTERACTIVE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        return env
    }

    public enum InstallError: Error, LocalizedError, Equatable {
        case noHomebrew
        case failed(status: Int32)

        public var errorDescription: String? {
            switch self {
            case .noHomebrew: "Homebrew isn’t installed."
            case .failed(let status): "brew install stopped (status \(status)). Its output above says why."
            }
        }
    }

    /// Runs `brew install` for the formulae, sending each line of output to `onOutput` as it comes.
    /// Cancelling the task stops brew.
    public static func install(_ formulae: [Formula], configuration: PassConfiguration,
                               onOutput: @escaping @Sendable (String) -> Void) async throws {
        guard let brew = homebrew() else { throw InstallError.noHomebrew }
        let status = try await StreamingProcess.run(brew, arguments: installArguments(formulae),
                                                    environment: brewEnvironment(configuration), onLine: onOutput)
        if status != 0 { throw InstallError.failed(status: status) }
    }
}

/// Runs a process and reports its output (stdout and stderr together) line by line. For tools whose
/// output is never secret, such as brew.
public enum StreamingProcess {
    public static func run(_ executable: URL, arguments: [String], environment: [String: String],
                           onLine: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        let job = StreamingJob(executable: executable, arguments: arguments, environment: environment, onLine: onLine)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try job.runBlocking() })
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    /// Splits `buffer` at newlines (and carriage returns, which progress bars use), keeping the
    /// unfinished last line in `buffer`.
    static func takeLines(_ buffer: inout Data) -> [String] {
        var lines: [String] = []
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = String(decoding: buffer[buffer.startIndex..<index], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...index)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
        }
        return lines
    }
}

private final class StreamingJob: @unchecked Sendable {
    private let process = Process()
    private let onLine: @Sendable (String) -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(executable: URL, arguments: [String], environment: [String: String], onLine: @escaping @Sendable (String) -> Void) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        self.onLine = onLine
    }

    func runBlocking() throws -> Int32 {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
        }
        // The pipe's write end must close in this process too, or reading never ends.
        try? pipe.fileHandleForWriting.close()
        let reader = pipe.fileHandleForReading
        var buffer = Data()
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            StreamingProcess.takeLines(&buffer).forEach(onLine)
        }
        let rest = String(decoding: buffer, as: UTF8.self)
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onLine(rest) }
        process.waitUntilExit()
        if lock.withLock({ cancelled }) { throw CancellationError() }
        return process.terminationStatus
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }
}
