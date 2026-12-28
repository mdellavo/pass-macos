import Foundation

/// One GnuPG installation: Homebrew's, MacPorts', GPG Suite's (`/usr/local/MacGPG2`) or another.
public struct GPGInstall: Identifiable, Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case homebrew, gpgSuite, macPorts, other

        public var name: String {
            switch self {
            case .homebrew: "Homebrew"
            case .gpgSuite: "GPG Suite"
            case .macPorts: "MacPorts"
            case .other: "another install"
            }
        }
    }

    /// The gpg program, with symlinks resolved.
    public let gpg: URL
    public let version: String?
    /// `gpgconf --list-dirs agent-socket`: installs with the same socket share one gpg-agent.
    public let agentSocket: String?
    public var id: String { gpg.path }

    /// The folder the program really lives in: one install, however many links point at it.
    public var directory: URL { gpg.deletingLastPathComponent() }

    public var source: Source { Self.source(of: gpg.path) }

    public var label: String {
        "\(source.name)’s GnuPG" + (version.map { " \($0)" } ?? "") + " (\(Self.tilde(gpg.path)))"
    }

    static func source(of path: String) -> Source {
        if path.contains("/MacGPG2/") { return .gpgSuite }
        if path.hasPrefix("/opt/homebrew/") || path.contains("/Cellar/") || path.contains("/homebrew/") { return .homebrew }
        if path.hasPrefix("/opt/local/") { return .macPorts }
        return .other
    }

    static func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// Finds more than one GnuPG on the Mac. GPG Suite and Homebrew installed together are a common
/// cause of passphrase prompts that never appear: two agents, or one agent from the other version
/// with the other's pinentry. pass also runs `gpg2` whenever one is on the PATH, which can be a
/// different install from the app's gpg. The check only reads: it never changes or removes anything.
public enum GPGInstalls {
    /// Where installs live, besides the app's own search folders.
    public static let knownDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/local/MacGPG2/bin"]

    /// Each install once, in search order.
    public static func find(directories: [String], environment: [String: String]) async -> [GPGInstall] {
        var seen = Set<String>()
        var installs: [GPGInstall] = []
        for directory in directories.uniqued() {
            for name in ["gpg", "gpg2"] {
                let path = (directory as NSString).appendingPathComponent(name)
                guard FileManager.default.isExecutableFile(atPath: path) else { continue }
                let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                guard seen.insert(resolved.deletingLastPathComponent().path).inserted else { continue }
                installs.append(await describe(resolved, environment: environment))
            }
        }
        return installs
    }

    static func describe(_ gpg: URL, environment: [String: String]) async -> GPGInstall {
        let version = (try? await ProcessRunner.run(gpg, arguments: ["--version"], environment: environment))
            .flatMap { parseVersion($0.stdoutText) }
        let gpgconf = gpg.deletingLastPathComponent().appendingPathComponent("gpgconf")
        var socket: String?
        if FileManager.default.isExecutableFile(atPath: gpgconf.path),
           let result = try? await ProcessRunner.run(gpgconf, arguments: ["--list-dirs"], environment: environment) {
            socket = listDir("agent-socket", in: result.stdoutText)
        }
        return GPGInstall(gpg: gpg, version: version, agentSocket: socket)
    }

    /// "gpg (GnuPG) 2.4.5" → "2.4.5".
    static func parseVersion(_ output: String) -> String? {
        guard let first = output.split(whereSeparator: \.isNewline).first,
              let last = first.split(separator: " ").last, last.first?.isNumber == true else { return nil }
        return String(last)
    }

    /// A value from `gpgconf --list-dirs` (`name:value`, `%3a` for colons).
    static func listDir(_ name: String, in output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix(name + ":") {
            return String(line.dropFirst(name.count + 1)).replacingOccurrences(of: "%3a", with: ":")
        }
        return nil
    }

    /// The gpg pass runs with this PATH: `gpg2` if there is one anywhere on it, otherwise `gpg`.
    public static func passGPG(path: String) -> URL? {
        let directories = path.split(separator: ":").map(String.init)
        for name in ["gpg2", "gpg"] {
            for directory in directories {
                let candidate = (directory as NSString).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
                }
            }
        }
        return nil
    }

    /// The running gpg-agent's version, without starting one.
    static func runningAgentVersion(gpgconf: URL?, environment: [String: String]) async -> String? {
        guard let connect = gpgconf?.deletingLastPathComponent().appendingPathComponent("gpg-connect-agent"),
              FileManager.default.isExecutableFile(atPath: connect.path),
              let result = try? await ProcessRunner.run(connect, arguments: ["--no-autostart", "getinfo version", "/bye"],
                                                        environment: environment), result.status == 0 else { return nil }
        for line in result.stdoutText.split(whereSeparator: \.isNewline) where line.hasPrefix("D ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// The setup check line, or `nil` when there's one install and pass uses it too.
    public static func check(configuration: PassConfiguration) async -> DiagnosticCheck? {
        guard let appGPG = configuration.tools.gpg else { return nil }
        let environment = configuration.processEnvironment()
        let installs = await find(directories: configuration.tools.searchDirectories + knownDirectories, environment: environment)
        let passGPG = configuration.tools.pass == nil ? nil : passGPG(path: environment["PATH"] ?? "")
        let agent = await runningAgentVersion(gpgconf: configuration.tools.gpgconf, environment: environment)
        return check(installs: installs, appGPG: appGPG.resolvingSymlinksInPath(), passGPG: passGPG, runningAgent: agent)
    }

    static func check(installs: [GPGInstall], appGPG: URL, passGPG: URL?, runningAgent: String?) -> DiagnosticCheck? {
        let app = installs.first { $0.directory == appGPG.deletingLastPathComponent() }
            ?? GPGInstall(gpg: appGPG, version: nil, agentSocket: nil)
        let pass = passGPG.flatMap { gpg in installs.first { $0.directory == gpg.deletingLastPathComponent() } }
        let passDiffers = pass != nil && pass?.directory != app.directory
        guard installs.count > 1 || passDiffers else { return nil }

        var parts: [String] = []
        parts.append("Found \(installs.map(\.label).joined(separator: " and ")).")
        parts.append("Pass for macOS uses \(app.source.name)’s.")
        if let pass {
            parts.append(passDiffers
                ? "pass uses \(pass.source.name)’s instead (pass prefers gpg2 when one is on the PATH), so the two can behave differently."
                : "pass uses the same one.")
        }
        let sockets = Set(installs.compactMap(\.agentSocket))
        if sockets.count > 1 {
            parts.append("They run separate gpg-agents, so a passphrase entered in one isn’t remembered by the other, and each may use a different pinentry.")
        } else if installs.count > 1 {
            parts.append("They share one gpg-agent, started by whichever ran first: it may be the other version, with its own pinentry.")
        }
        if let runningAgent, let version = app.version, runningAgent != version {
            parts.append("The running gpg-agent is version \(runningAgent), not \(version): it belongs to the other install.")
        }
        parts.append("Keep one: uninstall the other (brew uninstall gnupg, or GPG Suite’s uninstaller), or set Settings ▸ Advanced ▸ Extra folder to the one you keep. Then restart the agent:")
        let gpgconf = app.directory.appendingPathComponent("gpgconf").path
        return DiagnosticCheck(id: "gpg-installs", title: "More than one GnuPG", status: .warning,
                               detail: parts.joined(separator: " "), fixCommand: "\(gpgconf) --kill gpg-agent")
    }
}
