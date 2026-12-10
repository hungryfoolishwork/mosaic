import Foundation
import MosaicCore
import MosaicProtocol
import PaneKit
import Testing

@testable import MosaicKit

@Suite struct PackageTests {

    private static let config = #"{ "kind": "youtube", "id": "mtsituation", "name": "MTS" }"#

    @Test func aFolderWithOneOfMosaicsExtensionsIsThatKindOfPackage() {
        #expect(FileType(name: "mts.stream", isDirectory: true) == .stream)
        #expect(FileType(name: "MTS.STREAM", isDirectory: true) == .stream)
        #expect(FileType.claimsFolder(named: "mts.stream"))
        #expect(FileType.stream.isOwnPackage)
        // A package the system knows isn't one of Mosaic's, and neither is a folder named like a file.
        #expect(!FileType.claimsFolder(named: "Mosaic.app"))
        #expect(!FileType.claimsFolder(named: "Notes.md"))
        #expect(!FileType.package.isOwnPackage)
    }

    @Test func aFolderListsMosaicsPackagesAsFilesAmongTheFiles() throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Archive")
        try scratch.write(Self.config, to: "mts.stream/config.json")
        try scratch.write("Hello", to: "a.txt")

        let entries = try FileEntry.list(in: "", root: scratch.url)
        #expect(entries.map(\.name) == ["Archive", "a.txt", "mts.stream"])
        let stream = try #require(entries.last)
        #expect(stream.kind == .package)
        #expect(stream.route == .file("mts.stream"))
        #expect(stream.type == .stream)
    }

    @Test func aPackageGoesByTheNameInItsConfig() throws {
        let scratch = try Scratch()
        try scratch.write(Self.config, to: "mts.stream/config.json")
        try scratch.write(#"{ "kind": "youtube", "id": "BBCNews", "name": "  " }"#, to: "bbc.stream/config.json")
        try scratch.write("not json", to: "broken.stream/config.json")
        try scratch.makeFolder("empty.stream")

        func info(_ name: String) -> FileInfo? { FileInfo.inspect(scratch.url.appending(path: name)) }
        #expect(info("mts.stream") == FileInfo(type: .stream, isText: false, title: "MTS"))
        // Without a name of its own, a package goes by its file name.
        #expect(info("bbc.stream") == FileInfo(type: .stream, isText: false))
        #expect(info("broken.stream") == FileInfo(type: .stream, isText: false))
        #expect(info("empty.stream") == FileInfo(type: .stream, isText: false))
    }

    @MainActor
    @Test func aStreamPackageIsShownByTheStreamViewerAndNothingElse() {
        let info = FileInfo(type: .stream, isText: false, title: "MTS")
        #expect(FileViewers.viewers(for: info).map(\.id) == ["stream"])
        #expect(FileViewers.viewers(for: info).first?.paneStyle.colorScheme == .dark)
        // Other viewers leave the pane as it is.
        let markdown = FileViewers.viewers(for: FileInfo(type: .markdown, isText: true)).first
        #expect(markdown?.paneStyle.colorScheme == nil)
    }

    @MainActor
    @Test func aPackageCanBeOpenedAsTheFolderItIs() async throws {
        let scratch = try Scratch()
        try scratch.write(Self.config, to: "subs/mts.stream/config.json")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)

        state.panes.open(.file("subs/mts.stream"))
        await files.inspect("subs/mts.stream")
        let file = try #require(state.focusedFile)
        #expect(file.viewer.id == "stream")
        #expect(state.fileCommands(for: file).map(\.title) == ["Listen to Stream", "Reload Streams", "Show Package Contents"])

        try #require(state.fileCommands(for: file).last).action()
        #expect(state.panes.focusedPane?.route == .folder("subs/mts.stream"))
    }
}

@Suite struct StreamConfigTests {

    private func config(_ json: String) throws(StreamConfig.Problem) -> StreamConfig {
        try StreamConfig(data: Data(json.utf8))
    }

