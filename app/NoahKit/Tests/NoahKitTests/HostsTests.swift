import Foundation
import NoahCore
import NoahProtocol
import PaneKit
import Testing

@testable import NoahKit

/// The Macs a test's phone can reach: hosts in this process, each dialed through a pipe as a device from
/// elsewhere is, and paired with by the code "good".
final class Macs: @unchecked Sendable {
    let mirrors: URL
    private let lock = NSLock()
    private var hosts: [String: (host: WorkspaceHost, name: String)] = [:]
    private var unreachable: Set<String> = []
    private var transports: [String: [any Transport]] = [:]

    init(mirrors: URL) {
        self.mirrors = mirrors
    }

    func add(_ id: String, _ host: WorkspaceHost, name: String) {
        lock.withLock { hosts[id] = (host, name) }
    }

    /// Whether a Mac answers. One that stops answering drops the connections it has.
    func set(_ id: String, reachable: Bool) async {
        let open = lock.withLock {
            if reachable { unreachable.remove(id) } else { unreachable.insert(id) }
            return reachable ? [] : transports.removeValue(forKey: id) ?? []
        }
        for transport in open { await transport.close() }
    }

    var remote: RemoteHosts {
        RemoteHosts(mirrors: mirrors) { id in
            try self.lock.withLock {
                guard let host = self.hosts[id]?.host, !self.unreachable.contains(id) else { throw SessionError.detached }
                let (client, server) = PipeTransport.pair()
                self.transports[id, default: []].append(server)
                Task { await HostConnection.serve(server, host: host, role: .guest) }
                return client
            }
        } pair: { code, _ in
            self.lock.withLock { code.secret == "good" ? self.hosts[code.hostID]?.name : nil }
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PairedHostTests {

    /// Two Macs, each with a folder open, and nothing paired with them yet.
    struct World {
        let macs: Macs
        let studio: WorkspaceHost
        let laptop: WorkspaceHost
        let studioFolder: Scratch
        let studioWorkspace: WorkspaceInfo
        let laptopWorkspace: WorkspaceInfo
        let scratch: Scratch

        init() async throws {
            scratch = try Scratch()
            studioFolder = try Scratch()
            try studioFolder.write("# From the studio", to: "a.md")
            let laptopFolder = try Scratch()
            try laptopFolder.write("laptop", to: "b.txt")
            studio = WorkspaceHost(name: "Studio")
            laptop = WorkspaceHost(name: "Laptop")
            studioWorkspace = try await studio.open(studioFolder.url)
            laptopWorkspace = try await laptop.open(laptopFolder.url)
            macs = Macs(mirrors: scratch.url.appending(path: "Mirrors", directoryHint: .isDirectory))
            macs.add("studio1", studio, name: "Studio")
            macs.add("laptop2", laptop, name: "Laptop")
        }

        func code(_ id: String, secret: String = "good") -> PairingCode {
            PairingCode(hostID: id, hostName: "A Mac", secret: secret)
        }
    }

    private func routes(of workspace: String, in state: AppState) -> [Route?]? {
        state.panes.workspaces.first { $0.id == workspace }?.tabs.first?.panes.map(\.route)
    }

    @Test func aPairedMacsWorkspacesAreListedWithThisDevicesOwn() async throws {
        let world = try await World()
        let own = try Scratch()
        let phone = AppState(defaults: nil, remote: world.macs.remote)
        let ownID = try #require(await phone.openWorkspace(at: own.url))

        // A code the Mac doesn't take pairs with nothing.
        await #expect(throws: PairingError.self) { try await phone.pair(world.code("studio1", secret: "used")) }
        #expect(phone.hosts.isEmpty)

        // The Mac says what it is called. What the link said doesn't count.
        #expect(try await phone.pair(world.code("studio1")).name == "Studio")
        let studioID = world.studioWorkspace.id
        #expect(await eventually { phone.isAvailable(studioID) })
        #expect(phone.workspace?.id == ownID, "The phone stays where it was")

        // Its files are read from copies kept on this device.
        let files = try #require(phone.workspaces[studioID])
        #expect(!files.isLocal)
        #expect(await files.inspect("a.md") == FileInfo(type: .markdown, isText: true))
        let copy = try #require(files.url(for: "a.md"))
        #expect(copy.path(percentEncoded: false).hasPrefix(world.macs.mirrors.appending(path: "studio1").path(percentEncoded: false)))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "# From the studio")

        // A second Mac's workspaces sit beside the first's, and word from one host leaves the other's alone.
        try await phone.pair(world.code("laptop2"))
        let laptopID = world.laptopWorkspace.id
        #expect(await eventually { phone.isAvailable(laptopID) })
        let more = try Scratch()
        let added = try await world.studio.open(more.url)
        #expect(await eventually { phone.workspaces[added.id] != nil })
        #expect(Set(phone.workspaces.keys) == [ownID, studioID, laptopID, added.id])
        try await world.studio.close(added.id)
        #expect(await eventually { phone.workspaces[added.id] == nil })
        #expect(Set(phone.panes.workspaces.map(\.id)) == [ownID, studioID, laptopID])

        // What is arranged on the Mac shows on the phone, and what the phone arranges shows on the Mac.
        let mac = AppState(defaults: nil, home: .shared(world.studio))
        await mac.ready()
        mac.panes.selectWorkspace(studioID)
        mac.panes.open(.file("a.md"))
        #expect(await eventually { self.routes(of: studioID, in: phone) == [.file("a.md")] })
        phone.panes.selectWorkspace(studioID)
        phone.panes.open(.folder(""), in: .split(.right))
        #expect(await eventually { self.routes(of: studioID, in: mac) == [.file("a.md"), .folder("")] })
        // The phone's own workspace is its own host's, and no Mac hears of it.
        #expect(mac.workspaces[ownID] == nil)
    }

    @Test func aMacThatCantBeReachedIsStillListedUntilItIsForgotten() async throws {
        let world = try await World()
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studioID = world.studioWorkspace.id
        let laptopID = world.laptopWorkspace.id

        let phone = AppState(restoringFrom: defaults, remote: world.macs.remote)
        let studio = try await phone.pair(world.code("studio1"))
        try await phone.pair(world.code("laptop2"))
        #expect(await eventually { phone.isAvailable(studioID) && phone.isAvailable(laptopID) })
        let files = try #require(phone.workspaces[studioID])
        await files.inspect("a.md")
        let mirror = world.macs.mirrors.appending(path: "studio1")
        #expect(FileManager.default.fileExists(atPath: mirror.path(percentEncoded: false)))

        // Off the screen, the phone lets go of the Macs and keeps what it was showing.
        phone.pauseHosts()
        #expect(await eventually { !phone.isAttached(studio) })
        #expect(!phone.isAvailable(studioID))
        #expect(phone.workspaces[studioID] != nil)
        await #expect(throws: SessionError.self) { try await files.listEntries(in: "") }
        // Back on it, it attaches again, and what changed on the Mac meanwhile is there.
        try world.studioFolder.write("", to: "new.md")
        phone.resumeHosts()
        #expect(await eventually { phone.isAvailable(studioID) })
        #expect(try await files.listEntries(in: "").map(\.name) == ["a.md", "new.md"])
        phone.panes.selectWorkspace(studioID)
        phone.panes.open(.file("a.md"))
        // The Mac has taken the arrangement before the phone goes.
        var taken = false
        for _ in 0..<200 where !taken {
            taken = await world.studio.attach(as: .guest).welcome.layouts[studioID] != nil
            if !taken { try await Task.sleep(for: .milliseconds(25)) }
        }
        #expect(taken)
        phone.savePanesNow()
        phone.pauseHosts()

        // At the next launch one Mac is asleep. Its workspace is listed as it was left, from the start.
        await world.macs.set("studio1", reachable: false)
        let relaunched = AppState(restoringFrom: defaults, remote: world.macs.remote)
        #expect(relaunched.hosts.map(\.name) == ["Studio", "Laptop"])
        #expect(relaunched.workspace?.id == studioID)
        #expect(relaunched.workspace?.isLocal == false)
        #expect(routes(of: studioID, in: relaunched) == [.file("a.md")])
        #expect(await eventually { relaunched.isAvailable(laptopID) })
        #expect(!relaunched.isAvailable(studioID))
        #expect(routes(of: studioID, in: relaunched) == [.file("a.md")])

        // Forgotten, its workspaces and the copies of its files go. The other Mac's stay.
        relaunched.forget(studio)
        #expect(relaunched.hosts.map(\.name) == ["Laptop"])
        #expect(relaunched.workspaces[studioID] == nil)
        #expect(relaunched.panes.workspaces.map(\.id) == [laptopID])
        #expect(!FileManager.default.fileExists(atPath: mirror.path(percentEncoded: false)))
        relaunched.savePanesNow()
        relaunched.pauseHosts()

        await world.macs.set("studio1", reachable: true)
        let last = AppState(restoringFrom: defaults, remote: world.macs.remote)
        #expect(last.hosts.map(\.name) == ["Laptop"])
        #expect(await eventually { last.isAvailable(laptopID) })
        #expect(last.workspaces[studioID] == nil)
    }
}

@Suite struct PairingCodeTests {

    @Test func aCodeSurvivesItsLink() throws {
        let offer = PairingOffer(hostID: "a1b2c3", hostName: "Nat’s Mac & Co", secret: "s3cret/+=", expires: .now)
        let code = PairingCode(offer)
        #expect(code.url.scheme == "noah")
        #expect(PairingCode(code.url) == code)
        #expect(PairingCode(try #require(URL(string: code.url.absoluteString))) == code)
    }

    @Test func aLinkThatIsNotACodeIsNotRead() throws {
        func code(_ string: String) throws -> PairingCode? { PairingCode(try #require(URL(string: string))) }
        #expect(try code("noah://pair?host=abc&secret=s")?.hostName == "Mac")
        #expect(try code("noah://settings") == nil)
        #expect(try code("https://pair?host=abc&secret=s") == nil)
        #expect(try code("noah://pair?host=abc") == nil)
        #expect(try code("noah://pair?secret=s") == nil)
        // A host's ID names a folder on this device, so it can't be a path.
        #expect(try code("noah://pair?host=..%2F..%2Fabc&secret=s") == nil)
        #expect(!KnownHost.isValid(id: "../abc"))
        #expect(!KnownHost.isValid(id: ""))
        #expect(KnownHost.isValid(id: "0f3a9Zk"))
    }

    @MainActor
    @Test func aCodeDrawsAsAQRCode() {
        #expect(PairingCode(hostID: "abc", hostName: "Mac", secret: "s").qrCode != nil)
    }
}
