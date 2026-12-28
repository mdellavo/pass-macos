import Foundation
import Testing
@testable import PassCore

@Suite struct SetupAssistantTests {
    /// A throwaway folder with stand-in tools, a GNUPGHOME and a store location. Never the real ones.
    struct Sandbox {
        let root: URL
        var bin: URL { root.appendingPathComponent("bin") }
        var gnupg: URL { root.appendingPathComponent("gnupg") }
        var store: URL { root.appendingPathComponent("store") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("setup-assistant-\(UUID().uuidString)")
            for folder in [bin, gnupg] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        func tool(_ name: String, _ body: String = "exit 0") throws {
            let path = bin.appendingPathComponent(name).path
            try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }

        var configuration: PassConfiguration {
            PassConfiguration(storeURL: store, tools: ToolPaths(gpg: nil, pass: nil, gpgconf: nil, searchDirectories: [bin.path]),
                              gnupgHome: gnupg)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func nothingInstalledStartsWithTheTools() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: false)
        #expect(status.installed.isEmpty)
        #expect(status.missingFormulae.map(\.name) == ["gnupg", "pass", "pinentry-mac"])
        #expect(!status.promptReady)
        #expect(!status.hasStore)
        #expect(status.firstIncompleteStep == .tools)
    }

    @Test func findsInstalledToolsByCommand() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.tool("gpg")
        try sandbox.tool("pass")
        let status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: false)
        #expect(status.installed == ["gnupg", "pass"])
        #expect(status.missingFormulae.map(\.name) == ["pinentry-mac"])
    }

    @Test func walksThroughTheSteps() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        for name in ["gpg", "pass", "pinentry-mac"] { try sandbox.tool(name) }
        var status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: false)
        #expect(status.firstIncompleteStep == .prompt)

        let pinentry = sandbox.bin.appendingPathComponent("pinentry-mac").path
        try "pinentry-program \(pinentry)\n".write(to: sandbox.gnupg.appendingPathComponent("gpg-agent.conf"),
                                                   atomically: true, encoding: .utf8)
        status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: false)
        #expect(status.promptReady)
        #expect(status.firstIncompleteStep == .key)

        status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: true)
        #expect(status.firstIncompleteStep == .store)

        try FileManager.default.createDirectory(at: sandbox.store, withIntermediateDirectories: true)
        try "ABCDEF0123456789\n".write(to: sandbox.store.appendingPathComponent(".gpg-id"), atomically: true, encoding: .utf8)
        status = SetupAssistant.status(configuration: sandbox.configuration, hasSecretKey: true)
        #expect(status.firstIncompleteStep == nil)
    }

    @Test func installsOnlyWhatIsMissing() {
        let missing = SetupAssistant.formulae.filter { $0.name != "pass" }
        #expect(SetupAssistant.installArguments(missing) == ["install", "--formula", "gnupg", "pinentry-mac"])
    }

    @Test func brewRunsWithoutPrompts() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let env = SetupAssistant.brewEnvironment(sandbox.configuration)
        #expect(env["NONINTERACTIVE"] == "1")
        #expect(env["PATH"]?.hasPrefix(sandbox.bin.path) == true)
    }

    @Test func homebrewScriptRunsTheOfficialInstaller() {
        let script = SetupAssistant.homebrewTerminalScript()
        #expect(script.hasPrefix("#!/bin/bash\n"))
        #expect(script.contains(SetupAssistant.homebrewInstallCommand))
        #expect(SetupAssistant.homebrewInstallCommand.contains("https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"))
    }

    @Test func splitsOutputIntoLines() {
        var buffer = Data("==> Fetching gnupg\n#####   50%\r#### 100%\r\n\nunfinished".utf8)
        let lines = StreamingProcess.takeLines(&buffer)
        #expect(lines == ["==> Fetching gnupg", "#####   50%", "#### 100%"])
        #expect(String(decoding: buffer, as: UTF8.self) == "unfinished")
    }

    @Test func streamsOutputAndStatus() async throws {
        let collected = Collected()
        let status = try await StreamingProcess.run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo one; echo two >&2; printf three; exit 3"],
            environment: [:]) { collected.add($0) }
        #expect(status == 3)
        #expect(collected.lines == ["one", "two", "three"])
    }

    @Test func cancellingStopsTheProcess() async throws {
        let task = Task {
            try await StreamingProcess.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:]) { _ in }
        }
        try await Task.sleep(for: .milliseconds(200))
        let start = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func add(_ line: String) { lock.withLock { storage.append(line) } }
        var lines: [String] { lock.withLock { storage } }
    }
}
