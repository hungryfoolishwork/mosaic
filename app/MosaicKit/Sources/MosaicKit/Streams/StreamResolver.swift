import Foundation

/// Why a stream couldn't be found.
enum StreamError: LocalizedError, Equatable {
    case toolNotFound
    case toolFailed(String)
    case needsMac
    case noManifest
    case rateLimited
    case notLive
    case pageUnreadable(String)

    var errorDescription: String? {
        switch self {
        case .toolNotFound: "yt-dlp isn’t installed (brew install yt-dlp)"
        case .toolFailed(let message): message.isEmpty ? "yt-dlp failed" : message
        case .needsMac: "YouTube streams play on a Mac, where yt-dlp runs"
        case .noManifest: "No stream to play (channel offline?)"
        case .rateLimited: "Too many requests; backing off"
        case .notLive: "Not live right now"
        case .pageUnreadable(let message): message
        }
    }
}

/// Finds the address of what a channel is streaming now: its HLS master playlist, which the system's player
/// plays as it is, choosing the picture and sound itself. YouTube's is found with `yt-dlp`. Rumble's and
/// Kick's are read straight from the site.
enum StreamResolver {

    static func resolve(_ config: StreamConfig) async throws -> URL {
        switch config.site {
        case .youtube:
            #if os(macOS)
            let output = try await run(["-j", "--no-warnings", config.liveURL.absoluteString])
            guard output.status == 0 else { throw error(fromToolErrors: output.errors) }
            return try manifestURL(fromInfoJSON: output.data)
            #else
            // yt-dlp runs as a program of its own, which only the Mac allows.
            throw StreamError.needsMac
            #endif
        case .rumble:
            return try rumbleManifestURL(inPage: try await fetch(config.liveURL, from: "Rumble"))
        case .kick:
            return try kickManifestURL(inRecord: try await fetch(config.liveURL, from: "Kick", accepting: "application/json"))
        }
    }

    // MARK: YouTube

    private static let searchPaths = [
        "/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin",
    ]

