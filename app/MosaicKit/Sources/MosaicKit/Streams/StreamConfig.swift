import Foundation

/// Where a stream package's feed comes from, as its `config.json` says:
///
///     { "kind": "youtube", "id": "NASA", "name": "NASA" }
///
/// `kind` is the site. `id` is the channel there: on YouTube an @handle, with or without the @, or a `UC…`
/// channel ID; on Rumble the part after `rumble.com/c/`; on Kick the part after `kick.com/`. `name` is what
/// the pane's title calls the stream.
struct StreamConfig: Hashable, Sendable {

    enum Site: String, CaseIterable, Sendable {
        case youtube, rumble, kick

        /// How long to wait before the first retry. Rumble rate-limits hard, so it gets more room.
        var retryDelay: TimeInterval {
            switch self {
            case .youtube: 30
            case .rumble: 90
            case .kick: 60
            }
        }
    }

    var site: Site
    var channel: String
    var name: String?

    /// Where the resolver starts. On YouTube this page leads straight to whatever the channel is streaming
    /// now. Rumble has no such page, so this is the channel's list of livestreams, and the resolver picks out
    /// the one that is live. On Kick it is the channel's record, which says whether it is live and where the
    /// stream is.
    var liveURL: URL {
        switch site {
        case .youtube where Self.isChannelID(channel):
            URL(string: "https://www.youtube.com/channel/\(channel)/live")!
        case .youtube:
            URL(string: "https://www.youtube.com/@\(channel)/live")!
        case .rumble:
            URL(string: "https://rumble.com/c/\(channel)/livestreams")!
        case .kick:
            URL(string: "https://kick.com/api/v2/channels/\(channel)")!
        }
    }

    /// A YouTube channel ID is "UC" and 22 more characters. Anything else is taken for a handle, which can
    /// start with "UC" too.
    private static func isChannelID(_ channel: String) -> Bool {
        channel.hasPrefix("UC") && channel.count == 24
    }
}

extension StreamConfig {

    /// Why a package's config can't be played. Each says what to put right, since a config is written by hand.
    enum Problem: Error, Hashable, Sendable {
        case missing
        case unreadable
        case unknownSite(String?)
        case badChannel

        var reason: String {
            switch self {
            case .missing:
                "This package has no \(PackageConfig.fileName)."
            case .unreadable:
                "Its \(PackageConfig.fileName) isn’t valid JSON."
            case .unknownSite(let kind?):
                "Its \(PackageConfig.fileName) names the site “\(kind)”. Mosaic plays \(Self.sites)."
            case .unknownSite(nil):
                "Its \(PackageConfig.fileName) has no “kind”. Mosaic plays \(Self.sites)."
            case .badChannel:
                "Its \(PackageConfig.fileName) needs an “id”: the channel’s name on the site, without spaces or slashes."
            }
        }

        private static var sites: String {
            Site.allCases.map(\.rawValue).formatted(.list(type: .or))
        }
    }

    /// Reads the config from a `config.json`'s bytes.
    init(data: Data) throws(Problem) {
        guard let written = try? JSONDecoder().decode(Written.self, from: data) else { throw .unreadable }
        guard let site = written.kind.flatMap({ Site(rawValue: $0.lowercased()) }) else {
            throw .unknownSite(written.kind)
        }
        var channel = (written.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Handles are often written as they are said, with the @.
        if site == .youtube, channel.hasPrefix("@") {
            channel.removeFirst()
        }
        // The channel goes into an address, so nothing that would lead the address elsewhere is let through.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !channel.isEmpty, channel.unicodeScalars.allSatisfy(allowed.contains) else { throw .badChannel }
        // Kick names are lowercase in its records.
        if site == .kick {
            channel = channel.lowercased()
        }
        let name = written.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(site: site, channel: channel, name: name?.isEmpty == false ? name : nil)
    }

    /// Reads a stream package's config off the main thread.
    @concurrent
    static func load(_ package: URL) async -> Result<StreamConfig, Problem> {
        guard let data = PackageConfig.data(in: package) else { return .failure(.missing) }
        do throws(Problem) {
            return .success(try StreamConfig(data: data))
        } catch {
            return .failure(error)
        }
    }

    /// The config as it is written. Everything is optional so each thing left out can be named.
    private struct Written: Decodable {
        var kind: String?
        var id: String?
        var name: String?
    }
}
