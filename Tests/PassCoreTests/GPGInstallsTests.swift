import Foundation
import Testing
@testable import PassCore

/// Two fake installs laid out like Homebrew's and GPG Suite's, with stand-in gpg and gpgconf.
@Suite struct GPGInstallsTests {
    struct Layout {
        let root: URL
        var brewBin: String { root.appendingPathComponent("homebrew/bin").path }
        var suiteLinks: String { root.appendingPathComponent("local/bin").path }
        var suiteBin: String { root.appendingPathComponent("MacGPG2/bin").path }
    }

    func makeLayout(brewSocket: String, suiteSocket: String) throws -> Layout {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gpg-installs-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        let layout = Layout(root: root)
        let fm = FileManager.default
        func script(_ path: String, _ body: String) throws {
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        let cellar = root.appendingPathComponent("homebrew/Cellar/gnupg/2.5.24/bin").path
        try script(cellar + "/gpg", "echo 'gpg (GnuPG) 2.5.24'")
        try script(cellar + "/gpgconf", "echo 'homedir:/Users/me/.gnupg'; echo 'agent-socket:\(brewSocket)'")
        try fm.createDirectory(atPath: layout.brewBin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: layout.brewBin + "/gpg", withDestinationPath: cellar + "/gpg")

        try script(layout.suiteBin + "/gpg2", "echo 'gpg (GnuPG/MacGPG2) 2.2.41'")
        try script(layout.suiteBin + "/gpgconf", "echo 'agent-socket:\(suiteSocket)'")
        try fm.createDirectory(atPath: layout.suiteLinks, withIntermediateDirectories: true)
        for name in ["gpg", "gpg2"] {
            try fm.createSymbolicLink(atPath: layout.suiteLinks + "/" + name, withDestinationPath: layout.suiteBin + "/gpg2")
        }
        return layout
    }

    @Test func findsEachInstallOnce() async throws {
        let layout = try makeLayout(brewSocket: "/Users/me/.gnupg/S.gpg-agent", suiteSocket: "/Users/me/.gnupg/S.gpg-agent")
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installs = await GPGInstalls.find(directories: [layout.brewBin, layout.suiteLinks, layout.suiteBin, layout.brewBin],
                                              environment: ProcessInfo.processInfo.environment)
        #expect(installs.map(\.source) == [.homebrew, .gpgSuite]) // links and repeats count once
        #expect(installs.map(\.version) == ["2.5.24", "2.2.41"])
        #expect(installs.map(\.agentSocket) == ["/Users/me/.gnupg/S.gpg-agent", "/Users/me/.gnupg/S.gpg-agent"])
        #expect(installs.first?.label.hasPrefix("Homebrew’s GnuPG 2.5.24 (") == true)

        // pass prefers gpg2 anywhere on the PATH over a gpg earlier on it.
        #expect(GPGInstalls.passGPG(path: "\(layout.brewBin):\(layout.suiteLinks)")?.path == layout.suiteBin + "/gpg2")
        #expect(GPGInstalls.passGPG(path: layout.brewBin)?.lastPathComponent == "gpg")
        #expect(GPGInstalls.passGPG(path: "/nonexistent") == nil)
    }

    @Test func explainsWhatDiffers() async throws {
        let layout = try makeLayout(brewSocket: "/Users/me/.gnupg/S.gpg-agent", suiteSocket: "/Users/me/.gnupg/S.other")
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installs = await GPGInstalls.find(directories: [layout.brewBin, layout.suiteLinks],
                                              environment: ProcessInfo.processInfo.environment)
        let brew = installs[0].gpg, suite = installs[1].gpg

        let split = try #require(GPGInstalls.check(installs: installs, appGPG: brew, passGPG: suite, runningAgent: "2.2.41"))
        #expect(split.status == .warning && split.id == "gpg-installs")
        #expect(split.detail.contains("Pass for macOS uses Homebrew’s."))
        #expect(split.detail.contains("pass uses GPG Suite’s instead"))
        #expect(split.detail.contains("separate gpg-agents"))
        #expect(split.detail.contains("The running gpg-agent is version 2.2.41, not 2.5.24"))
        #expect(split.fixCommand == brew.deletingLastPathComponent().path + "/gpgconf --kill gpg-agent")

        let shared = try #require(GPGInstalls.check(installs: [installs[0], GPGInstall(gpg: suite, version: "2.2.41",
                                                     agentSocket: installs[0].agentSocket)], appGPG: brew, passGPG: brew, runningAgent: "2.5.24"))
        #expect(shared.detail.contains("pass uses the same one.") && shared.detail.contains("share one gpg-agent"))
        #expect(!shared.detail.contains("running gpg-agent"))

        // One install, used by both: nothing to say.
        #expect(GPGInstalls.check(installs: [installs[0]], appGPG: brew, passGPG: brew, runningAgent: nil) == nil)
        #expect(GPGInstalls.check(installs: [installs[0]], appGPG: brew, passGPG: nil, runningAgent: nil) == nil)
    }

    @Test func readsVersionsAndDirs() {
        #expect(GPGInstalls.parseVersion("gpg (GnuPG) 2.4.5\nlibgcrypt 1.10.3\n") == "2.4.5")
        #expect(GPGInstalls.parseVersion("gpg (GnuPG/MacGPG2) 2.2.41\n") == "2.2.41")
        #expect(GPGInstalls.parseVersion("nonsense") == nil)
        #expect(GPGInstalls.listDir("agent-socket", in: "homedir:/h\nagent-socket:/h/S.gpg-agent\n") == "/h/S.gpg-agent")
        #expect(GPGInstalls.listDir("homedir", in: "homedir:C%3a\\\\gnupg\n") == "C:\\\\gnupg")
        #expect(GPGInstall.source(of: "/usr/local/MacGPG2/bin/gpg2") == .gpgSuite)
        #expect(GPGInstall.source(of: "/usr/local/Cellar/gnupg/2.4.5/bin/gpg") == .homebrew)
        #expect(GPGInstall.source(of: "/opt/local/bin/gpg") == .macPorts)
        #expect(GPGInstall.source(of: "/usr/bin/gpg") == .other)
    }

    /// On this Mac, with the test sandbox's tools: the check runs, and stays quiet unless there
    /// really is a second install.
    @Test func runsAgainstThisMac() async {
        let tools = ToolLocator.locate()
        guard tools.gpg != nil else { return }
        let config = PassConfiguration(storeURL: FileManager.default.temporaryDirectory, tools: tools)
        let installs = await GPGInstalls.find(directories: tools.searchDirectories + GPGInstalls.knownDirectories,
                                              environment: config.processEnvironment())
        let check = await GPGInstalls.check(configuration: config)
        #expect(installs.count > 1 ? check != nil : true)
    }
}