    @Test func readsTheSiteTheChannelAndTheName() throws {
        let youtube = try config(#"{ "kind": "youtube", "id": "mtsituation", "name": "MTS" }"#)
        #expect(youtube == StreamConfig(site: .youtube, channel: "mtsituation", name: "MTS"))
        #expect(youtube.liveURL.absoluteString == "https://www.youtube.com/@mtsituation/live")

        let rumble = try config(#"{ "kind": "Rumble", "id": "RTNews" }"#)
        #expect(rumble == StreamConfig(site: .rumble, channel: "RTNews", name: nil))
        #expect(rumble.liveURL.absoluteString == "https://rumble.com/c/RTNews/livestreams")

        // Kick's names are lowercase in its records.
        let kick = try config(#"{ "kind": "kick", "id": "SomeOne" }"#)
        #expect(kick.liveURL.absoluteString == "https://kick.com/api/v2/channels/someone")
    }

    @Test func aYouTubeChannelIsAHandleOrAChannelID() throws {
        #expect(try config(#"{ "kind": "youtube", "id": "@NASA" }"#).channel == "NASA")
        let id = "UCLA_DiR1FfKNvjuUpBHmylQ"
        #expect(try config(#"{ "kind": "youtube", "id": "\#(id)" }"#).liveURL.absoluteString
            == "https://www.youtube.com/channel/\(id)/live")
        // A handle can start with the same two letters.
        #expect(try config(#"{ "kind": "youtube", "id": "UCLA" }"#).liveURL.absoluteString
            == "https://www.youtube.com/@UCLA/live")
    }

    @Test func aConfigThatCantBePlayedSaysWhatIsWrong() {
        #expect(throws: StreamConfig.Problem.unreadable) { try config("not json") }
        #expect(throws: StreamConfig.Problem.unknownSite("twitch")) { try config(#"{ "kind": "twitch", "id": "a" }"#) }
        #expect(throws: StreamConfig.Problem.unknownSite(nil)) { try config(#"{ "id": "a" }"#) }
        #expect(throws: StreamConfig.Problem.badChannel) { try config(#"{ "kind": "youtube" }"#) }
        #expect(throws: StreamConfig.Problem.badChannel) { try config(#"{ "kind": "youtube", "id": " " }"#) }
        // A channel is a name, and can't carry the address off somewhere else.
        #expect(throws: StreamConfig.Problem.badChannel) { try config(#"{ "kind": "rumble", "id": "a/../b" }"#) }
        #expect(throws: StreamConfig.Problem.badChannel) { try config(#"{ "kind": "kick", "id": "a?b=c" }"#) }
    }

    @Test func aPackagesConfigIsReadFromDisk() async throws {
        let scratch = try Scratch()
        try scratch.write(#"{ "kind": "youtube", "id": "BBCNews", "name": "BBC" }"#, to: "bbc.stream/config.json")
        try scratch.makeFolder("empty.stream")

        let found = await StreamConfig.load(scratch.url.appending(path: "bbc.stream"))
        #expect(found == .success(StreamConfig(site: .youtube, channel: "BBCNews", name: "BBC")))
        let missing = await StreamConfig.load(scratch.url.appending(path: "empty.stream"))
        #expect(missing == .failure(.missing))
    }
}

@Suite struct StreamResolverTests {

    @Test func theFirstHLSPlaylistInWhatTheToolSaysIsTheStream() throws {
        let info = """
        { "id": "abc", "formats": [
            { "format_id": "sb0", "protocol": "mhtml", "url": "https://example.com/storyboard" },
            { "format_id": "91", "protocol": "m3u8_native", "manifest_url": "https://example.com/master.m3u8" },
            { "format_id": "92", "protocol": "m3u8_native", "manifest_url": "https://example.com/other.m3u8" }
        ] }
        """
        #expect(try StreamResolver.manifestURL(fromInfoJSON: Data(info.utf8)).absoluteString == "https://example.com/master.m3u8")
        #expect(throws: StreamError.noManifest) {
            try StreamResolver.manifestURL(fromInfoJSON: Data(#"{ "formats": [{ "protocol": "https" }] }"#.utf8))
        }
        #expect(throws: StreamError.noManifest) { try StreamResolver.manifestURL(fromInfoJSON: Data()) }
    }

    @Test func aFailureOfTheToolIsSaidInItsOwnWordsWithoutTheParts() {
        let line = "ERROR: [youtube:tab] @NASA: The channel is not currently live"
        #expect(StreamResolver.message(fromErrorLine: line) == "The channel is not currently live")
        #expect(StreamResolver.message(fromErrorLine: "ERROR: Unable to download: timed out") == "Unable to download: timed out")

        let errors = "WARNING: something\n\(line)\n"
        #expect(StreamResolver.error(fromToolErrors: Data(errors.utf8)) == .toolFailed("The channel is not currently live"))
        #expect(StreamResolver.error(fromToolErrors: Data("ERROR: HTTP Error 429: Too Many Requests".utf8)) == .rateLimited)
        #expect(StreamResolver.error(fromToolErrors: Data()).errorDescription == "yt-dlp failed")
    }

    @Test func aRumbleChannelsLiveStreamIsReadFromItsPage() throws {
        func page(_ items: String) -> Data {
            Data("""
            <html><rum-videos-grid class="grid"><script type="application/json">{ "items": [\(items)] }</script></rum-videos-grid></html>
            """.utf8)
        }
        let past = #"{ "live": false, "livestream_status": 1, "videos": [{ "url": "/old.m3u8", "type": "hls" }] }"#
        let live = #"{ "livestream_status": 2, "videos": [{ "url": "https://cdn.example.com/a.mp4", "type": "mp4" }, { "url": "/live/master.m3u8", "type": "hls" }] }"#

        #expect(try StreamResolver.rumbleManifestURL(inPage: page("\(past), \(live)")).absoluteString
            == "https://rumble.com/live/master.m3u8")
        #expect(throws: StreamError.notLive) { try StreamResolver.rumbleManifestURL(inPage: page(past)) }
        #expect(throws: StreamError.noManifest) {
            try StreamResolver.rumbleManifestURL(inPage: page(#"{ "live": true, "videos": [] }"#))
        }
        #expect(throws: StreamError.pageUnreadable("Couldn’t read the Rumble channel page")) {
            try StreamResolver.rumbleManifestURL(inPage: Data("<html></html>".utf8))
        }
    }

    @Test func aKickChannelsStreamIsReadFromItsRecord() throws {
        let live = #"{ "playback_url": "https://example.com/kick.m3u8", "livestream": { "is_live": true } }"#
        #expect(try StreamResolver.kickManifestURL(inRecord: Data(live.utf8)).absoluteString == "https://example.com/kick.m3u8")
        #expect(throws: StreamError.notLive) {
            try StreamResolver.kickManifestURL(inRecord: Data(#"{ "playback_url": "https://example.com/kick.m3u8", "livestream": null }"#.utf8))
        }
        #expect(throws: StreamError.noManifest) {
            try StreamResolver.kickManifestURL(inRecord: Data(#"{ "livestream": { "is_live": true } }"#.utf8))
        }
    }
}

@MainActor
@Suite struct StreamControlsTests {

    @Test func oneStreamHasTheSoundAtATime() {
        let controls = StreamControls()
        let first = UUID(), second = UUID()
        #expect(controls.listeningPane == nil)

        controls.toggleListening(first)
        #expect(controls.listeningPane == first)
        controls.toggleListening(second)
        #expect(controls.listeningPane == second)
        // Asking again mutes it.
        controls.toggleListening(second)
        #expect(controls.listeningPane == nil)
    }
}
