import Foundation
import Testing
import MosaicProtocol
@testable import MosaicCore

/// A host with one folder open, and clients attached to it over pipes.
@MainActor
final class Desk {
    let root: URL
    let suite = "mosaic-check-\(UUID().uuidString)"
    var host: WorkspaceHost
    let workspace: WorkspaceInfo

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mosaic-desk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "notes"), withIntermediateDirectories: true)
        host = WorkspaceHost(name: "Test Mac", defaults: UserDefaults(suiteName: suite), layouts: LayoutStore(directory: root.appending(path: "layouts")))
        workspace = try await host.open(root.appending(path: "notes").path(percentEncoded: false))
    }

    /// The host as it would be after quitting and starting again.
    func restartHost() {
        host = WorkspaceHost(name: "Test Mac", defaults: UserDefaults(suiteName: suite), layouts: LayoutStore(directory: root.appending(path: "layouts")))
    }

    func client(_ name: String, as role: Role) async throws -> Client {
        try await Client(name: name, role: role, host: host)
    }

    func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

/// One attached client, with what its session has reported so far.
@MainActor
final class Client {
    let session: HostSession
    let welcome: Welcome
    private(set) var events: [Event] = []
    private(set) var adopted: [String] = []
    private(set) var sync: LayoutSync!

    init(name: String, role: Role, host: WorkspaceHost) async throws {
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: role) }
        session = HostSession(deviceName: name)
        welcome = try await session.attach(over: client)
        sync = LayoutSync(session: session) { [unowned self] _, data in
            adopted.append(String(decoding: data, as: UTF8.self))
        }
        sync.reset(to: welcome.layouts)
        Task { [session] in
            for await event in session.events {
                self.events.append(event)
                if case .layout(let workspace, let layout) = event {
                    self.sync.note(layout, for: workspace)
                }
            }
        }
    }

    /// The layouts other clients made, as events delivered them.
    var layouts: [Layout] {
        events.compactMap { if case .layout(_, let layout) = $0 { layout } else { nil } }
    }

    func settle(until done: () -> Bool) async {
        for _ in 0..<300 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct LayoutTests {

    @Test func theHostTakesAChangeMadeFromItsOwnLayout() async throws {
        let desk = try await Desk()
        defer { desk.cleanUp() }
        let mac = try await desk.client("Mac", as: .owner)
        let phone = try await desk.client("Phone", as: .guest)
        let id = desk.workspace.id

        let first = try await mac.session.arrange(Data("one".utf8), for: id, basedOn: 0)
        #expect(first.accepted && first.layout == Layout(revision: 1, data: Data("one".utf8)))
        await phone.settle { phone.layouts.count == 1 }
        #expect(phone.layouts == [first.layout])

        // The phone hasn't caught up: its change was made from a layout the host no longer has.
        let stale = try await phone.session.arrange(Data("mine".utf8), for: id, basedOn: 0)
        #expect(!stale.accepted && stale.layout == first.layout)

        let second = try await phone.session.arrange(Data("two".utf8), for: id, basedOn: 1)
        #expect(second.accepted && second.layout.revision == 2)
        await mac.settle { !mac.layouts.isEmpty }
        // The Mac was never sent its own change back.
        #expect(mac.layouts == [second.layout])

        await #expect(throws: HostError.tooLarge) {
            try await mac.session.arrange(Data(count: MosaicWire.maxLayoutBytes + 1), for: id, basedOn: 2)
        }
        await #expect(throws: HostError.noSuchWorkspace) {
            try await mac.session.arrange(Data(), for: "nope", basedOn: 0)
        }
    }

    @Test func layoutsOutliveTheHostAndGoWithTheirWorkspace() async throws {
        let desk = try await Desk()
        defer { desk.cleanUp() }
        let id = desk.workspace.id
        _ = try await desk.host.arrange(id, data: Data("one".utf8), basedOn: 0)
        _ = try await desk.host.arrange(id, data: Data("two".utf8), basedOn: 1)

        desk.restartHost()
        let mac = try await desk.client("Mac", as: .owner)
        #expect(mac.welcome.workspaces.map(\.id) == [id])
        #expect(mac.welcome.layouts == [id: Layout(revision: 2, data: Data("two".utf8))])

        try await mac.session.close(id)
        await mac.settle { mac.session.recents.count == 1 }
        #expect(mac.session.workspaces.isEmpty && mac.session.recents.map(\.id) == [id])

        // Reopened, it is the same workspace, with nothing arranged.
        let again = try await mac.session.reopen(id)
        #expect(again.id == id)
        desk.restartHost()
        let later = try await desk.client("Mac", as: .owner)
        #expect(later.welcome.workspaces.map(\.id) == [id] && later.welcome.layouts.isEmpty && later.welcome.recents.isEmpty)
    }

    @Test func onlyAnOwnerOpensAFolder() async throws {
        let desk = try await Desk()
        defer { desk.cleanUp() }
        let mac = try await desk.client("Mac", as: .owner)
        let phone = try await desk.client("Phone", as: .guest)
        let other = desk.root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        await #expect(throws: HostError.notAllowed) {
            try await phone.session.open(other.path(percentEncoded: false))
        }
        await #expect(throws: HostError.invalidPath) {
            try await mac.session.open(desk.root.appending(path: "missing").path(percentEncoded: false))
        }
        let opened = try await mac.session.open(other.path(percentEncoded: false))
        // Opening it again is the same workspace.
        #expect(try await mac.session.open(other.path(percentEncoded: false)).id == opened.id)
        await phone.settle { phone.session.workspaces.count == 2 }
        #expect(mac.session.workspaces.last?.location != nil)
        #expect(phone.session.workspaces.map(\.id) == [desk.workspace.id, opened.id])
        #expect(phone.session.workspaces.allSatisfy { $0.location == nil })

        // A guest may close a workspace and bring a recent one back.
        try await phone.session.close(opened.id)
        await mac.settle { mac.session.recents.count == 1 && phone.session.recents.count == 1 }
        #expect(mac.session.workspaces.count == 1 && phone.session.recents.first?.location == nil)
        try await phone.session.reopen(opened.id)
        await mac.settle { mac.session.workspaces.count == 2 && mac.session.recents.isEmpty }
        #expect(mac.session.workspaces.map(\.id) == [desk.workspace.id, opened.id] && mac.session.recents.isEmpty)
    }

    @Test func twoClientsEndUpWithOneLayout() async throws {
        let desk = try await Desk()
        defer { desk.cleanUp() }
        let mac = try await desk.client("Mac", as: .owner)
        let phone = try await desk.client("Phone", as: .guest)
        let id = desk.workspace.id

        mac.sync.offer(Data("a1".utf8), for: id)
        await phone.settle { phone.adopted == ["a1"] }
        #expect(phone.adopted == ["a1"] && mac.adopted.isEmpty)

        // Changes made faster than the host answers go out as fewer requests, and the last one wins.
        for change in ["a2", "a3", "a4", "a5"] {
            mac.sync.offer(Data(change.utf8), for: id)
        }
        await phone.settle { phone.adopted.last == "a5" }
        #expect(phone.adopted.last == "a5" && mac.adopted.isEmpty)
        #expect(mac.sync.revision(of: id) == phone.sync.revision(of: id))
        #expect(mac.sync.revision(of: id) < 6)

        // Both change it at once, from the same layout. The host takes one, and the other client adopts it.
        mac.sync.offer(Data("from the mac".utf8), for: id)
        phone.sync.offer(Data("from the phone".utf8), for: id)
        await mac.settle {
            (mac.adopted.last == "from the phone" || phone.adopted.last == "from the mac")
                && mac.sync.revision(of: id) == phone.sync.revision(of: id)
        }
        let macLost = mac.adopted.last == "from the phone"
        let phoneLost = phone.adopted.last == "from the mac"
        #expect(macLost != phoneLost)
        let layout = try await desk.host.arrange(id, data: Data(), basedOn: -1).layout
        #expect(String(decoding: layout.data, as: UTF8.self) == (macLost ? "from the phone" : "from the mac"))
        #expect(mac.sync.revision(of: id) == layout.revision && phone.sync.revision(of: id) == layout.revision)

        // A client that was away takes the host's layout when it attaches again.
        phone.session.detach()
        mac.sync.offer(Data("while the phone was away".utf8), for: id)
        await mac.settle { mac.sync.revision(of: id) == layout.revision + 1 }
        let back = try await desk.client("Phone", as: .guest)
        #expect(back.adopted == ["while the phone was away"] && back.sync.revision(of: id) == layout.revision + 1)
    }

    @Test func pairingIsTheOwnersToManage() async throws {
        let desk = try await Desk()
        defer { desk.cleanUp() }
        let sharing = FakeSharing()
        await desk.host.share(through: sharing)
        let mac = try await desk.client("Mac", as: .owner)
        let phone = try await desk.client("Phone", as: .guest)

        #expect(try await mac.session.offerPairing().secret == "s3cret")
        await #expect(throws: HostError.notAllowed) { try await phone.session.offerPairing() }
        await #expect(throws: HostError.notAllowed) { try await phone.session.devices() }

        await sharing.add(PairedDevice(id: "abc", name: "Phone"))
        await desk.host.devicesChanged()
        await mac.settle { !mac.events.isEmpty }
        guard case .devices(let devices)? = mac.events.last else {
            Issue.record("expected the devices")
            return
        }
        #expect(devices.map(\.id) == ["abc"])
        #expect(try await mac.session.devices().map(\.name) == ["Phone"])

        try await mac.session.forget(device: "abc")
        #expect(try await mac.session.devices().isEmpty)
        // Guests are never told who else is paired.
        #expect(phone.events.isEmpty)
    }
}

actor FakeSharing: Sharing {
    private var paired: [PairedDevice] = []

    func add(_ device: PairedDevice) { paired.append(device) }
    func offer() async throws -> PairingOffer {
        PairingOffer(hostID: "host", hostName: "Test Mac", secret: "s3cret", expires: .now.addingTimeInterval(120))
    }
    func devices() async -> [PairedDevice] { paired }
    func forget(_ device: String) async { paired.removeAll { $0.id == device } }
}