    /// Where yt-dlp is installed, if it is.
    static var tool: String? {
        searchPaths.map { $0 + "/yt-dlp" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The first HLS playlist in what yt-dlp says about a video. For a live stream that is the master
    /// playlist, which holds every size of picture.
    static func manifestURL(fromInfoJSON data: Data) throws -> URL {
        guard let info = try? JSONDecoder().decode(ToolInfo.self, from: data) else { throw StreamError.noManifest }
        for format in info.formats ?? [] where format.protocol?.hasPrefix("m3u8") == true {
            if let url = format.manifestUrl.flatMap(URL.init(string:)) {
                return url
            }
        }
        throw StreamError.noManifest
    }

    /// What went wrong, from what yt-dlp wrote as it failed.
    static func error(fromToolErrors data: Data) -> StreamError {
        let text = String(decoding: data, as: UTF8.self)
        if text.contains("HTTP Error 429") { return .rateLimited }
        let last = text.split(separator: "\n").last.map(String.init) ?? ""
        return .toolFailed(message(fromErrorLine: last))
    }

    /// The readable part of a line yt-dlp wrote as it failed. It arrives as
    /// `ERROR: [youtube:tab] @NASA: The channel is not currently live`, and the pane already says which
    /// channel it is.
    static func message(fromErrorLine line: String) -> String {
        var message = line.replacingOccurrences(of: "ERROR: ", with: "")
        if message.hasPrefix("["), let close = message.range(of: "] ") {
            message = String(message[close.upperBound...])
            if let colon = message.range(of: ": "), !message[..<colon.lowerBound].contains(" ") {
                message = String(message[colon.upperBound...])
            }
        }
        return message
    }

    private struct ToolInfo: Decodable {
        var formats: [Format]?

        struct Format: Decodable {
            var `protocol`: String?
            var manifestUrl: String?

            private enum CodingKeys: String, CodingKey {
                case `protocol`
                case manifestUrl = "manifest_url"
            }
        }
    }

    #if os(macOS)
    /// Runs yt-dlp and waits for it. Cancelling the task stops the tool.
    private static func run(_ arguments: [String]) async throws -> ToolRun.Output {
        guard let tool else { throw StreamError.toolNotFound }
        let run = ToolRun(tool: tool, arguments: arguments, searchPaths: searchPaths)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Waiting on the tool holds up a thread, so it is one the system can spare.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run.run() })
                }
            }
        } onCancel: {
            run.cancel()
        }
    }
    #endif

    // MARK: Rumble

    /// The playlist of the stream that is live, from a Rumble channel's livestreams page.
    ///
    /// The page (`rumble.com/c/<name>/livestreams`) holds its newest streams as JSON inside
    /// `<rum-videos-grid>`. Each says whether it is live and carries its playlist, so one request is enough.
    /// yt-dlp reads every page of the channel's archive first, which trips Rumble's rate limit.
    static func rumbleManifestURL(inPage data: Data) throws -> URL {
        let page = String(decoding: data, as: UTF8.self)
        guard
            let grid = page.range(of: "<rum-videos-grid"),
            let open = page.range(of: "<script type=\"application/json\">", range: grid.upperBound..<page.endIndex),
            let close = page.range(of: "</script>", range: open.upperBound..<page.endIndex),
            let videos = try? snakeCaseDecoder.decode(RumbleGrid.self, from: Data(page[open.upperBound..<close.lowerBound].utf8))
        else {
            throw StreamError.pageUnreadable("Couldn’t read the Rumble channel page")
        }
        guard let live = videos.items.first(where: \.isLive) else { throw StreamError.notLive }
        let variants = live.videos ?? []
        guard
            let manifest = variants.first(where: { $0.type == "hls" }) ?? variants.first(where: { $0.url.contains(".m3u8") }),
            let url = URL(string: manifest.url, relativeTo: URL(string: "https://rumble.com"))
        else {
            throw StreamError.noManifest
        }
        return url.absoluteURL
    }

    private struct RumbleGrid: Decodable {
        var items: [Item]

        struct Item: Decodable {
            var live: Bool?
            /// 2 while the stream is on air.
            var livestreamStatus: Int?
            var videos: [Variant]?

            var isLive: Bool { live == true || livestreamStatus == 2 }
        }

        struct Variant: Decodable {
            var url: String
            var type: String?
        }
    }

    // MARK: Kick

    /// The playlist of a Kick channel's stream, from the channel's record.
    ///
    /// In the record (`kick.com/api/v2/channels/<name>`) `livestream` is null, or its `is_live` false, while
    /// the channel is offline, and `playback_url` is the playlist. The address carries a token that expires
    /// after a few minutes, but it is only checked as playing starts. A stream that stops playing is found
    /// again and gets a fresh one.
    static func kickManifestURL(inRecord data: Data) throws -> URL {
        guard let record = try? snakeCaseDecoder.decode(KickRecord.self, from: data) else {
            throw StreamError.pageUnreadable("Couldn’t read Kick’s reply")
        }
        guard record.livestream?.isLive == true else { throw StreamError.notLive }
        guard let url = record.playbackUrl.flatMap(URL.init(string:)) else { throw StreamError.noManifest }
        return url
    }

    private struct KickRecord: Decodable {
        var playbackUrl: String?
        var livestream: Livestream?

        struct Livestream: Decodable {
            var isLive: Bool?
        }
    }

    // MARK: Fetching

    private static var snakeCaseDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// Asks a site for a page the way a browser would. The sites turn away anything that doesn't look like one.
    private static func fetch(_ url: URL, from site: String, accepting type: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if let type {
            request.setValue(type, forHTTPHeaderField: "Accept")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 429: throw StreamError.rateLimited
        case 404: throw StreamError.pageUnreadable("No such \(site) channel")
        case 403: throw StreamError.pageUnreadable("\(site) blocked the request")
        case let code: throw StreamError.pageUnreadable("\(site) returned HTTP \(code)")
        }
    }
}

#if os(macOS)
/// One run of a command line tool, and what it wrote.
///
/// The process and its pipes are only touched from `run`, on the thread that waits for the tool, apart from
/// `cancel`, which the system allows from any thread.
private final class ToolRun: @unchecked Sendable {

    struct Output: Sendable {
        var data: Data
        var errors: Data
        var status: Int32
    }

    private let process = Process()
    private let output = Pipe()
    private let errors = Pipe()
    private var errorData = Data()

    init(tool: String, arguments: [String], searchPaths: [String]) {
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        // An app opened from the Finder has a short PATH. The tool looks along it for helpers of its own.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (searchPaths + [environment["PATH"] ?? ""]).joined(separator: ":")
        process.environment = environment
        process.standardOutput = output
        process.standardError = errors
    }

    /// Runs the tool and returns once it has exited.
    func run() throws -> Output {
        try process.run()
        // Errors are read on the side. Left unread, a long one would fill its pipe and stall the tool.
        let reading = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: reading) {
            self.errorData = self.errors.fileHandleForReading.readDataToEndOfFile()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        return Output(data: data, errors: errorData, status: process.terminationStatus)
    }

    func cancel() {
        if process.isRunning {
            process.terminate()
        }
    }
}
#endif
