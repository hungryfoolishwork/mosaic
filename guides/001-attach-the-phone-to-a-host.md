# 001 — Attach the phone to a host

This guide takes Mosaic from one app reading its own disk to a host that owns the folders and the layout, and clients that attach to it. When you finish, a small program on the Mac holds every open workspace and how its tabs and panes are arranged, the Mac app and the phone both show that one arrangement, the phone pairs by scanning a code, and all of it keeps working while the Mac app is closed.

The idea in one paragraph: a workspace is a folder on one machine, so "syncing" the phone really means letting it reach into that machine. Something on the Mac has to own the folders and answer questions about them. That something is the **host**. The Mac app and the phone app are both **clients** that hold a **session** with a host, and they speak the same protocol whether the host is in the same process, in another process on the same Mac, or across the internet. The host holds everything that should be the same wherever you look: which folders are open, what is in them, and how each workspace's tabs and panes are arranged. A client holds only how it is looking.

## As built

This guide was implemented in the repo on 2026-12-05. The code follows it, with these differences. Where a listing below and the code disagree, the code is the later one.

| The guide says | The code does | Why |
|---|---|---|
| `WorkspaceHost.open(_ location: String)` is the only way to open a folder | An in-process caller can also use `open(_ picked: URL)` | On the phone, access to a picked folder comes with the picker's own URL. A path alone can't be opened there. |
| `LayoutSync.reset` adopts every layout in the snapshot | It adopts only the layouts that differ from the ones the client last had from the host | What you rearrange while the host is away survives when nobody else rearranged that workspace. So the commands that move panes are not disabled for a detached host's workspaces. |
| `AppState` forgets workspaces it can't see | `AppState` saves the workspaces it was showing and their hosts under `workspaces.known`, and lists them before any host answers | The window comes back as it was left, on the Mac as well as the phone. A build from before the host seeds the list from `workspaces.open`. |
| Opening and closing a workspace are synchronous | `openWorkspace(at:)`, `reopenWorkspace(_:)` and `closeWorkspace(_:)` are `async`, and return once the host's events have been applied | The window follows what the host reports, and a caller that then looks at the window sees the result. |
| `WorkspaceFiles` reads everything through the session | A workspace on this device still reads the disk directly for `exists` and `entries(in:)` | Those two are synchronous and used while drawing. Listings shown in a pane go through the session. |
| `HostError` has no case for a missing or unreadable folder | It has `.noSuchFile` and `.noPermission` | `FolderView` tells a folder that is gone from one the host wasn't allowed to read. |
| The host store is its own class, `HostStore` | `AppState` keeps a `HostLink` for each host, this device's own included, and `RemoteHosts` holds how the others are dialed | One code path for every host. Tests hand `RemoteHosts` pipes in place of Iroh. |
| A pairing link pairs when it is opened | The app asks first, naming the host | A link can come from anywhere. |
| `FileType.claimsFolder` decides which folders are packages | `FileEntry.packageExtensions` in `MosaicProtocol` does, and `FileType` asks it | The host lists folders, and doesn't link `MosaicKit`. |
| A file from another device opens in the editor | It opens read-only, with a line saying why | Nothing written to a copy would reach the file it was made from. Writing is still left for later. |

Step 1's spike was not run: it needs a real phone. Nothing here has been tried between two real devices, through a real relay.

## Scope

| In this guide | Left for later |
|---|---|
| A wire protocol in `MosaicProtocol` | Writing to files from a client |
| A host, as a library in `MosaicCore`: first inside the Mac app, then as its own program that launchd keeps running | Shipping that program inside `Mosaic.app`, and a sandboxed build |
| One layout for every client: tabs, panes, splits and floating panes, kept by the host | Sharing settings, such as which viewer a kind of file opens in |
| Selection and focus kept by each client | Scroll position, text selection and unsaved edits |
| A connection inside one process, and a Unix socket between processes | Tailscale as a second way to dial |
| Iroh for connections between devices | Reading while the host can't be reached |
| Pairing by QR code, and a list of devices allowed to attach | A scanner inside the app |
| Several hosts in one client | Keeping the list of hosts the same on all your devices |
| Folders, and whole files copied to the phone as they are opened | Opening a new folder as a workspace from the phone |

Five decisions are baked in.

**The arrangement is shared, and how you look at it isn't.** Open a pane on the phone and it appears on the Mac. Swipe to another pane on the phone and nothing on the Mac moves. The line between the two is drawn like this:

| The host keeps, for every client | Each client keeps for itself |
|---|---|
| The open workspaces, and the recently closed ones | Which workspace is selected |
| Each workspace's tabs, their order and their names | Which tab is selected in each workspace |
| Each tab's panes, what each one shows, and its back and forward history | Which pane has focus |
| How the split divides, and which panes float and where | Whether a pane is expanded to fill the tab |
| | Which floating panes are minimized, and which is in front |

The right-hand column is everything that focusing, paging and peeking change. Keeping it per client is what lets the phone sit beside the Mac showing something else. Minimizing is on that side because a phone has no such thing: every pane there is a page.

**The host stores a layout and doesn't read it.** To the host a workspace's layout is some bytes and a revision number. PaneKit is its own module so that it knows nothing of Mosaic, and this keeps MosaicCore knowing nothing of panes. The cost is that the host can't rearrange anything itself, which only starts to matter when something other than a client wants to open a pane. That is under What's next.

**A change is offered whole, and taken only if nobody got there first.** A client sends the workspace's new layout along with the revision it started from. The host takes it if that is still the revision it has, and otherwise answers with the layout that beat it, which the client adopts. With one person and a few devices, two changes in the same moment are rare, and the cost when it happens is that one of them is lost. Nothing is merged.

**The phone only works while it can reach the host**, because real offline editing needs conflict handling and that is a project of its own. The Mac has to be awake.

**Hosts are Macs**, because the folder watcher uses FSEvents.

Every code block marked **verified** was compiled against Swift 6 and iroh-ffi 1.2.0 and exercised in a scratch package before it was written down here, and is printed as it was compiled. The Iroh ones ran between two endpoints on one machine. The host in step 7 was run for real on this Mac on 2026-12-05 as a launchd job: attached to, killed, seen to come back with its state, and removed. Blocks marked **sketch** touch parts of MosaicKit that are changing in your working tree right now, so read them for shape and expect to adjust names.

## What you'll end up with

```
app/
├── MosaicCore/
│   ├── Package.swift                     ← adds iroh-ffi, the MosaicIroh target and the mosaic-host program
│   └── Sources/
│       ├── MosaicProtocol/
│       │   ├── Messages.swift            ← Request, Response, Event, Frame, Layout
│       │   ├── Pairing.swift             ← PairedDevice and PairingOffer
│       │   ├── Transport.swift           ← "send a frame, receive a frame"
│       │   ├── Session.swift             ← a client's view of one host (was an empty stub)
│       │   └── Files.swift               ← WorkspacePath and FileEntry, moved from MosaicKit
│       ├── MosaicCore/
│       │   ├── WorkspaceHost.swift       ← owns the folders and the layouts, answers requests, publishes changes
│       │   ├── HostFolder.swift          ← WorkspaceFolder, FolderAccess, FolderWatcher, moved from MosaicKit
│       │   ├── LayoutStore.swift         ← layouts on disk, a file for each workspace
│       │   ├── HostConnection.swift      ← the host's side of one attached client
│       │   ├── Session.swift             ← HostSession: a Session over a transport (was an empty file)
│       │   ├── StayAttached.swift        ← the loop that attaches again whenever the connection is lost
│       │   ├── LayoutSync.swift          ← offers this client's layout changes and adopts other clients'
│       │   ├── PipeTransport.swift       ← a connection inside one process
│       │   ├── SocketTransport.swift     ← a connection between processes on one Mac, and its listener
│       │   ├── MosaicPaths.swift           ← where the socket and the host's files are
│       │   ├── FileMirror.swift          ← copies of a remote host's files on this device
│       │   ├── PairingDesk.swift         ← pairing secrets and the allowlist
│       │   └── Sharing.swift             ← how a host is told to let other devices in
│       ├── MosaicIroh/
│       │   ├── IrohTransport.swift       ← frames over one QUIC stream
│       │   ├── IrohNode.swift            ← a device's endpoint: listen, dial, pair
│       │   ├── HostSharing.swift         ← the host's endpoint and its pairing desk, and the host's key file
│       │   └── IdentityStore.swift       ← the phone's secret key, in the Keychain
│       └── mosaic-host/main.swift          ← the host as a program: serve, status, open, watch
└── MosaicKit/Sources/
    ├── PaneKit/Model/
    │   ├── PaneTab.swift                 ← gains `shared` and `adopt`
    │   └── Workspace.swift               ← gains `shared` and `adopt`
    └── MosaicKit/
        ├── Hosts/
        │   ├── HostStore.swift           ← the hosts the phone knows, and a session for each
        │   ├── PairingCode.swift         ← what the QR code holds
        │   └── PairingViews.swift        ← the Mac shows a code; settings list paired devices
        ├── Workspaces/WorkspaceFiles.swift ← reads through a Session instead of the disk
        └── AppState.swift                ← attaches to the host, reconciles workspaces, shares the layout

scripts/mosaic-host.plist                   ← the launchd job, before its paths are filled in

~/.local/bin/mosaic-host                    ← the host, a Release build
~/Library/LaunchAgents/work.hungryfoolish.Mosaic.host.plist
~/Library/Application Support/Mosaic/
├── host.sock                             ← where clients on this Mac attach
├── host.key                              ← the host's identity on the network
└── layouts/<workspace ID>.json           ← one workspace's layout
```

The order of the steps is deliberate. Step 1 is a throwaway that tests the one thing that could sink the plan. Steps 2 to 5 rebuild the app around a host without any networking, and end with an app that looks exactly as it does today. Step 6 hands the layout to the host. Step 7 moves the host out of the app into a program of its own, which is the first point where you can watch two clients share one layout. Steps 8 to 10 add the network and the phone. You can stop and commit after steps 5, 6 and 7 with nothing half-done.

---

## Step 1 — Prove Iroh on a real phone

Everything from step 2 to step 7 is worth doing whatever carries the bytes. Only the transport depends on Iroh, and Iroh is a Rust library reached through generated Swift bindings. So before building on it, spend an hour finding out whether it links into the iOS app, how much it adds, and how connections behave on a phone. Do this on a branch you will delete.

Two facts worth knowing before you start:

- An Iroh **endpoint** is a device's presence on the network. Its ID is a public key. You dial an ID, not an address, and Iroh works out the route: straight to the other device when it can punch through, through a relay when it can't.
- An **ALPN** is a short byte string naming the protocol spoken on a connection. Both sides must name the same one or the handshake fails.

### The Mac side

Make a command-line package outside the repo:

```sh
mkdir ~/iroh-echo && cd ~/iroh-echo && swift package init --type executable --name iroh-echo
```

Add the dependency to its `Package.swift`: `.package(url: "https://github.com/n0-computer/iroh-ffi", from: "1.2.0")` on the package, `.product(name: "IrohLib", package: "iroh-ffi")` on the target, and `platforms: [.macOS(.v15)]`. Then `Sources/iroh-echo/main.swift` (**verified** between two processes on one Mac using `presetMinimal()` and no `online()` call. The version below swaps in the two lines that need the internet, and those were not run):

```swift
import Foundation
import IrohLib

setlinebuf(stdout)
let alpn = Data("mosaic-echo/0".utf8)

let endpoint = try await Endpoint.bind(options: EndpointOptions(preset: presetN0(), alpns: [alpn]))
// Wait for a relay, so the ticket says how to reach this Mac from another network.
await endpoint.online()
print("ticket: \(try EndpointTicket.fromAddr(addr: endpoint.addr()))")

while let incoming = await endpoint.acceptNext() {
    let connection = try await incoming.accept().connect()
    print("attached: \(connection.remoteId())")
    let stream = try await connection.acceptBi()
    while let bytes = try? await stream.recv().readExact(size: 5) {
        try await stream.send().writeAll(buf: bytes)
    }
    print("detached: \(await connection.closed())")
}
```

A **ticket** is an endpoint's ID together with where it can be found right now. It is only for this spike: it goes stale, and the real app dials by ID alone.

### The phone side

In Xcode, add the same package to the project and link `IrohLib` to the `Mosaic-iOS` target. Add this view anywhere you can reach it, such as a row in `SettingsMain` (**verified** to compile):

```swift
import IrohLib
import SwiftUI

struct IrohEchoSpike: View {
    @State private var ticket = ""
    @State private var log: [String] = []

    var body: some View {
        Form {
            TextField("Ticket", text: $ticket, axis: .vertical)
            Button("Send") {
                Task { await run() }
            }
            ForEach(Array(log.enumerated()), id: \.offset) { line in
                Text(line.element).font(.caption.monospaced())
            }
        }
    }

    private func run() async {
        do {
            let clock = ContinuousClock()
            var start = clock.now
            let endpoint = try await Endpoint.bind(options: EndpointOptions(preset: presetN0()))
            let text = ticket.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = try EndpointTicket.fromString(str: text).endpointAddr()
            let connection = try await endpoint.connect(addr: address, alpn: Data("mosaic-echo/0".utf8))
            log.append("connected in \(clock.now - start)")

            let stream = try await connection.openBi()
            for _ in 0..<10 {
                start = clock.now
                try await stream.send().writeAll(buf: Data("hello".utf8))
                _ = try await stream.recv().readExact(size: 5)
                let path = connection.paths().first { $0.isSelected }
                log.append("echo in \(clock.now - start) via \(path?.isRelay == true ? "relay" : "direct")")
                try await Task.sleep(for: .seconds(3))
            }
            try connection.close(errorCode: 0, reason: Data())
            try await endpoint.close()
        } catch {
            log.append("failed: \(error)")
        }
    }
}
```

Run `swift run iroh-echo` on the Mac, copy the ticket, and paste it on the phone. Universal Clipboard carries it across.

Things that may trip the build, in the order you are likely to meet them:

| Symptom | Cause | Fix |
|---|---|---|
| `Undefined symbols: _nw_interface_get_index` on iOS | Network.framework not linked | Add `-framework Network` to Other Linker Flags for the iOS target. The 1.2.0 package links it itself, so you may never see this. |
| The Mac app fails to link in Release, or when archiving | The library ships a macOS slice for arm64 only | Add `EXCLUDED_ARCHS[sdk=macosx*] = x86_64` to `Shared.xcconfig`. This drops Intel Macs. |
| SwiftUI previews stop building | A static library the preview can't load | Iroh's docs suggest turning previews off for the target. Try keeping IrohLib out of preview builds first. |

### Verify

This step's output is a table of answers, not code. Fill it in before going on.

| Question | How to find out | What would stop the plan |
|---|---|---|
| Does it build and run on a real iPhone? | `make run-ios` on the branch | It doesn't, and no linker flag fixes it |
| What does it add to the app? | Compare the size of `Mosaic.app` from `make run-ios-release` with and without the package. The static library is about 25 MB per platform before the linker strips what is unused. | More than you will ship |
| How long does the first connection take? | The "connected in" line, on Wi-Fi and on cellular | Several seconds every time |
| Direct or relayed? | The "via" on each echo. It often starts on the relay and moves to direct. | Never direct, even on the same Wi-Fi |
| What happens when the phone leaves Wi-Fi mid-run? | Turn Wi-Fi off during the ten echoes | The connection dies instead of moving to cellular |
| What happens after the app is in the background for a minute? | Send, switch apps, come back | Nothing bad: expect the connection to be gone. You only need to know that a fresh `connect` works straight away. |

Then delete the branch. Step 8 adds the dependency back in the right place.

---

## Step 2 — Write down the protocol

The protocol is the contract between the two halves, so it comes first and lives in `MosaicProtocol`, the target with no dependencies. Both sides import it. Neither side's code can leak into it.

### Move the shared vocabulary

Two types that live in `MosaicKit/Workspaces/FileEntry.swift` describe things both sides talk about, so they move to `MosaicProtocol/Files.swift`:

| Type | Change as it moves |
|---|---|
| `WorkspacePath` | None. The host needs `url(for:in:)`, which is the check that stops a path leaving the workspace. |
| `FileEntry` | Add `Codable`, and make `Kind` a `String`-backed enum so its cases have stable names on the wire. Add a `public init(path:kind:)`. |

Stay behind in MosaicKit: `FileEntry.route` and the icons (as extensions), `FileContents`, `FileInfo` and `FileType`. Those are about showing a file, which only a client does. `FileEntry.list(in:root:)` reads the disk, so it moves to MosaicCore in step 3.

A struct's memberwise initializer is internal. Every type that crosses the module boundary needs a `public init` written out, and the compiler only tells you at the call site.

### The messages

`MosaicProtocol/Messages.swift` (**verified**):

```swift
import Foundation

public enum MosaicWire {
    /// Goes up whenever a message is added or changed.
    public static let version = 1
    /// The largest frame either side accepts.
    public static let maxFrameBytes = 8 << 20
    /// The most of a file one read returns.
    public static let maxChunkBytes = 1 << 20
    /// The largest layout the host keeps for one workspace.
    public static let maxLayoutBytes = 1 << 20
}

/// What a client may do. A client on the host's own machine is the owner; a paired device is a guest.
public enum Role: Sendable {
    case owner
    case guest
}

public struct Hello: Codable, Sendable {
    public var version: Int
    public var deviceName: String

    public init(version: Int = MosaicWire.version, deviceName: String) {
        self.version = version
        self.deviceName = deviceName
    }
}

public struct WorkspaceInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    /// Where the folder is on the host's disk. Only an owner is told.
    public var location: String?

    public init(id: String, name: String, location: String? = nil) {
        self.id = id
        self.name = name
        self.location = location
    }
}

/// How one workspace's tabs and panes are arranged, as the host keeps it for every client.
public struct Layout: Hashable, Codable, Sendable {
    /// Goes up by one each time the host takes a change. Zero means nobody has arranged the workspace yet.
    public var revision: Int
    /// The arrangement, as a client encoded it. The host keeps it and never reads it.
    public var data: Data

    public init(revision: Int = 0, data: Data = Data()) {
        self.revision = revision
        self.data = data
    }
}

public struct Welcome: Codable, Sendable {
    public var hostName: String
    public var workspaces: [WorkspaceInfo]
    /// Workspaces that were closed, most recent first.
    public var recents: [WorkspaceInfo]
    /// The layout of each open workspace that has one, by workspace ID.
    public var layouts: [String: Layout]

    public init(hostName: String, workspaces: [WorkspaceInfo], recents: [WorkspaceInfo] = [], layouts: [String: Layout] = [:]) {
        self.hostName = hostName
        self.workspaces = workspaces
        self.recents = recents
        self.layouts = layouts
    }
}

public enum Request: Codable, Sendable {
    case hello(Hello)
    case list(workspace: String, path: String)
    case read(workspace: String, path: String, offset: Int64, length: Int)
    /// Opens the folder at a path on the host's disk as a workspace. Only an owner may ask.
    case open(location: String)
    case close(workspace: String)
    /// Opens a recently closed workspace again.
    case reopen(workspace: String)
    /// Replaces a workspace's layout, provided `basedOn` is still the revision the host has.
    case arrange(workspace: String, data: Data, basedOn: Int)
}

/// Part of a file.
public struct FileChunk: Codable, Sendable {
    public var data: Data
    /// How long the whole file is, so the reader knows when it has it all.
    public var size: Int64

    public init(data: Data, size: Int64) {
        self.data = data
        self.size = size
    }
}

public enum Response: Codable, Sendable {
    case welcome(Welcome)
    case entries([FileEntry])
    case chunk(FileChunk)
    case workspace(WorkspaceInfo)
    /// The layout the host has now. `accepted` is false when another client changed it first, and this is theirs.
    case layout(Layout, accepted: Bool)
    /// The request was carried out, and there is nothing to send back.
    case done
    case failure(HostError)
}

public enum HostError: Error, Hashable, Codable, Sendable {
    case unsupportedVersion(hostVersion: Int)
    case noSuchWorkspace
    case invalidPath
    case unreadable
    case tooLarge
    /// The request is one only an owner may make, or one this host can't carry out.
    case notAllowed
    case unexpected
}

public enum Event: Codable, Sendable {
    /// The open workspaces, in full, whenever one opens, closes or is renamed.
    case workspaces([WorkspaceInfo])
    /// The recently closed workspaces, in full, whenever that list changes.
    case recents([WorkspaceInfo])
    /// Something directly inside these folders changed. `rescan` means anything may have.
    case changed(workspace: String, folders: [String], rescan: Bool)
    /// Another client rearranged a workspace. The client that made the change isn't sent this.
    case layout(workspace: String, Layout)
}

public enum Frame: Codable, Sendable {
    case request(id: UInt64, body: Request)
    case response(id: UInt64, body: Response)
    case event(Event)

    public init(_ data: Data) throws {
        self = try JSONDecoder().decode(Frame.self, from: data)
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }
}
```

The decisions in there, and why:

- **Three kinds of frame.** A request carries an ID the client made up, and its response carries the same ID back. That lets many requests be in flight at once and answered in any order. An event has no ID, because nobody asked for it.
- **Snapshot, then changes.** `hello` is answered with a `Welcome` holding everything the host has: the open workspaces, the recent ones and every layout. Events report changes after that. A phone loses its connection every time the app leaves the screen, so reattaching has to be the ordinary path. With a snapshot it is: attach again, take the new snapshot, reload. No log of missed events is kept anywhere.
- **`Event.workspaces` sends the whole list.** The list is short and a whole list can't be applied in the wrong order. `Event.recents` does the same.
- **`Event.changed` is the watcher's own report.** It is exactly the `(folders, rescan)` pair `FolderWatcher` already produces. The client turns it into the same revision bumps `WorkspaceFiles` uses today.
- **Reads return bytes, in pieces.** The viewers want a file on disk (`OpenFile.url`), and Quick Look and image decoding can't work from a string. So a client copies a remote file into a local mirror and hands the viewer the copy. Reading a megabyte at a time keeps one big file from holding up everything else on the connection.
- **Opening a folder is a request.** The Mac app could call a method on its host, since at first they share a process. It asks over the protocol because step 7 moves the host out of the app, and from then on a request is the only way to ask. Only an owner may send `open`, since it names a path on the host's disk. `close` and `reopen` are open to a guest: they only reach folders the owner already chose.
- **A layout is bytes and a number.** The host never decodes `data`. That is the second decision from the top of this guide, as a type.
- **`arrange` is conditional.** `basedOn` is the revision the client's change started from. The answer always carries the layout the host has afterwards, so a client that lost doesn't need a second request to find out what won.
- **`Event.layout` isn't sent to the client that made the change.** That client already has the answer to its request. An echo would also be dangerous: if it arrived after the client had made a second change, applying it would undo that change on screen.
- **JSON.** You can print a frame and read it. `Data` is encoded as Base64, which costs a third more bytes for file contents and layouts. That is the first thing to revisit if transfers feel slow, and the version number is how you change it safely.
- **`location` is only for the owner.** The Mac app needs the real path so its viewers can open the real file. A phone has no use for it, and a host shouldn't hand out its directory layout.
- **One version number, checked at hello.** An unknown `Request` case fails to decode, so a newer client talking to an older host would get silence. Refusing at hello turns that into a clear error. Bump `version` whenever a case is added.

### The transport

`MosaicProtocol/Transport.swift` (**verified**):

```swift
import Foundation

/// A connection that carries whole frames, in order, in both directions.
public protocol Transport: Sendable {
    /// Sends one frame. Safe to call from several tasks: frames never interleave.
    func send(_ frame: Data) async throws
    /// The next frame, or nil once the other side has closed.
    func receive() async throws -> Data?
    /// Closes both directions. A `receive()` that is waiting returns.
    func close() async
}

public enum TransportError: Error {
    case closed
    case frameTooLarge(Int)
}
```

The protocol deals in whole frames, not bytes. How a frame is marked off on the wire is each transport's business: a pipe inside one process needs no marking at all, and Iroh needs a length in front. Keeping that out of the protocol is what lets step 7 add a Unix socket, and a later guide a tailnet address, without touching anything above this line.

### The session

Replace the stub in `MosaicProtocol/Session.swift` (**verified**):

```swift
import Foundation
import Observation

public enum SessionStatus: Hashable, Sendable {
    case detached
    case attaching
    case attached
}

/// One device's attachment to one host.
@MainActor
public protocol Session: AnyObject, Observable, Sendable {
    var status: SessionStatus { get }
    var hostName: String { get }
    /// The host's open workspaces, kept current while attached.
    var workspaces: [WorkspaceInfo] { get }
    /// The host's recently closed workspaces, kept current while attached.
    var recents: [WorkspaceInfo] { get }
    /// Changes on the host, as they arrive. One consumer.
    var events: AsyncStream<Event> { get }

    func list(_ path: String, in workspace: String) async throws -> [FileEntry]
    /// Part of a file: at most `length` bytes from `offset`, and never more than `MosaicWire.maxChunkBytes`.
    func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk

    /// Opens a folder on the host's disk as a workspace. A folder that is already open gives back the workspace it is.
    @discardableResult
    func open(_ location: String) async throws -> WorkspaceInfo
    func close(_ workspace: String) async throws
    @discardableResult
    func reopen(_ workspace: String) async throws -> WorkspaceInfo

    /// Offers the host a new layout for a workspace, made from the one at `revision`. The host's layout
    /// afterwards comes back: this one if `accepted`, and otherwise the one another client got in first.
    func arrange(_ data: Data, for workspace: String, basedOn revision: Int) async throws -> (layout: Layout, accepted: Bool)
}
```

This keeps the shape the stub already had: main-actor, observable, a class. Views observe `status`, `workspaces` and `recents` directly. It is a protocol so previews and view tests can use a fake that needs no host.

There is no `layouts` property beside `workspaces`. A layout is not something a view reads from the session. It is something a client keeps in step with, and step 6 builds the piece that does that.

### Verify

Replace the placeholder in `CoreTests.swift` with a round trip: encode each kind of `Frame`, decode it, and compare. Make the frames `Equatable` in the test with a helper that compares their encoded bytes, or add `Hashable` to the message types. Then:

```sh
swift test --package-path app/MosaicCore
```

MosaicKit won't build until its imports are fixed for the moved types. `FileEntry.swift` in MosaicKit shrinks to the extensions, and `WorkspaceTests` needs `import MosaicProtocol`. `make test` passing is the checkpoint.

---

## Step 3 — Build the host

The host is an actor that owns the open folders and their layouts. Everything `WorkspaceFiles` does today to find a folder, hold access to it and watch it moves here, and stops being the UI's business.

Name it `WorkspaceHost`, not `Host`. Foundation on macOS already has a `Host` class, and any file that imports both Foundation and MosaicCore gets "'Host' is ambiguous for type lookup". The scratch build for this guide hit exactly that.

### Move the folder code

| From MosaicKit | To MosaicCore | Notes |
|---|---|---|
| `WorkspaceFolder.swift` (with `FolderAccess`) | `HostFolder.swift` | Unchanged for now. The bookmark and the access it gives now live with the process that reads the files. Step 7 changes how the bookmark is made. |
| `FolderWatcher.swift` | `HostFolder.swift` | Unchanged, still `#if os(macOS)`. |
| `FileEntry.list(in:root:)` | An extension in `WorkspaceHost.swift` | Unchanged. |
| The body of `WorkspaceFiles.locate()` | A method on the host's per-folder record | It finds the folder, opens access and starts the watcher. The watcher's handler becomes `Task { await self?.noteChanges(in: folders, rescan: rescan, workspace: id) }`. |
| The `workspaces.open` and `workspaces.recent` defaults keys | Read and written by the host | Same keys and same encoding, so nothing saved is lost. |

### Attaching, layouts, and publishing changes

The core of `MosaicCore/WorkspaceHost.swift` (**verified**, with a plain `URL` standing in for the per-folder record you build from the moved code). Two pieces are yours to write from that code and aren't shown: `restoredFolders(from:)`, which decodes the two defaults keys, and `Self.list`, a `@concurrent` static function like `read` below it that wraps the moved `FileEntry.list`.

```swift
import Foundation
import MosaicProtocol

/// The folders one machine has open, how each is arranged, and everyone attached to them.
public actor WorkspaceHost {
    public nonisolated let name: String

    struct Folder {
        var info: WorkspaceInfo
        var root: URL
    }

    private struct Subscriber {
        var role: Role
        var continuation: AsyncStream<Event>.Continuation
    }

    var folders: [Folder] = []
    var recent: [Folder] = []
    var layouts: [String: Layout]
    let defaults: UserDefaults?
    let layoutStore: LayoutStore?
    private var subscribers: [UUID: Subscriber] = [:]

    /// - Parameters:
    ///   - defaults: Where the open and recent folders are kept between launches. Nil keeps nothing.
    ///   - layouts: Where layouts are kept between launches. Nil keeps them in memory.
    public init(name: String, defaults: UserDefaults? = nil, layouts store: LayoutStore? = nil) {
        self.name = name
        self.defaults = defaults
        self.layoutStore = store
        (folders, recent) = Self.restoredFolders(from: defaults)
        // A layout is only kept for a workspace that is open.
        var layouts = store?.all() ?? [:]
        for id in layouts.keys where !folders.contains(where: { $0.info.id == id }) {
            layouts[id] = nil
            store?.remove(id)
        }
        self.layouts = layouts
    }

    // MARK: Attaching

    /// What the host has now, and every change after it. Both come from one call, so no change can fall between them.
    public func attach(as role: Role) -> (client: UUID, welcome: Welcome, events: AsyncStream<Event>) {
        let id = UUID()
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.detach(id) }
        }
        subscribers[id] = Subscriber(role: role, continuation: continuation)
        let welcome = Welcome(
            hostName: name, workspaces: visible(folders, to: role), recents: visible(recent, to: role), layouts: layouts
        )
        return (id, welcome, events)
    }

    private func detach(_ id: UUID) {
        subscribers[id] = nil
    }

    /// Tells the attached clients about a change. `event` makes it for a role, or returns nil when clients
    /// with that role aren't told. `skipping` leaves out the client that made the change.
    func publish(skipping client: UUID? = nil, _ event: (Role) -> Event?) {
        for (id, subscriber) in subscribers where id != client {
            if let event = event(subscriber.role) {
                subscriber.continuation.yield(event)
            }
        }
    }

    func visible(_ folders: [Folder], to role: Role) -> [WorkspaceInfo] {
        folders.map { folder in
            var info = folder.info
            if role != .owner { info.location = nil }
            return info
        }
    }

    // MARK: Layouts

    /// Replaces a workspace's layout, provided the change was made from the layout the host has now.
    /// Either way, what comes back is the layout the host has afterwards.
    /// - Parameter client: The client asking, from `attach`. Everyone else is told of the change.
    public func arrange(
        _ workspace: String, data: Data, basedOn revision: Int, by client: UUID? = nil
    ) throws -> (layout: Layout, accepted: Bool) {
        guard folders.contains(where: { $0.info.id == workspace }) else { throw HostError.noSuchWorkspace }
        guard data.count <= MosaicWire.maxLayoutBytes else { throw HostError.tooLarge }
        let current = layouts[workspace] ?? Layout()
        guard revision == current.revision else { return (current, false) }

        let next = Layout(revision: current.revision + 1, data: data)
        layouts[workspace] = next
        layoutStore?.save(next, for: workspace)
        publish(skipping: client) { _ in .layout(workspace: workspace, next) }
        return (next, true)
    }

    // MARK: Reading

    public func list(_ path: String, in workspace: String) async throws -> [FileEntry] {
        try await Self.list(path, root: root(of: workspace))
    }

    public func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk {
        try await Self.read(path, root: root(of: workspace), offset: offset, length: length)
    }

    func root(of workspace: String) throws -> URL {
        guard let folder = folders.first(where: { $0.info.id == workspace }) else { throw HostError.noSuchWorkspace }
        return folder.root
    }

    @concurrent
    private static func read(_ path: String, root: URL, offset: Int64, length: Int) async throws -> FileChunk {
        guard offset >= 0, let url = WorkspacePath.url(for: path, in: root) else { throw HostError.invalidPath }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw HostError.unreadable }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: UInt64(offset))
            // The client asks for a length, and the host decides the most it will give.
            let count = min(max(length, 0), MosaicWire.maxChunkBytes)
            return FileChunk(data: try handle.read(upToCount: count) ?? Data(), size: Int64(size))
        } catch {
            throw HostError.unreadable
        }
    }
}
```

What to notice:

- **`attach` returns the snapshot and the stream together.** If these were two calls, a folder could open between them and that client would never hear of it. Inside an actor, a method with no `await` in it runs without interruption, so registering the subscriber and reading the state happen as one step. This is the single most important line in the host.
- **`attach` also names the client.** The ID is how `arrange` knows whom to leave out when it publishes.
- **`publish` takes a closure of the role.** An owner and a guest get different `WorkspaceInfo` for the same change, so the event is built per subscriber. Returning nil leaves a role out, which step 9 uses.
- **`arrange` has no `await` in it either.** Checking the revision and replacing the layout are one uninterrupted step. Two clients offering a change from the same revision can't both pass the check: the second one runs after the first has moved the revision on.
- **The layout is on disk before anyone is told.** `save` is an ordinary synchronous write inside the actor. A layout is small, and it means a client is never shown a layout that a crash a moment later would lose.
- **A layout belongs to an open workspace.** `init` drops any that outlived theirs, and `close` below drops one with its workspace.
- **The actor finds the root, then leaves.** `root(of:)` reads actor state. The disk read is a `@concurrent` static function, so a slow disk never blocks other clients' requests. `WorkspaceFiles` uses the same pattern today.
- **`min(max(length, 0), maxChunkBytes)`, and `maxLayoutBytes`.** Numbers and sizes from another device are requests, not instructions. The host clamps one and refuses the other.
- **`WorkspacePath.url(for:in:)` is now a security boundary.** It already refuses `..`. Until now the only caller was your own UI. Now the path comes from another device.

One thing that check does not cover: `FileEntry.list` deliberately follows a symbolic link to a folder, so a link inside a workspace that points outside it lets a guest read outside it. With only your own phone paired that is the behavior you have today on the Mac. Before anyone else's device can pair, resolve links with `resolvingSymlinksInPath()` and check that the result still starts with the root.

`UserDefaults` is safe to use from any thread, but it isn't marked `Sendable`. Passing one that a main-actor object also keeps, as `AppState` does, into the actor's `init` is an error in Swift 6. Copy it first with `nonisolated(unsafe) let shared = defaults` and pass `shared`. A fresh `UserDefaults(suiteName:)` made in the argument list needs nothing.

The rest of the host follows the same patterns:

| Method | Asked for by | What it does |
|---|---|---|
| `open(_ location: String) throws -> WorkspaceInfo` | An owner's `open` request | Throws `.invalidPath` unless the path is absolute and a folder. Makes the `WorkspaceFolder` (and its bookmark), starts the watcher, saves, publishes `.workspaces` and `.recents`. A folder that is already open returns its existing info. A folder that is among the recents keeps the ID it had. |
| `close(_ id: String) throws` | Any client's `close` request | Stops the watcher, releases access, moves the folder to the front of the recents, drops its layout from memory and from the store, saves, publishes both lists. |
| `reopen(_ id: String) throws -> WorkspaceInfo` | Any client's `reopen` request | Opens the recent folder with that ID. |
| `noteChanges(in:rescan:workspace:)` | The folder's watcher | Publishes `.changed`. On `rescan`, finds the folder again first, as `locate()` does. |
| `list(_:in:)` | Any client | Shown above. Its static half calls the moved `FileEntry.list`. |

Sending a path works because Mosaic isn't sandboxed: the host can open any folder its user can. A sandboxed build is given access to a picked folder through the URL the picker returns, and that access can't be sent as a message. It is the first thing listed under What's next.

### Layouts on disk

`MosaicCore/LayoutStore.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// Layouts on disk: a file for each workspace, named by the workspace's ID.
public struct LayoutStore: Sendable {
    let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    func all() -> [String: Layout] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var layouts: [String: Layout] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let layout = try? JSONDecoder().decode(Layout.self, from: data) else { continue }
            layouts[file.deletingPathExtension().lastPathComponent] = layout
        }
        return layouts
    }

    func save(_ layout: Layout, for workspace: String) {
        guard let file = file(for: workspace), let data = try? JSONEncoder().encode(layout) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written whole or not at all, so a crash can't leave half a layout.
        try? data.write(to: file, options: .atomic)
    }

    func remove(_ workspace: String) {
        guard let file = file(for: workspace) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// The host makes workspace IDs itself, but an ID must never be able to name a file somewhere else.
    private func file(for workspace: String) -> URL? {
        guard !workspace.isEmpty, !workspace.contains("/"), !workspace.hasPrefix(".") else { return nil }
        return directory.appending(path: "\(workspace).json")
    }
}
```

A file for each workspace means saving one layout never rewrites another, and dropping a closed workspace's layout is deleting a file. The folders stay in defaults, where they already are. Layouts change far more often, and a file can be read by `cat` when you want to know what the host thinks.

### Serving a client

`MosaicCore/HostConnection.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// The host's side of one attached client.
public enum HostConnection {

    /// Serves a client until either side closes the transport.
    public static func serve(_ transport: any Transport, host: WorkspaceHost, role: Role) async {
        do {
            // Nothing is answered before a hello.
            guard let first = try await transport.receive(),
                  case .request(let id, .hello(let hello)) = try Frame(first) else {
                await transport.close()
                return
            }
            guard hello.version == MosaicWire.version else {
                let refusal = Response.failure(.unsupportedVersion(hostVersion: MosaicWire.version))
                try await transport.send(Frame.response(id: id, body: refusal).encoded())
                await transport.close()
                return
            }

            let (client, welcome, events) = await host.attach(as: role)
            try await transport.send(Frame.response(id: id, body: .welcome(welcome)).encoded())

            await withTaskGroup(of: Void.self) { connection in
                connection.addTask {
                    for await event in events {
                        guard let data = try? Frame.event(event).encoded(), (try? await transport.send(data)) != nil else { return }
                    }
                }
                connection.addTask {
                    await withTaskGroup(of: Void.self) { requests in
                        while let data = try? await transport.receive() {
                            guard case .request(let id, let body) = try? Frame(data) else { continue }
                            // Each request gets its own task, so a slow read doesn't hold up a listing.
                            requests.addTask {
                                let response = await answer(body, host: host, role: role, client: client)
                                guard let data = try? Frame.response(id: id, body: response).encoded() else { return }
                                try? await transport.send(data)
                            }
                        }
                    }
                }
                // Whichever ends first, the connection is over. Closing the transport is what frees the other.
                await connection.next()
                connection.cancelAll()
                await transport.close()
            }
        } catch {
            await transport.close()
        }
    }

    private static func answer(_ request: Request, host: WorkspaceHost, role: Role, client: UUID) async -> Response {
        do {
            switch request {
            case .hello:
                return .failure(.unexpected)
            case .list(let workspace, let path):
                return .entries(try await host.list(path, in: workspace))
            case .read(let workspace, let path, let offset, let length):
                return .chunk(try await host.read(path, in: workspace, offset: offset, length: length))
            case .open(let location):
                // A path on the host's disk is only taken from a client on the host's own machine.
                guard role == .owner else { return .failure(.notAllowed) }
                return .workspace(try await host.open(location))
            case .close(let workspace):
                try await host.close(workspace)
                return .done
            case .reopen(let workspace):
                return .workspace(try await host.reopen(workspace))
            case .arrange(let workspace, let data, let revision):
                let (layout, accepted) = try await host.arrange(workspace, data: data, basedOn: revision, by: client)
                return .layout(layout, accepted: accepted)
            }
        } catch let error as HostError {
            return .failure(error)
        } catch {
            return .failure(.unreadable)
        }
    }
}
```

What to notice:

- **The welcome is sent before the event task starts.** Events that happen in between wait in the stream. So a client always sees the snapshot first and then every change after it, in order.
- **`role` is an argument, not something the client says.** Whoever accepted the connection knows how it arrived. A client can't promote itself. `answer` is where a role is turned into a refusal.
- **Teardown closes the transport, and doesn't rely on cancellation.** Cancelling a Swift task doesn't necessarily interrupt a read that is waiting inside another runtime. Closing the connection always does. The task group would otherwise wait forever for the child that is stuck in `receive()`.
- **Errors become values.** `answer` never throws. A failed request is a `.failure` response to that one request, and the connection carries on.

### Verify

Move the `Scratch` helper from `MosaicKitTests/WorkspaceTests.swift` into `MosaicCoreTests`, and test the host on its own: open a scratch folder, `attach(as: .guest)`, and check the welcome lists it with a nil `location`. Then write a file into the folder and expect a `.changed` event from the stream within a second. That one test covers the watcher, the actor and the publishing.

```sh
swift test --package-path app/MosaicCore
```

`HostConnection` needs a transport to test, which is the next step.

---

## Step 4 — Attach in the same process

Before any network exists, build the simplest transport there can be, and the client half that will later run over a socket and over Iroh unchanged.

### A pipe

`MosaicCore/PipeTransport.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// Two ends of a connection inside one process.
public struct PipeTransport: Transport {
    private let incoming: AsyncStream<Data>
    private let outgoing: AsyncStream<Data>.Continuation
    private let closeIncoming: AsyncStream<Data>.Continuation

    public static func pair() -> (PipeTransport, PipeTransport) {
        let (aStream, aContinuation) = AsyncStream<Data>.makeStream()
        let (bStream, bContinuation) = AsyncStream<Data>.makeStream()
        return (
            PipeTransport(incoming: aStream, outgoing: bContinuation, closeIncoming: aContinuation),
            PipeTransport(incoming: bStream, outgoing: aContinuation, closeIncoming: bContinuation)
        )
    }

    public func send(_ frame: Data) async throws {
        if case .terminated = outgoing.yield(frame) { throw TransportError.closed }
    }

    public func receive() async throws -> Data? {
        var iterator = incoming.makeAsyncIterator()
        return await iterator.next()
    }

    public func close() async {
        outgoing.finish()
        closeIncoming.finish()
    }
}
```

Each end's `outgoing` is the other end's `incoming`. `close` finishes both streams, which is what makes a waiting `receive()` return nil on both sides.

The pipe still carries encoded frames, even though both ends could share objects. That is on purpose. With one path, the app you use every day on the Mac exercises the same encoding, ordering and error handling the phone depends on. A bug in the protocol shows up at your desk, not three weeks later on a train. The cost is a JSON encode per request, which is nothing beside the disk read it asks for.

### The client half

`MosaicCore/Session.swift`, the empty file that was waiting for it (**verified**):

```swift
import Foundation
import MosaicProtocol
import Observation

public enum SessionError: Error {
    case detached
}

/// A `Session` that talks to its host over a transport.
@MainActor
@Observable
public final class HostSession: Session {
    public private(set) var status: SessionStatus = .detached
    public private(set) var hostName = ""
    public private(set) var workspaces: [WorkspaceInfo] = []
    public private(set) var recents: [WorkspaceInfo] = []
    public nonisolated let events: AsyncStream<Event>

    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let eventsContinuation: AsyncStream<Event>.Continuation
    @ObservationIgnored private var transport: (any Transport)?
    @ObservationIgnored private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    @ObservationIgnored private var nextID: UInt64 = 0
    /// Goes up with each attach, so a receive loop from an earlier one can tell it has been replaced.
    @ObservationIgnored private var attachment = 0
    @ObservationIgnored private var receiving: Task<Void, Never>?

    public init(deviceName: String) {
        self.deviceName = deviceName
        (events, eventsContinuation) = AsyncStream<Event>.makeStream()
    }

    // MARK: Attaching

    /// Says hello over a fresh transport and takes the host's snapshot, which it also returns. Replaces any
    /// earlier attachment.
    @discardableResult
    public func attach(over transport: any Transport) async throws -> Welcome {
        detach()
        attachment += 1
        self.transport = transport
        status = .attaching

        let attachment = attachment
        receiving = Task { await receive(from: transport, attachment: attachment) }

        do {
            guard case .welcome(let welcome) = try await send(.hello(Hello(deviceName: deviceName))) else {
                throw HostError.unexpected
            }
            hostName = welcome.hostName
            workspaces = welcome.workspaces
            recents = welcome.recents
            status = .attached
            return welcome
        } catch {
            if attachment == self.attachment { detach() }
            throw error
        }
    }

    /// Returns once the current attachment has ended, however it ended.
    public func detached() async {
        await receiving?.value
    }

    public func detach() {
        guard let transport else { return }
        self.transport = nil
        status = .detached
        Task { await transport.close() }
        let waiting = pending
        pending = [:]
        for continuation in waiting.values {
            continuation.resume(throwing: SessionError.detached)
        }
    }

    // MARK: Requests

    public func list(_ path: String, in workspace: String) async throws -> [FileEntry] {
        guard case .entries(let entries) = try await send(.list(workspace: workspace, path: path)) else {
            throw HostError.unexpected
        }
        return entries
    }

    public func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk {
        let request = Request.read(workspace: workspace, path: path, offset: offset, length: length)
        guard case .chunk(let chunk) = try await send(request) else { throw HostError.unexpected }
        return chunk
    }

    @discardableResult
    public func open(_ location: String) async throws -> WorkspaceInfo {
        guard case .workspace(let info) = try await send(.open(location: location)) else { throw HostError.unexpected }
        return info
    }

    public func close(_ workspace: String) async throws {
        _ = try await send(.close(workspace: workspace))
    }

    @discardableResult
    public func reopen(_ workspace: String) async throws -> WorkspaceInfo {
        guard case .workspace(let info) = try await send(.reopen(workspace: workspace)) else { throw HostError.unexpected }
        return info
    }

    public func arrange(
        _ data: Data, for workspace: String, basedOn revision: Int
    ) async throws -> (layout: Layout, accepted: Bool) {
        let request = Request.arrange(workspace: workspace, data: data, basedOn: revision)
        guard case .layout(let layout, let accepted) = try await send(request) else { throw HostError.unexpected }
        return (layout, accepted)
    }

    private func send(_ request: Request) async throws -> Response {
        guard let transport else { throw SessionError.detached }
        nextID += 1
        let id = nextID
        let data = try Frame.request(id: id, body: request).encoded()

        let response = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do {
                    try await transport.send(data)
                } catch {
                    pending.removeValue(forKey: id)?.resume(throwing: error)
                }
            }
        }
        if case .failure(let error) = response { throw error }
        return response
    }

    // MARK: Receiving

    private func receive(from transport: any Transport, attachment: Int) async {
        while let data = try? await transport.receive() {
            guard attachment == self.attachment, let frame = try? Frame(data) else { continue }
            switch frame {
            case .response(let id, let body):
                pending.removeValue(forKey: id)?.resume(returning: body)
            case .event(let event):
                if case .workspaces(let workspaces) = event { self.workspaces = workspaces }
                if case .recents(let recents) = event { self.recents = recents }
                eventsContinuation.yield(event)
            case .request:
                break
            }
        }
        if attachment == self.attachment { detach() }
    }
}
```

This is the trickiest file in the guide, so take it slowly:

- **`pending` is how a request waits for its answer.** `send` parks the caller on a continuation filed under the request's ID. The receive loop, which is the only reader of the transport, finds the continuation by the ID on each response and resumes it. Many callers can be parked at once.
- **Every continuation must be resumed exactly once.** There are three ways out: the response arrives, the send fails, or the session detaches. Each one removes the continuation from `pending` before resuming it, so no two can both fire. A continuation that is never resumed leaks its caller forever, which is why `detach` fails everything still waiting.
- **The whole class is on the main actor.** That is what makes `pending` safe without a lock: `send`, the receive loop and `detach` can't run at the same instant. The network waits happen inside `transport.send` and `transport.receive`, off the main actor.
- **`attachment` guards against the past.** After a reattach, the old receive loop may still deliver one last frame or notice its transport closing. Comparing its number with the current one stops it from touching the new attachment.
- **One session object outlives many attachments.** Views hold on to the session. Reconnecting swaps the transport underneath them.
- **`attach` hands back the welcome.** The layouts in it aren't kept by the session, so the caller has to take them. Code that runs straight after `attach` returns, with no `await` in between, runs before any event that followed the welcome, because both are on the main actor and the event's consumer hasn't had a turn yet. Step 6 relies on that order.

### Verify

`MosaicCoreTests/AttachTests.swift` (**verified**):

```swift
@MainActor
@Suite struct AttachTests {

    @Test func aNewerClientIsRefused() async throws {
        let host = WorkspaceHost(name: "Test Mac")
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: .guest) }
        try await client.send(Frame.request(id: 1, body: .hello(Hello(version: 99, deviceName: "Future"))).encoded())
        let reply = try Frame(#require(try await client.receive()))
        guard case .response(1, .failure(.unsupportedVersion(hostVersion: MosaicWire.version))) = reply else {
            Issue.record("expected a refusal, got \(reply)")
            return
        }
    }
}
```

That one talks raw frames, which is worth doing once to see the protocol with nothing in the way. Write the rest through `HostSession`. Each of these passed in the scratch build:

| Test | Steps | Expect |
|---|---|---|
| Attach, list, read, hear changes | Open a scratch folder with one file. Serve one end of a pipe as `.guest`. Attach a session to the other. | `status == .attached`. The workspace is listed with a nil `location`. `list("")` returns the file. `read` with `offset: 1, length: 3` returns the middle bytes and the full size. `list` in workspace `"nope"` throws `HostError.noSuchWorkspace`. `list("../..")` throws `.invalidPath`. After `host.noteChanges`, the session's `events` yields `.changed`. After `detach()`, a request throws `SessionError`. |
| A host that goes away | Attach, then `await server.close()`. | The session's status becomes `.detached` on its own. |
| The host takes a change made from its own layout | Attach an owner and a guest. The owner arranges the workspace from revision 0. The guest then arranges from 0, and again from 1. | The owner's is accepted as revision 1, and the guest hears of it as an event. The guest's first try comes back `accepted == false` carrying the owner's layout. Its second is accepted as revision 2, and that is the only layout event the owner ever receives. Data over `maxLayoutBytes` throws `.tooLarge`. |
| Layouts outlive the host and go with their workspace | Give the host a `LayoutStore` in a scratch folder and a `UserDefaults(suiteName:)` made for the test. Arrange twice. Make a second host over the same two. Close the workspace, reopen it, make a third host. | The second host's welcome has the layout at revision 2. After closing, the workspace is first among the recents. Reopened, it has the same ID and no layout. |
| Only an owner opens a folder | Attach an owner and a guest. | The guest's `open` throws `.notAllowed`. The owner's `open` of a missing folder throws `.invalidPath`. Opened, both clients list the workspace, the guest with a nil `location`. Opening it again returns the same ID. The guest may `close` it and `reopen` it. |

Events arrive a moment after the request that caused them returns, and `.workspaces` and `.recents` arrive as two events. Wait for the state you expect in a loop with a limit: a test that checks straight away passes on most runs and fails on some. The scratch build's first version did.

```sh
swift test --package-path app/MosaicCore
```

---

## Step 5 — Put the apps on the session

Now the apps stop reading the disk themselves. This is the step with the most edits and the least to show for it: when you finish, Mosaic on the Mac and on the phone should behave exactly as before. That sameness is the test.

The blocks here are **sketches**. The viewer work in your tree (`FileView`, `OpenFile`, `inspect`) is still moving, so the names below are as they stood when this was written.

### A mirror for remote files

A viewer is handed `OpenFile.url`, a file on disk. For the Mac's own folders that is the real file. For a remote host there is no file here, so the client keeps a **mirror**: a folder in Caches where copies land, at the same relative paths as in the workspace. A remote workspace's `root` is its mirror's root, and `url(for:)` works unchanged. A Markdown file's relative link to a picture resolves to the right place in the mirror for free.

`MosaicCore/FileMirror.swift` (**verified**, including a three-chunk file fetched through a session):

```swift
import Foundation
import MosaicProtocol

/// A host's files, copied to this device as they are opened, so a viewer can be handed a file on disk.
///
/// The copies sit at the same paths under `root` as the files do in the workspace, so one file's link to
/// another leads to the right place here too.
public actor FileMirror {
    public nonisolated let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Where a file's copy is, or will be once it is fetched.
    public nonisolated func url(for path: String) -> URL? {
        WorkspacePath.url(for: path, in: root)
    }

    /// Makes sure there is a copy of a file, and says where it is.
    /// - Parameter read: Asks the host for part of the file.
    public func fetch(
        _ path: String, limit: Int64 = 256 << 20,
        read: @Sendable (_ offset: Int64, _ length: Int) async throws -> FileChunk
    ) async throws -> URL {
        guard let destination = url(for: path) else { throw HostError.invalidPath }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path(percentEncoded: false)) { return destination }

        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written beside where it will go and moved into place whole, so a viewer never sees half a file.
        let partial = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        files.createFile(atPath: partial.path(percentEncoded: false), contents: nil)
        defer { try? files.removeItem(at: partial) }

        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while true {
            let chunk = try await read(offset, MosaicWire.maxChunkBytes)
            guard chunk.size <= limit else { throw HostError.tooLarge }
            try handle.write(contentsOf: chunk.data)
            offset += Int64(chunk.data.count)
            if chunk.data.isEmpty || offset >= chunk.size { break }
        }
        _ = try files.replaceItemAt(destination, withItemAt: partial)
        return destination
    }

    /// Drops the copies of the files directly inside a folder, after the host says something in it changed.
    public func forget(directlyIn folder: String) {
        guard let url = url(for: folder),
              let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true {
            try? FileManager.default.removeItem(at: item)
        }
    }

    public func forgetAll() {
        try? FileManager.default.removeItem(at: root)
    }
}
```

Staleness is handled bluntly. A `.changed` event for a folder forgets the copies in it, and a rescan (which every reattach is) forgets them all. That is correct and wasteful. It is also the seed of reading without the host, which is why smarter checking is under What's next and not here.

### WorkspaceFiles reads through a session

| Member | Today | After |
|---|---|---|
| `init` | `init(folder: WorkspaceFolder)` | `init(info: WorkspaceInfo, session: any Session, mirror: FileMirror?)`. The mirror is nil for a workspace the session's host owns locally. |
| `root` | Found from the folder's bookmark | With a `location`: `URL(filePath: location)`. Without: the mirror's root. |
| `name` | `folder.name` | `info.name` |
| `url(for:)` | Resolves against `root` | Unchanged |
| `listEntries(in:)` | Reads the disk | `try await session.list(path, in: id)`, and keeps the answer in a `listings: [String: [FileEntry]]` |
| `entries(in:)`, the synchronous one the breadcrumb menus call | Reads the disk | Returns `listings[path]`. When there is none, returns nil and starts a `listEntries` so the next opening of the menu has it. |
| `exists(_:)`, which pane titles call | Reads the disk | Looks for the path in `listings[parent]`. When the parent hasn't been listed, answers true, so a title doesn't flash a missing icon. |
| `materialize(_:)` | New | With a `location`: returns `url(for:)`. Without: `mirror.fetch(path) { try await session.read(path, in: id, offset: $0, length: $1) }` |
| `inspect(_:)` | `FileInfo.inspect(url)` | Calls `materialize(path)` first, then does what it does today on the URL it gets back |
| `noteChanges(in:rescan:)` | Called by its own watcher | Called by `AppState` when the session reports `.changed`. Also clears `listings` for those folders and calls `mirror.forget(directlyIn:)`. On rescan, clears everything and calls `mirror.forgetAll()`. |
| `folder`, `access`, `pickedAccess`, `watcher`, `locate()`, `close()` | Here | Gone. They moved into the host in step 3. |

`FileView` needs no change beyond what `inspect` now does: by the time it builds an `OpenFile`, the file is at `files.url(for: path)` either way.

One loose end to leave loose: a Markdown file's pictures. `MarkdownViewer.image` returns `files.url(for:)` synchronously, and for a remote workspace nothing has fetched that picture yet. The fix is to materialize each referenced picture after the document loads and bump the folder's revision when one lands. It only matters on the phone, so it can wait for step 10.

### AppState owns a host

`AppState` gains a local host and a session attached to it over a pipe. The layout is still the window's own in this step. Step 6 changes that.

```swift
// Sketch.
let host: WorkspaceHost
let session = HostSession(deviceName: deviceName)

// In init. UserDefaults isn't Sendable, and AppState keeps `defaults` too.
nonisolated(unsafe) let shared = defaults
host = WorkspaceHost(name: deviceName, defaults: shared)

private func attachLocal() async {
    let (client, server) = PipeTransport.pair()
    Task { await HostConnection.serve(server, host: host, role: .owner) }
    guard let welcome = try? await session.attach(over: client) else { return }
    reconcile(welcome.workspaces)
    for await event in session.events {
        switch event {
        case .workspaces(let infos):
            reconcile(infos)
        case .changed(let workspace, let folders, let rescan):
            workspaces[workspace]?.noteChanges(in: Set(folders), rescan: rescan)
        case .recents, .layout:
            break
        }
    }
}

/// Makes the window's workspaces match what the host says is open.
private func reconcile(_ infos: [WorkspaceInfo]) {
    let open = Set(infos.map(\.id))
    for id in workspaces.keys where !open.contains(id) {
        workspaces[id] = nil
        panes.removeWorkspace(id)
    }
    for info in infos where workspaces[info.id] == nil {
        workspaces[info.id] = WorkspaceFiles(info: info, session: session, mirror: nil)
        // A workspace the saved layout already knows keeps its tabs.
        if !panes.workspaces.contains(where: { $0.id == info.id }) {
            panes.addWorkspace(info.id)
            panes.open(.folder(WorkspacePath.root))
        }
    }
}
```

The other methods turn into requests to the host:

| Method | Becomes |
|---|---|
| `openWorkspace(at:)` | `Task { try? await session.open(picked.path(percentEncoded: false)) }`. The workspace appears when the `.workspaces` event arrives and `reconcile` runs. Selecting it moves into `reconcile`. |
| `closeWorkspace(_:)` | `Task { try? await session.close(id) }` |
| `recentWorkspaces` | Gone. Views read `session.recents`, which is observable and kept current. |
| `reopenWorkspace(_:)` | Takes an ID, and is `Task { try? await session.reopen(id) }`. |
| `saveWorkspaces()` | Deleted. The host saves its own folders. |

This is the pattern for every action from here on: **ask the host, then render what the host says.** `AppState` never adds a workspace to its own list. It asks, and the list changes when the host reports back. The window can't drift from the truth, and every other client sees exactly what this one sees.

Two ripples to expect:

- `AppState.init` drops saved layouts for workspaces that have no folder. It can't know that any more until the first welcome, so that pruning moves to the first `reconcile`.
- `AppState.preview` and several tests open a folder and immediately open panes in it. Opening is now asynchronous, so those need to wait for the workspace to appear. An `async` factory that awaits the first `reconcile` is the least invasive fix.

### Verify

```sh
make test
make run
make build-ios
```

On the Mac: the same workspaces and tabs come back as before the change. Add a file in Finder and the folder view updates. Rename an open workspace's folder in Finder and it is found again. Open and close a workspace, quit, relaunch, and the recents are right. If all of that holds, commit.

---

## Step 6 — Share the layout

Until now each client has arranged its own tabs and panes and saved them itself. This step gives the arrangement to the host, so every client shows the same one, while each still keeps its own selection and focus.

It takes three pieces. PaneKit learns to say which part of a workspace is the arrangement, and to take somebody else's arrangement without losing its own place. MosaicCore gets the piece that offers changes to the host and hears of other clients'. And `AppState` connects the two.

### Which part is shared

`PaneState` holds both kinds of thing in the same structs: a tab's panes sit beside its `focusedPaneID`. Pulling them apart into separate types would touch every method in `PaneTab`, since nearly all of them move the focus as they rearrange. So the model stays as it is, and the line is drawn at the edge: a `shared` value that blanks what is this client's own, and an `adopt` that takes a `shared` value from elsewhere and fills this client's own back in.

Add to the bottom of `PaneKit/Model/PaneTab.swift` (**verified** against a copy of your model files as they are today). It has to be in this file: `anchorPaneID` is private, and several of the others can only be set here.

```swift
// MARK: Sharing a tab between clients

extension PaneTab {

    /// The tab as every client has it: its panes and what each shows, how the split divides, and which panes
    /// float and where.
    ///
    /// Left out is how one client is looking at it: the focused pane, an expanded pane, which floating panes
    /// are minimized, and which of them is in front. Two clients whose tabs have equal `shared` values show
    /// the same arrangement, however differently each is looking at it.
    public var shared: PaneTab {
        var tab = self
        tab.focusedPaneID = nil
        tab.expandedPaneID = nil
        tab.anchorPaneID = nil
        // Listed in the order the panes were opened, which is the same for every client.
        tab.floats = panes.compactMap { pane in
            float(pane.id).map { PaneFloat(id: $0.id, frame: $0.frame) }
        }
        return tab
    }

    /// Takes an arrangement another client made, and keeps how this client was looking at the tab wherever
    /// that still applies.
    /// - Parameter arrangement: The other client's tab, as its `shared` gave it.
    public mutating func adopt(_ arrangement: PaneTab) {
        let mine = self
        self = arrangement.shared

        // A floating pane this client already had keeps its place in the pile, and stays put away if it was.
        // One that is new here goes in front.
        var pile = mine.floats.compactMap { old -> PaneFloat? in
            guard var float = float(old.id) else { return nil }
            float.isMinimized = old.isMinimized
            return float
        }
        for float in floats where mine.float(float.id) == nil {
            pile.insert(float, at: pile.lastIndex { !$0.isMinimized }.map { $0 + 1 } ?? 0)
        }
        floats = pile

        // Focus stays where it was. When that pane is gone, focus goes to the pane before it in the split, or
        // the one after, which is where closing the pane here would have sent it.
        if let focused = mine.focusedPaneID, pane(focused) != nil {
            focusedPaneID = focused
        } else {
            let order = mine.orderedPaneIDs
            let position = mine.focusedPaneID.flatMap(order.firstIndex) ?? 0
            let tiled = tiledPaneIDs
            focusedPaneID = order[..<position].last(where: tiled.contains)
                ?? order[position...].first(where: tiled.contains)
                ?? tiled.first
        }
        if let anchor = mine.anchorPaneID, tiledPaneIDs.contains(anchor) {
            anchorPaneID = anchor
        }
        if let expanded = mine.expandedPaneID, pane(expanded) != nil, canExpand(expanded) {
            expandedPaneID = expanded
        }
    }
}
```

And to the bottom of `PaneKit/Model/Workspace.swift` (**verified**):

```swift
// MARK: Sharing a workspace between clients

extension Workspace {

    /// The workspace as every client has it: its tabs in order, each as its own `shared` gives it. Which tab
    /// is selected is left out, since each client chooses its own.
    public var shared: Workspace {
        var workspace = self
        workspace.tabs = tabs.map(\.shared)
        workspace.selectedTabID = nil
        return workspace
    }

    /// Takes the tabs another client arranged, and keeps this client's selected tab and how it was looking
    /// at each tab.
    /// - Parameter arrangement: The other client's workspace, as its `shared` gave it.
    public mutating func adopt(_ arrangement: Workspace) {
        let mine = self
        tabs = arrangement.tabs.map { incoming in
            var tab = mine.tab(incoming.id) ?? incoming
            tab.adopt(incoming)
            return tab
        }
        if let selected = mine.selectedTabID, tab(selected) != nil { return }
        // The selected tab was closed somewhere else. As when it is closed here, the tab before it is next.
        let position = mine.tabs.firstIndex { $0.id == mine.selectedTabID } ?? 0
        let remains: (PaneTab<Route>) -> Bool = { [tabs] old in tabs.contains { $0.id == old.id } }
        selectedTabID = (mine.tabs[..<position].last(where: remains) ?? mine.tabs[position...].first(where: remains) ?? tabs.first)?.id
    }
}
```

What to notice:

- **Focusing never changes `shared`.** That is the property everything else rests on, and it needs the floating panes handled with care. Focusing a floating pane moves it to the end of `floats`, which is how it comes to the front, and minimizing one moves it too. So `shared` lists them in the order their panes were opened, which no amount of looking changes, and clears `isMinimized`.
- **`adopt` starts from the other client's tab and puts this client's view back.** Assigning `self = arrangement.shared` takes everything, and the rest of the function restores four things from `mine`: the pile of floating panes, the focus, the anchor and the expansion. Each is restored only if it still makes sense, since the pane it names may be gone.
- **Lost focus goes where closing the pane here would have sent it.** `closePane` moves focus to the pane before the closed one in the split. `adopt` does the same when the focused pane was closed on another device, so the two cases feel alike.
- **A tab this client has never seen gets a focus.** `mine.tab(incoming.id) ?? incoming` adopts a new tab into itself. It arrives with nothing focused, the fallback picks the first pane of the split, and so the tab is ready to show the first time you select it.
- **Nothing here is encoded specially.** `PaneTab` and `Workspace` are already `Codable`, and they write an optional that is nil by leaving its key out. So a `shared` value encodes without the focus and the selection, and decodes back to an equal value.

`PaneKitTests/PaneSharingTests.swift` (**verified**), with the test that pins the first point down:

```swift
import CoreGraphics
import Foundation
import Testing

@testable import PaneKit

@Suite struct PaneSharingTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// A tab with panes "a", "b" and "c" side by side, and "c" focused.
    func threePanes() -> PaneTab<String> {
        var tab = PaneTab<String>(route: "a")
        tab.addPane("b")
        tab.addPane("c")
        return tab
    }

    func id(_ route: String, in tab: PaneTab<String>) throws -> UUID {
        try #require(tab.panes.first { $0.route == route }?.id)
    }

    @Test func lookingAtATabDoesNotRearrangeIt() throws {
        var tab = threePanes()
        let (a, b, c) = (try id("a", in: tab), try id("b", in: tab), try id("c", in: tab))
        tab.floatPane(c, in: bounds)
        tab.addPane("d")
        let d = try id("d", in: tab)
        tab.floatPane(d, in: bounds)
        let shared = tab.shared

        tab.focus(a)
        #expect(tab.shared == shared)
        tab.toggleExpanded(b)
        #expect(tab.expandedPaneID == b && tab.shared == shared)
        // Focusing a floating pane brings it to the front, and minimizing one moves it in the list.
        tab.focus(c)
        #expect(tab.floats.map(\.id) == [d, c] && tab.shared == shared)
        tab.minimizePane(d)
        tab.minimizePane(c)
        #expect(tab.minimizedPanes.count == 2 && tab.shared == shared)
        tab.focus(d)
        tab.focusNeighbor(.left, in: bounds)
        #expect(tab.shared == shared)

        // Each of these is a change to the arrangement.
        var changed = tab
        changed.setFloatFrame(CGRect(x: 10, y: 10, width: 300, height: 300), of: c, in: bounds)
        #expect(changed.shared != shared)
        changed = tab
        changed.dockPane(c)
        #expect(changed.shared != shared)
        changed = tab
        changed.updateHistory(of: a) { $0.push("elsewhere") }
        #expect(changed.shared != shared)
        changed = tab
        changed.closePane(b)
        #expect(changed.shared != shared)
        changed = tab
        changed.customTitle = "Notes"
        #expect(changed.shared != shared)
    }
}
```

Five more, each of which passed:

| Test | What it pins down |
|---|---|
| `adoptingKeepsHowThisClientWasLooking` | The phone has pane b focused and expanded. The Mac adds a fourth pane and navigates the first. After the phone adopts, its `shared` equals the Mac's, b is still focused and expanded, and the first pane shows the new route. The Mac adopting the phone's `shared` back changes nothing at all. |
| `focusMovesOnWhenItsPaneIsClosedElsewhere` | The phone's focused pane is closed on the Mac: focus lands on the pane before it. Closing the last pane leaves an empty tab with no focus. |
| `eachClientPutsAwayItsOwnFloatingPanes` | A pane floated and minimized on one Mac floats on the other, not minimized. Minimized there, it stays minimized through a later adopt that moves its frame. A pane that starts floating elsewhere arrives in front. Docked elsewhere, it stops floating here. |
| `eachClientKeepsItsOwnSelectedTab` | A tab added on the Mac appears on the phone without being selected, and has a focused pane. When the phone's selected tab is closed on the Mac, the phone selects the tab that was before it. |
| `aSharedWorkspaceCrossesTheWire` | The JSON of a `shared` workspace contains no `focusedPaneID`, `selectedTabID` or `anchorPaneID`. Decoded and adopted into an empty workspace, it gives an equal `shared` and a selected tab with a focused pane. |

### Keeping in step with the host

`MosaicCore/LayoutSync.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// Keeps this client's arrangement of each workspace and the host's the same.
///
/// A change made here is offered to the host, which takes it only if nobody else changed that workspace
/// first. When somebody did, theirs replaces this client's.
@MainActor
public final class LayoutSync {
    private let session: any Session
    private let adopt: (_ workspace: String, _ data: Data) -> Void
    /// What the host last said each workspace's layout is.
    private var known: [String: Layout] = [:]
    /// What this client has changed a workspace's layout to, until the host has answered.
    private var wanted: [String: Data] = [:]
    private var sending: Set<String> = []

    /// - Parameter adopt: Called when the host's layout for a workspace replaces this client's.
    public init(session: any Session, adopt: @escaping (_ workspace: String, _ data: Data) -> Void) {
        self.session = session
        self.adopt = adopt
    }

    /// The revision of a workspace's layout this client has, or zero when the host has none.
    public func revision(of workspace: String) -> Int {
        known[workspace]?.revision ?? 0
    }

    /// Starts again from the host's snapshot, after attaching. A change this client made while it was
    /// detached is dropped.
    public func reset(to layouts: [String: Layout]) {
        wanted = [:]
        known = layouts
        for (workspace, layout) in layouts {
            adopt(workspace, layout.data)
        }
    }

    /// A change another client made, as the session's events reported it.
    public func note(_ layout: Layout, for workspace: String) {
        guard layout.revision > revision(of: workspace) else { return }
        known[workspace] = layout
        // Whatever this client was about to offer was made from a layout that is no longer the host's.
        wanted[workspace] = nil
        adopt(workspace, layout.data)
    }

    /// Forgets the workspaces that are no longer open.
    public func keep(only workspaces: Set<String>) {
        known = known.filter { workspaces.contains($0.key) }
        wanted = wanted.filter { workspaces.contains($0.key) }
    }

    /// This client's arrangement of a workspace, after a change here.
    public func offer(_ data: Data, for workspace: String) {
        guard data != known[workspace]?.data else {
            wanted[workspace] = nil
            return
        }
        wanted[workspace] = data
        // One request at a time for each workspace. Changes made while it is out are sent as one, after it.
        guard sending.insert(workspace).inserted else { return }
        Task { await send(workspace) }
    }

    private func send(_ workspace: String) async {
        defer { sending.remove(workspace) }
        while let data = wanted[workspace] {
            guard let (layout, accepted) = try? await session.arrange(data, for: workspace, basedOn: revision(of: workspace)) else {
                // Detached, or the workspace has closed. The next snapshot settles it.
                wanted[workspace] = nil
                return
            }
            if wanted[workspace] == data {
                wanted[workspace] = nil
            }
            // An event may have brought the same layout already.
            guard layout.revision > revision(of: workspace) else { continue }
            known[workspace] = layout
            if !accepted {
                wanted[workspace] = nil
                adopt(workspace, layout.data)
            }
        }
    }
}
```

What to notice:

- **It deals in bytes.** It has no idea what a layout is, which keeps it in MosaicCore and lets a test drive it with strings.
- **One request at a time for each workspace.** Dragging a divider changes the layout sixty times a second. `offer` only records the newest state in `wanted` while a request is out, and the loop in `send` picks up whatever is there when the answer comes back. The round trip sets the pace, with no timer, and nothing in between is sent.
- **Three ways a layout arrives from the host, and one rule.** The snapshot after attaching (`reset`), another client's change (`note`), and the answer to a request this client lost (`send`). In each, the host's layout replaces this client's, and anything not yet sent is dropped, because it was made from a layout that is no longer the host's.
- **`layout.revision > revision(of:)` appears twice.** A lost request's answer and the event for the same change can arrive in either order. Whichever comes second is ignored.
- **A request that fails clears `wanted`.** The client is detached or the workspace has closed. In both cases the next snapshot or event settles what the layout is.

The tests need two clients on one host. The fixture, in `MosaicCoreTests/LayoutTests.swift` (**verified**), can also replace the setup in step 4's layout tests:

```swift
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
```

```swift
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LayoutTests {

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
}
```

`UserDefaults.standard.removePersistentDomain(forName:)` is how a test removes the suite it made. The fixture doesn't keep the `UserDefaults` it gives the host, for the `Sendable` reason from step 3.

### AppState joins them

First give the host somewhere to keep layouts. In `AppState.init`, the host from step 5 becomes `WorkspaceHost(name: deviceName, defaults: shared, layouts: LayoutStore(directory: URL.applicationSupportDirectory.appending(path: "Mosaic/layouts")))`. Tests pass nil and keep them in memory.

Then the wiring (**sketch**):

```swift
// Sketch.
private lazy var layouts = LayoutSync(session: session) { [weak self] workspace, data in
    self?.adopt(data, for: workspace)
}

/// Each workspace's arrangement as it was last offered to the host or adopted from it.
private var settled: [String: Workspace<Route>] = [:]

/// Called from AppRoot whenever `panes.state` changes, where `savePanes()` is called today.
func panesChanged() {
    for workspace in panes.state.workspaces where workspaces[workspace.id] != nil {
        let shared = workspace.shared
        guard shared != settled[workspace.id] else { continue }
        // A workspace nobody has arranged isn't claimed with an empty layout by a client that merely sees it.
        if shared.tabs.isEmpty, layouts.revision(of: workspace.id) == 0 { continue }
        guard let data = try? JSONEncoder().encode(shared) else { continue }
        settled[workspace.id] = shared
        layouts.offer(data, for: workspace.id)
    }
    savePanes()
}

private func adopt(_ data: Data, for id: String) {
    guard let arrangement = try? JSONDecoder().decode(Workspace<Route>.self, from: data),
          let index = panes.state.workspaces.firstIndex(where: { $0.id == id }) else { return }
    panes.state.workspaces[index].adopt(arrangement)
    settled[id] = panes.state.workspaces[index].shared
}

/// Straight after `session.attach` returns, with no `await` in between.
private func attached(_ welcome: Welcome) {
    reconcile(welcome.workspaces)
    settled = [:]
    layouts.reset(to: welcome.layouts)
    // Offers what the host has no layout for yet.
    panesChanged()
}
```

And in the event loop: `case .layout(let workspace, let layout): layouts.note(layout, for: workspace)`. In `reconcile`, after removing closed workspaces, call `layouts.keep(only: open)` and drop their entries from `settled`.

How the pieces behave together:

- **`settled` is compared as values, not bytes.** Adopting a layout changes `panes.state`, which calls `panesChanged`, which would offer the layout straight back if it looked different. It doesn't, because `adopt` records the workspace's `shared` value and the comparison finds it equal. `LayoutSync` compares bytes as a second guard, but JSON key order isn't promised, so don't rely on that one alone.
- **`reconcile` no longer opens a folder pane in a new workspace.** It adds the empty `Workspace(id:)` and stops. If every client that sees a workspace appear gave it a first tab, they would race to offer it. The client that asked for the workspace does it: after `session.open` or `session.reopen` returns and the workspace is in `panes`, select it and open `.folder(WorkspacePath.root)`. The response and the `.workspaces` event can arrive in either order, so keep the ID that came back and do this in whichever of the two runs second.
- **A workspace nobody has arranged shows the command palette.** That is what an empty workspace already does, on every client, until someone opens something in it.
- **`savePanes()` stays.** What it saves is now this device's own: its selection and focus, and a copy of the arrangement to show in the moment before the host answers. The host's layout replaces that copy at every attach.
- **The layout you have today moves over by itself.** On the first launch after this step the host has no layouts, the window comes back from the saved `panes.state` as always, and `attached` offers each workspace's arrangement from revision 0. The host takes them. This works because the host read its folders from the same defaults keys, so the workspace IDs match.

Nothing changes in PaneKit's views or in `PaneStore`. Every action still changes `state` at once, on the main actor, with its animation. Telling the host is something that happens afterwards.

### Verify

```sh
make test
make run
```

The window comes back as you left it. Then:

```sh
ls ~/Library/Application\ Support/Mosaic/layouts
```

One `.json` file for each open workspace. Split a pane and the file's `revision` goes up by one. Click between panes and it doesn't. Close a workspace and its file goes. Quit, delete the app's `panes.state` with `defaults delete work.hungryfoolish.Mosaic panes.state`, and launch: the tabs and panes come back anyway, from the host, with the first tab selected.

You can't yet see two clients share a layout, because there is only one. Step 7 fixes that. If the above holds, commit.

---

## Step 7 — Move the host into its own process

The host has lived inside the Mac app so far, which means it stops when the app quits. This step makes it a program of its own, `mosaic-host`, that launchd starts when you log in and keeps running. The Mac app becomes a client like any other. Nothing in the protocol, the host or the session changes: the work is a third transport, a `main.swift`, and a launchd job.

### Frames over a Unix socket

A Unix socket is a file that two processes on one machine can connect through. `MosaicCore/SocketTransport.swift` (**verified**, with 50 frames of up to 147 KB sent at once from separate tasks and none interleaved):

```swift
import Foundation
import Network
import MosaicProtocol

/// Frames over a Unix socket: each one is a four-byte length, then that many bytes.
public final class SocketTransport: Transport {
    private let connection: NWConnection
    private let frames: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation

    /// Connects to the socket at `path`. Throws when nothing is listening there.
    public static func connect(to path: String) async throws -> SocketTransport {
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        let transport = SocketTransport(connection)
        try await transport.start()
        return transport
    }

    init(_ connection: NWConnection) {
        self.connection = connection
        (frames, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
    }

    /// Returns once the connection is up, and starts reading frames from it.
    func start() async throws {
        let waiter = Waiter()
        connection.stateUpdateHandler = { [continuation] state in
            switch state {
            case .ready:
                waiter.resume(with: .success(()))
            case .failed(let error), .waiting(let error):
                waiter.resume(with: .failure(error))
                continuation.finish(throwing: error)
            case .cancelled:
                waiter.resume(with: .failure(TransportError.closed))
                continuation.finish()
            default:
                break
            }
        }
        connection.start(queue: .global())
        do {
            try await waiter.value()
        } catch {
            connection.cancel()
            throw error
        }
        readHeader()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [self] data, _, _, error in
            guard let data, data.count == 4, error == nil else {
                continuation.finish(throwing: error)
                return
            }
            let length = data.reduce(0) { $0 << 8 | Int($1) }
            guard length <= MosaicWire.maxFrameBytes else {
                continuation.finish(throwing: TransportError.frameTooLarge(length))
                connection.cancel()
                return
            }
            guard length > 0 else {
                continuation.yield(Data())
                readHeader()
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { [self] body, _, _, error in
                guard let body, body.count == length, error == nil else {
                    continuation.finish(throwing: error)
                    return
                }
                continuation.yield(body)
                readHeader()
            }
        }
    }

    public func send(_ frame: Data) async throws {
        guard frame.count <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(frame.count) }
        // The length and the frame go in one write, so two tasks sending at once can't interleave.
        var packet = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
        packet.append(frame)
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error { sent.resume(throwing: error) } else { sent.resume() }
            })
        }
    }

    public func receive() async throws -> Data? {
        var iterator = frames.makeAsyncIterator()
        return try await iterator.next()
    }

    public func close() async {
        connection.cancel()
        continuation.finish()
    }
}

/// Resumes one waiting task, once, from whichever callback gets there first.
private final class Waiter: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, any Error>?
    private var continuation: CheckedContinuation<Void, any Error>?

    func resume(with result: Result<Void, any Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func value() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            defer { lock.unlock() }
            if let result {
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
            }
        }
    }
}

#if os(macOS)
/// Listens on a Unix socket and hands over each connection as a transport.
public final class SocketListener: Sendable {
    private let listener: NWListener
    public let path: String

    /// Starts listening at `path`, replacing a socket file a previous run left behind. Only this user can connect.
    public init(path: String, accept: @escaping @Sendable (SocketTransport) -> Void) async throws {
        self.path = path
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            let transport = SocketTransport(connection)
            Task {
                guard (try? await transport.start()) != nil else { return }
                accept(transport)
            }
        }
        let waiter = Waiter()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: waiter.resume(with: .success(()))
            case .failed(let error), .waiting(let error): waiter.resume(with: .failure(error))
            case .cancelled: waiter.resume(with: .failure(TransportError.closed))
            default: break
            }
        }
        listener.start(queue: .global())
        try await waiter.value()
        chmod(path, 0o600)
    }

    public func stop() {
        listener.cancel()
        unlink(path)
    }
}
#endif
```

What to notice:

- **Network.framework speaks Unix sockets.** `NWEndpoint.unix(path:)` works for a connection and, set as `requiredLocalEndpoint`, for a listener. That spares you `socket`, `bind`, `accept` and a thread to block in `read`.
- **A length, then the bytes.** A stream has no message boundaries, so each frame says how long it is. The length and the frame go to `send` as one piece of data, which is what keeps two tasks from interleaving. Step 8's `IrohTransport` frames the same way.
- **`.waiting` is treated as failure.** With nothing listening, a connection doesn't fail. It waits, in case the path appears. The caller has its own retry loop, so here waiting is an error.
- **`Waiter` resumes once.** The state handler can fire several times, and a continuation resumed twice is a crash.
- **Who may connect is decided by the file system.** The socket is set to mode 600, so only your user can open it, and the folder is made with mode 700 when the listener has to make it. That is the whole of the authentication, and it is the same trust your shell has. It is why the host below can call every client on this socket an owner.
- **The path is short on purpose.** A Unix socket's path can be at most 103 bytes. `~/Library/Application Support/Mosaic/host.sock` is under 60 for an ordinary user name.
- **The listener removes a socket file it finds.** A crash leaves one behind, and binding to an existing path fails. The cost is that a second listener on the same path takes it from the first, which the host below guards against.

One thing a later guide found the hard way and you should know before building on this: **a frame followed at once by a close can be lost.** A process that sends one frame and exits can have that frame dropped before the other side reads it. Whoever sends the last frame of a conversation should wait for the other side to hang up.

`MosaicCore/MosaicPaths.swift` (**verified**):

```swift
import Foundation

/// Where Mosaic keeps what the host owns on a Mac.
public enum MosaicPaths {
    /// `MOSAIC_SUPPORT` names another folder, for trying a host without touching the real one's.
    public static var support: URL {
        if let folder = ProcessInfo.processInfo.environment["MOSAIC_SUPPORT"] {
            return URL(filePath: folder, directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "Mosaic", directoryHint: .isDirectory)
    }

    /// The defaults the host keeps its folders in: the app's own, so nothing saved before the host moved out
    /// is lost. A trial host keeps its own.
    public static var defaultsSuite: String {
        ProcessInfo.processInfo.environment["MOSAIC_SUPPORT"] == nil ? "work.hungryfoolish.Mosaic" : "work.hungryfoolish.Mosaic.trial"
    }

    /// The socket clients on this Mac attach through. A Unix socket's path can be 103 bytes at most, which
    /// this stays well under.
    public static var hostSocket: String {
        support.appending(path: "host.sock").path(percentEncoded: false)
    }

    public static var layouts: URL {
        support.appending(path: "layouts", directoryHint: .isDirectory)
    }
}
```

The suite name repeats `APP_BUNDLE_IDENTIFIER` from `Shared.xcconfig`. A command-line program has no bundle to read it from.

### Staying attached

A client in another process has to cope with the host not being there yet, and with it going away. Add `MosaicCore/StayAttached.swift` (**verified**: started with nothing listening, attached when a listener appeared, detached when the listener's connections were closed, attached again when it came back, and stopped when cancelled):

```swift
import Foundation
import MosaicProtocol

extension HostSession {

    /// Keeps the session attached until the task is cancelled, dialing again whenever the connection is lost.
    /// - Parameters:
    ///   - longestWait: The most time between tries, once they have backed off.
    ///   - dial: Makes a fresh connection to the host.
    ///   - attached: Called with the host's snapshot after each attach, before any event that follows it.
    public func stayAttached(
        longestWait: Duration = .seconds(30),
        dial: @escaping @Sendable () async throws -> any Transport,
        attached: @escaping (Welcome) -> Void
    ) async {
        var wait = Duration.milliseconds(250)
        while !Task.isCancelled {
            do {
                let welcome = try await attach(over: dial())
                wait = .milliseconds(250)
                attached(welcome)
                // Parks here for as long as the attachment lasts. Cancelling the task ends the attachment too,
                // since nothing else would wake this up.
                await withTaskCancellationHandler {
                    await detached()
                } onCancel: {
                    Task { @MainActor in self.detach() }
                }
            } catch {
                // Not running, asleep, offline and unpaired all look the same from here. Try again later.
            }
            try? await Task.sleep(for: wait)
            wait = min(wait * 2, longestWait)
        }
        detach()
    }
}
```

There is no separate reconnect path. Connecting for the first time and recovering from a host that restarted are the same loop, and step 10 uses it again for the phone with a different `dial`. The wait doubles after each failure and resets after any success.

The cancellation handler is there because of a hang in the scratch build. Cancelling a task doesn't end an attachment, so the loop stayed parked in `detached()` for ever and the test that cancelled it never finished.

### The program

In `app/MosaicCore/Package.swift`, add `.executable(name: "mosaic-host", targets: ["mosaic-host"])` to the products and `.executableTarget(name: "mosaic-host", dependencies: ["MosaicCore", "MosaicProtocol"])` to the targets.

`Sources/mosaic-host/main.swift` (**verified**, including every command below against a running host):

```swift
import Foundation
import MosaicCore
import MosaicProtocol

// A client that goes away in the middle of a write must not take the host with it.
signal(SIGPIPE, SIG_IGN)
setlinebuf(stdout)

let socket = MosaicPaths.hostSocket
let arguments = Array(CommandLine.arguments.dropFirst())

do {
    switch (arguments.first, arguments.count) {
    case (nil, _):
        try await serve()
    case ("status", 1):
        let (_, welcome) = try await attach()
        print(welcome.hostName)
        for workspace in welcome.workspaces {
            print("  open    \(workspace.name)  \(workspace.location ?? "")  layout \(welcome.layouts[workspace.id]?.revision ?? 0)")
        }
        for workspace in welcome.recents {
            print("  recent  \(workspace.name)  \(workspace.location ?? "")")
        }
    case ("open", 2):
        let (session, _) = try await attach()
        let folder = URL(filePath: arguments[1], directoryHint: .isDirectory).standardizedFileURL
        print("opened \(try await session.open(folder.path(percentEncoded: false)).name)")
    case ("watch", 1):
        let (session, _) = try await attach()
        for await event in session.events {
            switch event {
            case .workspaces(let workspaces): print("workspaces: \(workspaces.map(\.name))")
            case .recents(let workspaces): print("recents: \(workspaces.map(\.name))")
            case .changed(_, let folders, let rescan): print("changed: \(rescan ? ["everything"] : folders)")
            case .layout(let workspace, let layout): print("layout: \(workspace.prefix(8)) revision \(layout.revision), \(layout.data.count) bytes")
            }
        }
    default:
        fail("usage: mosaic-host [status | open <folder> | watch]", code: 64)
    }
} catch {
    fail("mosaic-host: \(error)")
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

/// Runs the host until it is told to stop.
@MainActor
func serve() async throws {
    // Starting a second host would take the socket from the first.
    if let running = try? await SocketTransport.connect(to: socket) {
        await running.close()
        fail("mosaic-host: already running")
    }

    let name = Host.current().localizedName ?? "Mac"
    let host = WorkspaceHost(
        name: name, defaults: UserDefaults(suiteName: MosaicPaths.defaultsSuite), layouts: LayoutStore(directory: MosaicPaths.layouts)
    )
    let listener = try await SocketListener(path: socket) { transport in
        // The socket's permissions let in this Mac's user and nobody else, so whoever connects is the owner.
        Task { await HostConnection.serve(transport, host: host, role: .owner) }
    }

    // launchd stops a job with SIGTERM.
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler {
        listener.stop()
        exit(0)
    }
    stop.resume()
    print("mosaic-host: \(name), listening on \(socket)")
    while true {
        try await Task.sleep(for: .seconds(3600))
    }
}

/// Attaches to the host that is running, as any client on this Mac would.
@MainActor
func attach() async throws -> (session: HostSession, welcome: Welcome) {
    guard let transport = try? await SocketTransport.connect(to: socket) else {
        fail("mosaic-host: no host is running")
    }
    let session = HostSession(deviceName: "mosaic-host")
    return (session, try await session.attach(over: transport))
}
```

What to notice:

- **With no arguments it is the host. With one, it is a client of the host.** `status`, `open` and `watch` attach over the socket exactly as the app does, which makes them the quickest way to see what the host thinks without any UI. `watch` prints every event, and is how you will see two clients share a layout.
- **Everyone on the socket is an owner.** The role comes from how the connection arrived, as step 3 arranged, and this socket only admits your own user.
- **It refuses to start twice.** A second host would delete the first one's socket file and take its place, leaving the first serving clients nobody new can reach.
- **`SIGTERM` is how launchd stops a job.** The handler removes the socket file so the next client fails at once instead of waiting on a dead path.
- **`MOSAIC_SUPPORT` makes a trial host.** With it set, the socket, the layouts and the defaults all live somewhere else, so you can run a second host beside the real one.

### Bookmarks that work in two programs

`WorkspaceFolder` makes its bookmark with `.withSecurityScope` on macOS. A bookmark made that way can only be resolved by the program that made it. A test for this guide made one in one binary and resolved it in another: it failed with "isn't in the correct format". A plain bookmark, made with no options, resolved in both and still followed the folder when it was moved.

So in `HostFolder.swift`, make both `creationOptions` and `resolutionOptions` empty on macOS too. The host isn't sandboxed and needs no scope. Then handle the bookmarks the app saved before this step, which the host can't read: in `open()`, when the bookmark doesn't resolve and the saved `url` is a folder, make a fresh bookmark from that URL. A folder that was moved since the app last saw it has to be opened again by hand, once.

The host reads its folders from the app's defaults, through `UserDefaults(suiteName: MosaicPaths.defaultsSuite)`. Inside the app that same suite name returns nil, because an app may not open its own domain as a suite. The app has stopped reading those keys by now, so only the host touches them.

### The launchd job

`scripts/mosaic-host.plist` (**verified**: a copy of this with a scratch label and a trial folder was loaded on this Mac, served clients, was killed and came back, and was removed):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>@LABEL@</string>
    <key>ProgramArguments</key>
    <array>
        <string>@HOME@/.local/bin/mosaic-host</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>@HOME@/Library/Logs/mosaic-host.log</string>
    <key>StandardErrorPath</key>
    <string>@HOME@/Library/Logs/mosaic-host.log</string>
</dict>
</plist>
```

| Key | Why |
|---|---|
| `RunAtLoad` | Starts the host when the job is loaded, which is at login and when you install it. |
| `KeepAlive` | Starts it again if it exits. launchd waits about ten seconds before a restart: killed with `kill -9`, the scratch host was back after eight. |
| `ProcessType` | `Interactive` gives it an app's share of the processor. The default for a background job is throttled, and the app's every listing waits on this program. |
| The log paths | `print` and anything written to standard error land in `~/Library/Logs/mosaic-host.log`. |

Add to the `Makefile` (not run as written, though each `launchctl` call in it was tried on the scratch job, including `bootout` followed at once by `bootstrap`):

```make
# The host: built for release, installed in ~/.local/bin, and kept running by launchd.
HOST_LABEL := $(BUNDLE_ID).host
HOST_PLIST := $(HOME)/Library/LaunchAgents/$(HOST_LABEL).plist

.PHONY: install-host uninstall-host

install-host:
	swift build -c release --package-path app/MosaicCore --product mosaic-host
	install -d $(HOME)/.local/bin $(HOME)/Library/LaunchAgents
	install "$$(swift build -c release --package-path app/MosaicCore --show-bin-path)/mosaic-host" $(HOME)/.local/bin/mosaic-host
	sed -e 's|@LABEL@|$(HOST_LABEL)|' -e 's|@HOME@|$(HOME)|g' scripts/mosaic-host.plist > $(HOST_PLIST)
	-launchctl bootout gui/$$(id -u)/$(HOST_LABEL) 2>/dev/null
	launchctl bootstrap gui/$$(id -u) $(HOST_PLIST)

uninstall-host:
	-launchctl bootout gui/$$(id -u)/$(HOST_LABEL)
	rm -f $(HOST_PLIST) $(HOME)/.local/bin/mosaic-host
```

Run `make install-host` again after any change to MosaicCore or the protocol. The app and the host are now two builds, and `MosaicWire.version` is what stops a stale one from talking nonsense: a host that is behind refuses the app at hello.

### The Mac app becomes a client

**Sketch**. `AppState` stops making a host and attaches to the one that is running:

```swift
// Sketch.
private func attachToHost() async {
    await session.stayAttached(longestWait: .seconds(2)) {
        try await SocketTransport.connect(to: MosaicPaths.hostSocket)
    } attached: { [weak self] welcome in
        guard let self else { return }
        attached(welcome)
        // Whatever is on screen was listed by an earlier attachment.
        for files in workspaces.values {
            files.noteChanges(in: [], rescan: true)
        }
    }
}
```

The event loop from step 5 runs beside it for the life of the session, since `session.events` outlasts any one attachment.

| Where | Change |
|---|---|
| `AppState`, on macOS | Remove `host` and `attachLocal`. Start `attachToHost()` and the event loop from one `task` in `AppRoot`. |
| `AppState`, on iOS | Nothing. An iPhone app can't leave a program running, so the phone keeps step 5's host in its own process for the folders that are on the phone. Put the difference behind `#if os(macOS)`. |
| Tests and `AppState.preview` | Keep step 5's way: make a `WorkspaceHost` with nil stores and attach to it over a pipe. Give `AppState` an initializer that takes the host to use, so a test never touches the real socket. |
| While `session.status != .attached` | The window shows the saved arrangement with its workspaces unavailable. Say why: "Mosaic's host isn't running" and the command `make install-host`. |
| The folder picker | Unchanged. It still hands `session.open` a path. |

Two things about permissions, neither of which could be tested here. macOS asks before a program reads Documents, Desktop, Downloads, iCloud Drive or another volume, and it asks on behalf of the program doing the reading. That is now `mosaic-host` for listings and for the phone's reads, and still Mosaic for the Mac's viewers, so a workspace in one of those places is likely to prompt twice. And a binary you rebuild is a different program to that system each time unless it is signed with a stable identity, so expect the prompt again after `make install-host`. `~/Office` and `~/Work` are not in any of those places.

### Verify

```sh
swift test --package-path app/MosaicCore
make install-host
mosaic-host status
```

`status` prints the Mac's name and each open workspace with its layout's revision. These lines are from the scratch run:

```
Nathan’s Mac Mini
  open    folder  /tmp/…/exp/folder/  layout 2
```

Then, with `mosaic-host watch` running in a terminal:

| Do | See |
|---|---|
| `make run`, and split a pane | `watch` prints `layout: … revision N`, one line for each change. Clicking between panes prints nothing. |
| `open -n .build/xcode/Build/Products/Debug/Mosaic.app`, for a second window | Each window follows what you rearrange in the other. Clicking between panes in one moves nothing in the other. |
| Open a folder in one window | `workspaces: […]` in `watch`, and the workspace in both windows. Only the window that opened it selects it. |
| Do the same thing in both windows as close to together as you can | Both end up the same. One of the two changes is the one that stays. |
| Quit both apps. `mosaic-host status` | Still answers, with the same workspaces and revisions. |
| `mosaic-host` | `mosaic-host: already running`, and it exits. |
| `launchctl kill SIGKILL gui/$(id -u)/work.hungryfoolish.Mosaic.host` with the app open | The app shows the host as gone, and attaches again by itself within about ten seconds, arranged as before. |
| `mosaic-host open /nonexistent` | `mosaic-host: invalidPath` |

If all of that holds, commit. The host now outlives the app, which is what the phone needs.

---

## Step 8 — Carry frames over Iroh

Now the transport that leaves the machine. Nothing above `Transport` changes.

### The package

In `app/MosaicCore/Package.swift`, add the dependency and a third target, and a third product for it:

```swift
dependencies: [
    .package(url: "https://github.com/n0-computer/iroh-ffi", from: "1.2.0"),
],
// …
.target(
    name: "MosaicIroh",
    dependencies: [
        "MosaicCore",
        "MosaicProtocol",
        .product(name: "IrohLib", package: "iroh-ffi"),
    ]
),
```

Iroh gets its own target so that `MosaicCore` and its tests stay pure Swift and fast. Only code that needs the network imports the big binary. Add `MosaicIroh` to `MosaicKit`'s dependencies, and `MosaicCore` too, which it has needed since step 5. The host gets it in step 9.

### Frames on a stream

A QUIC stream is a run of bytes with no boundaries, so this transport has to mark where each frame ends. `MosaicIroh/IrohTransport.swift` (**verified**, including a hundred concurrent requests over one stream):

```swift
import Foundation
import IrohLib
import MosaicProtocol

/// Frames over one bidirectional stream: a four-byte length, then the frame.
public actor IrohTransport: Transport {
    private let connection: Connection
    private let outgoing: SendStream
    private let incoming: RecvStream
    private var lastSend: Task<Void, any Error>?

    public init(connection: Connection, stream: BiStream) {
        self.connection = connection
        self.outgoing = stream.send()
        self.incoming = stream.recv()
    }

    public func send(_ frame: Data) async throws {
        guard frame.count <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(frame.count) }
        var packet = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
        packet.append(frame)

        // An actor lets the next send start while this one waits on the network, so each waits for the one before.
        let previous = lastSend
        let outgoing = outgoing
        let task = Task {
            _ = try? await previous?.value
            try await outgoing.writeAll(buf: packet)
        }
        lastSend = task
        try await task.value
    }

    public func receive() async throws -> Data? {
        // The stream ending between frames is a clean close, which the read reports by throwing.
        guard let header = try? await incoming.readExact(size: 4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(length) }
        return try await incoming.readExact(size: UInt32(length))
    }

    public func close() async {
        try? connection.close(errorCode: 0, reason: Data())
    }
}
```

What to notice:

- **Actors are reentrant.** While one `send` is suspended in `writeAll`, the actor lets another `send` begin. Two writes to one stream at once could interleave their bytes and corrupt both frames. Chaining each send onto the previous one's task makes them strictly one after another, and each caller still gets its own error.
- **The length is checked before it is used.** `receive` is told how many bytes to expect by the other device. Without the cap, four bytes of garbage could ask for four gigabytes.
- **Header and body are one buffer.** A single `writeAll` per frame, so a frame is never half-sent because the task was cancelled between two writes.

### This device's endpoint

`MosaicIroh/IrohNode.swift`, first half (**verified**). The listening half comes in step 9.

```swift
import Foundation
import IrohLib
import MosaicCore
import MosaicProtocol

public enum MosaicALPN {
    /// The main protocol. Only paired devices get past the handshake.
    public static let attach = Data("mosaic/1".utf8)
    /// One question and one answer, for a device holding a pairing code.
    public static let pair = Data("mosaic-pair/1".utf8)
}

/// This device's place on the network: one endpoint, used to listen and to dial.
public final class IrohNode: Sendable {
    public let endpoint: Endpoint
    public let id: String

    /// - Parameters:
    ///   - secretKey: The 32 bytes saved from an earlier launch, or nil to make a new identity.
    ///   - listens: Whether other devices can attach to this one.
    ///   - preset: How peers are found. Tests pass `presetMinimal()`, which talks to nothing outside the machine.
    public init(secretKey: Data?, listens: Bool, preset: any Preset = presetN0()) async throws {
        endpoint = try await Endpoint.bind(options: EndpointOptions(
            preset: preset,
            secretKey: secretKey,
            alpns: listens ? [MosaicALPN.attach, MosaicALPN.pair] : []
        ))
        id = endpoint.id().description
    }

    /// Save this, and pass it back at the next launch to keep the same ID.
    public var secretKey: Data {
        endpoint.secretKey().toBytes()
    }

    // MARK: Dialing

    /// An ID is enough to dial: the preset's discovery finds where the host is now.
    public func address(of hostID: String) throws -> EndpointAddr {
        EndpointAddr(id: try EndpointId.fromString(s: hostID), relayUrl: nil, addresses: [])
    }

    public func dial(_ address: EndpointAddr) async throws -> IrohTransport {
        let connection = try await endpoint.connect(addr: address, alpn: MosaicALPN.attach)
        return IrohTransport(connection: connection, stream: try await connection.openBi())
    }
}
```

`presetN0()` uses n0's public relays and their discovery service, which is what lets a bare ID be dialed. That is a dependency on someone else's servers. It is the right trade to get going, and running your own relay is a later choice that changes one argument.

One QUIC habit to know: opening a stream sends nothing. The other side's `acceptBi()` only returns once the opener writes its first byte. Here the client opens the stream and immediately sends `hello`, so it never shows. If you ever open a stream and wait for the other side to speak first, both sides wait forever.

### Keep the phone's identity

The secret key is a device's identity. Lose it and every host has to pair with the device again. On the phone it goes in the Keychain. `MosaicIroh/IdentityStore.swift` (**verified** to compile):

```swift
import Foundation
import Security

/// The device's secret key, kept in the Keychain.
public enum IdentityStore {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "work.hungryfoolish.Mosaic.identity",
            kSecAttrAccount as String: "secret-key",
        ]
    }

    public static func load() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public static func save(_ key: Data) {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = key
        // Never restored onto another device: two devices with one key would be one identity.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
```

It goes in the Keychain and not in `UserDefaults` because anyone who reads it can be this device. `ThisDeviceOnly` matters just as much: a key that came back from a backup onto a new phone would give two phones the same identity.

The host keeps its key differently, for a reason step 9 gets to.

### Verify

An executable or a test that attaches a session to a host through Iroh inside one process, with no outside servers:

```swift
let hostNode = try await IrohNode(secretKey: nil, listens: true, preset: presetMinimal())
let phoneNode = try await IrohNode(secretKey: nil, listens: false, preset: presetMinimal())

Task {
    guard let incoming = await hostNode.endpoint.acceptNext() else { return }
    let connection = try await incoming.accept().connect()
    let stream = try await connection.acceptBi()
    await HostConnection.serve(IrohTransport(connection: connection, stream: stream), host: host, role: .guest)
}

// With the minimal preset there is no discovery, so dial the full address.
let session = HostSession(deviceName: "Phone")
try await session.attach(over: try await phoneNode.dial(hostNode.endpoint.addr()))
```

Then run the same assertions as step 4's attach test against this session. They should pass untouched, and that is the payoff of the `Transport` protocol: the session can't tell a pipe from the internet. Add one that fires fifty `list` and fifty `read` calls from a task group and checks every answer, to prove frames don't interleave.

---

## Step 9 — Pair by QR code

Anyone who learns a host's ID can dial it. Pairing decides who gets an answer.

### What pairing has to establish

Iroh already gives you the hard part. A connection's handshake proves each side holds the secret key behind its ID. So on the host, `connection.remoteId()` is not a claim. It is checked. The only question left is which IDs to trust, and that is a list:

- **The phone trusts the Mac** because it dials the ID it read from the Mac's own screen. Iroh refuses to connect to anything that can't prove it is that ID.
- **The Mac trusts the phone** because the phone presents a secret that was only ever on the Mac's screen, over a connection whose other end is a proven ID. The Mac adds that ID to its allowlist.

After that the secret is spent. Reconnecting needs no secret and no ceremony: the phone's ID is on the list or it isn't.

### The code

`MosaicKit/Hosts/PairingCode.swift` (**verified**, round-trips through its URL at about 130 characters, which makes a comfortable QR code):

```swift
import Foundation
import MosaicProtocol

/// What the QR code holds: which host to dial, and the secret that proves the code was seen.
struct PairingCode: Hashable, Sendable {
    var hostID: String
    var hostName: String
    var secret: String

    var url: URL {
        var components = URLComponents()
        components.scheme = "mosaic"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "host", value: hostID),
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "secret", value: secret),
        ]
        return components.url!
    }

    /// The code for an offer the host made.
    init(_ offer: PairingOffer) {
        hostID = offer.hostID
        hostName = offer.hostName
        secret = offer.secret
    }

    init?(_ url: URL) {
        guard url.scheme == "mosaic", url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let hostID = value("host"), let secret = value("secret") else { return nil }
        self.hostID = hostID
        self.hostName = value("name") ?? "Mac"
        self.secret = secret
    }
}
```

The host makes the secret, in an offer the Mac app asks it for. The code is that offer as a `mosaic://` URL, on purpose. Mosaic already registers that scheme, so the iPhone's own Camera app can scan the code and open Mosaic with it. No scanner to build, and no camera permission to ask for. Use `APP_URL_SCHEME` from the Info.plist instead of the literal, as `Route.scheme` does.

Drawing it on the Mac (**verified** to compile):

```swift
import CoreImage.CIFilterBuiltins
import SwiftUI

func qrCode(for text: String) -> Image? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return Image(decorative: image, scale: 1)
}
```

### The exchange

Pairing gets its own ALPN. That keeps the rule for the main protocol absolute: on `mosaic/1`, a device that isn't on the list is closed before a single frame is read. All the "maybe" lives on `mosaic-pair/1`, which does one tiny thing.

Add to `IrohNode` (**verified**: an unpaired attach is refused, a wrong secret is refused, the right one is accepted once, and a second use of it is refused):

```swift
public struct PairRequest: Codable, Sendable {
    public var secret: String
    public var deviceName: String
}

public struct PairReply: Codable, Sendable {
    public var accepted: Bool
    public var hostName: String
}

extension IrohNode {

    public func pair(with address: EndpointAddr, secret: String, deviceName: String) async throws -> PairReply {
        let connection = try await endpoint.connect(addr: address, alpn: MosaicALPN.pair)
        defer { try? connection.close(errorCode: 0, reason: Data()) }
        let stream = try await connection.openBi()
        try await stream.send().writeAll(buf: JSONEncoder().encode(PairRequest(secret: secret, deviceName: deviceName)))
        try await stream.send().finish()
        return try JSONDecoder().decode(PairReply.self, from: try await stream.recv().readToEnd(sizeLimit: 4096))
    }

    /// Serves devices until the endpoint closes.
    /// - Parameters:
    ///   - isPaired: Whether a device's ID is on the allowlist.
    ///   - redeem: Spends a pairing secret for a device. True adds the device to the allowlist.
    public func listen(
        host: WorkspaceHost,
        isPaired: @escaping @Sendable (_ deviceID: String) async -> Bool,
        redeem: @escaping @Sendable (_ secret: String, _ deviceID: String, _ deviceName: String) async -> Bool
    ) async {
        while let incoming = await endpoint.acceptNext() {
            Task {
                guard let accepting = try? await incoming.accept(),
                      let alpn = try? await accepting.alpn(),
                      let connection = try? await accepting.connect() else { return }
                // The handshake proved the device holds the key behind this ID.
                let device = connection.remoteId().description

                switch alpn {
                case MosaicALPN.attach where await isPaired(device):
                    guard let stream = try? await connection.acceptBi() else { return }
                    let transport = IrohTransport(connection: connection, stream: stream)
                    await HostConnection.serve(transport, host: host, role: .guest)

                case MosaicALPN.pair:
                    guard let stream = try? await connection.acceptBi(),
                          let data = try? await stream.recv().readToEnd(sizeLimit: 4096),
                          let request = try? JSONDecoder().decode(PairRequest.self, from: data) else { return }
                    let accepted = await redeem(request.secret, device, request.deviceName)
                    if let reply = try? JSONEncoder().encode(PairReply(accepted: accepted, hostName: host.name)) {
                        try? await stream.send().writeAll(buf: reply)
                        try? await stream.send().finish()
                    }
                    // The device closes once it has read the answer.
                    _ = await connection.closed()

                default:
                    try? connection.close(errorCode: 1, reason: Data("not paired".utf8))
                }
            }
        }
    }
}
```

`finish()` is how one side says "that is all I'm sending", and it is what lets the other side's `readToEnd` return. The host waits on `closed()` after replying so the connection isn't torn down before the reply has been read.

### The desk

`MosaicCore/PairingDesk.swift` (**verified**) holds the two pieces of state those closures consult:

```swift
import Foundation
import MosaicProtocol

/// The devices that may attach from elsewhere, and the one pairing secret that is outstanding.
public actor PairingDesk {
    public private(set) var devices: [PairedDevice]
    private var outstanding: (secret: String, expires: Date)?
    private let defaults: UserDefaults?
    private static let key = "host.devices"

    /// - Parameter defaults: Where the paired devices are kept between launches. Nil keeps nothing.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        devices = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
    }

    /// Makes a fresh secret that pairs one device within the next two minutes. Any earlier one stops working.
    public func begin(lasting seconds: TimeInterval = 120) -> (secret: String, expires: Date) {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let offer = (secret: Data(bytes).base64EncodedString(), expires: Date.now.addingTimeInterval(seconds))
        outstanding = offer
        return offer
    }

    /// Spends the outstanding secret to pair a device. True only for the right secret, once, in time.
    public func redeem(_ secret: String, device: String, name: String) -> Bool {
        guard let outstanding, outstanding.expires > .now, outstanding.secret == secret else { return false }
        // Cleared before anything else, so it can't be used twice.
        self.outstanding = nil
        devices.removeAll { $0.id == device }
        devices.append(PairedDevice(id: device, name: name))
        save()
        return true
    }

    public func isPaired(_ device: String) -> Bool {
        devices.contains { $0.id == device }
    }

    public func remove(_ device: String) {
        devices.removeAll { $0.id == device }
        save()
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(devices), forKey: Self.key)
    }
}
```

The secret is single-use and short-lived because a QR code on a screen can be photographed. With sixteen random bytes there is nothing to guess, so the only attack is seeing the screen during those two minutes. To close even that, have the Mac show the new device's name and ask before `redeem` returns true.

`redeem` has no `await` in it, so two devices presenting the same secret at once can't both find it outstanding. `SystemRandomNumberGenerator` is the system's cryptographic generator on Apple platforms.

### Asking from another process

The pairing sheet is in the Mac app and the desk is in the host, which since step 7 is another program. So pairing is managed the way everything else is: with requests, which only an owner may make.

`MosaicProtocol/Pairing.swift` (**verified**):

```swift
import Foundation

/// A device that may attach to a host from elsewhere.
public struct PairedDevice: Identifiable, Hashable, Codable, Sendable {
    /// The device's Iroh ID, which its connections prove.
    public let id: String
    public var name: String
    public var added: Date

    public init(id: String, name: String, added: Date = .now) {
        self.id = id
        self.name = name
        self.added = added
    }
}

/// What a device needs in order to pair: which host to dial, and a secret that works once.
public struct PairingOffer: Hashable, Codable, Sendable {
    public var hostID: String
    public var hostName: String
    public var secret: String
    public var expires: Date

    public init(hostID: String, hostName: String, secret: String, expires: Date) {
        self.hostID = hostID
        self.hostName = hostName
        self.secret = secret
        self.expires = expires
    }
}
```

Add the cases to `Messages.swift` (**verified**):

```swift
// In Request:
    /// Asks for a code that pairs one device. Only an owner may ask.
    case offerPairing
    case devices
    case forget(device: String)

// In Response:
    case pairing(PairingOffer)
    case devices([PairedDevice])

// In Event:
    /// The paired devices, in full, whenever one is added or removed. Only owners are sent this.
    case devices([PairedDevice])
```

Nothing has shipped, so `MosaicWire.version` can stay at 1. Once a build is in use, a change like this is a bump.

Three members on the `Session` protocol, and their bodies in `HostSession` (**verified**):

```swift
    func offerPairing() async throws -> PairingOffer
    func devices() async throws -> [PairedDevice]
    func forget(device: String) async throws
```

```swift
    public func offerPairing() async throws -> PairingOffer {
        guard case .pairing(let offer) = try await send(.offerPairing) else { throw HostError.unexpected }
        return offer
    }

    public func devices() async throws -> [PairedDevice] {
        guard case .devices(let devices) = try await send(.devices) else { throw HostError.unexpected }
        return devices
    }

    public func forget(device: String) async throws {
        _ = try await send(.forget(device: device))
    }
```

The host doesn't know how devices reach it, only that something can let them. `MosaicCore/Sharing.swift` (**verified**), with one stored property to add to the actor itself, `var sharing: (any Sharing)?`:

```swift
import Foundation
import MosaicProtocol

/// How devices elsewhere reach a host, and which of them may. `MosaicIroh` provides one.
public protocol Sharing: Sendable {
    /// Starts listening if the host isn't yet, and returns a code that pairs one device.
    func offer() async throws -> PairingOffer
    func devices() async -> [PairedDevice]
    func forget(_ device: String) async
}

extension WorkspaceHost {

    /// Gives the host a way to be reached from other devices. Without one, it serves its own machine only.
    public func share(through sharing: any Sharing) {
        self.sharing = sharing
    }

    public func offerPairing() async throws -> PairingOffer {
        guard let sharing else { throw HostError.notAllowed }
        return try await sharing.offer()
    }

    public func devices() async -> [PairedDevice] {
        await sharing?.devices() ?? []
    }

    public func forget(device: String) async {
        await sharing?.forget(device)
        await devicesChanged()
    }

    /// Tells the owners that a device was paired or removed.
    public func devicesChanged() async {
        let devices = await devices()
        publish { $0 == .owner ? .devices(devices) : nil }
    }
}
```

`devicesChanged` is the first use of `publish` returning nil: a guest is never told who else is paired.

And three cases in `HostConnection.answer` (**verified**):

```swift
            case .offerPairing:
                guard role == .owner else { return .failure(.notAllowed) }
                return .pairing(try await host.offerPairing())
            case .devices:
                guard role == .owner else { return .failure(.notAllowed) }
                return .devices(await host.devices())
            case .forget(let device):
                guard role == .owner else { return .failure(.notAllowed) }
                await host.forget(device: device)
                return .done
```

`mosaic-host watch` needs one more line to stay exhaustive: `case .devices(let devices): print("devices: \(devices.map(\.name))")`.

### The host's endpoint

`MosaicIroh/HostSharing.swift` (**verified**: pairing was offered through an owner's session, redeemed over Iroh by a second endpoint, reported to the owner as an event, and the device was refused after being forgotten):

```swift
import Foundation
import IrohLib
import MosaicCore
import MosaicProtocol

/// Lets paired devices attach to a host over Iroh.
///
/// Nothing listens until the first pairing code is asked for. After that the host listens at every launch for
/// as long as a device is paired.
public actor HostSharing: Sharing {
    private let host: WorkspaceHost
    private let desk: PairingDesk
    private let keyFile: URL?
    private let preset: any Preset
    private var starting: Task<IrohNode, any Error>?

    /// - Parameters:
    ///   - keyFile: Where this host's secret key is kept, so its ID is the same at every launch. Nil makes a
    ///     new identity each time, which is for tests.
    ///   - preset: How peers are found. Tests pass `presetMinimal()`.
    public init(host: WorkspaceHost, desk: PairingDesk, keyFile: URL?, preset: any Preset = presetN0()) {
        self.host = host
        self.desk = desk
        self.keyFile = keyFile
        self.preset = preset
    }

    /// Starts listening if any device is paired. Call once at launch.
    public func resume() async {
        if await !desk.devices.isEmpty {
            _ = try? await node()
        }
    }

    public func offer() async throws -> PairingOffer {
        let node = try await node()
        let (secret, expires) = await desk.begin()
        return PairingOffer(hostID: node.id, hostName: host.name, secret: secret, expires: expires)
    }

    public func devices() async -> [PairedDevice] {
        await desk.devices
    }

    public func forget(_ device: String) async {
        await desk.remove(device)
    }

    /// The endpoint, started the first time it is needed. Two callers at once share the one start.
    public func node() async throws -> IrohNode {
        if let starting { return try await starting.value }
        let task = Task { [host, desk, keyFile, preset] in
            let node = try await IrohNode(secretKey: keyFile.flatMap(HostKey.load), listens: true, preset: preset)
            if let keyFile { HostKey.save(node.secretKey, to: keyFile) }
            Task {
                await node.listen(
                    host: host,
                    isPaired: { await desk.isPaired($0) },
                    redeem: { secret, device, name in
                        guard await desk.redeem(secret, device: device, name: name) else { return false }
                        await host.devicesChanged()
                        return true
                    }
                )
            }
            return node
        }
        starting = task
        do {
            return try await task.value
        } catch {
            // A start that failed isn't kept, so the next call tries again.
            starting = nil
            throw error
        }
    }
}

/// A host's secret key in a file only its user can read.
public enum HostKey {
    public static func load(from file: URL) -> Data? {
        try? Data(contentsOf: file)
    }

    public static func save(_ key: Data, to file: URL) {
        let path = file.path(percentEncoded: false)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made with its permissions already set, so the key is never on disk where others could read it.
        FileManager.default.createFile(atPath: path, contents: key, attributes: [.posixPermissions: 0o600])
    }
}
```

What to notice:

- **Nothing listens until you ask for a code.** A host that has never paired has no endpoint and talks to no relay. Once a device is paired, `resume()` starts the endpoint at every launch.
- **`starting` is a task, not a node.** Actors are reentrant: a second `offer()` can begin while the first is still awaiting `IrohNode.init`. Both await the one task, so only one endpoint is ever made.
- **The host's key is in a file, not the Keychain.** A Keychain item remembers which program saved it. A test for this guide saved one from one binary and read it from another, and the read stopped to ask for permission on screen. The host is rebuilt by `make install-host`, so it would be a different binary to the Keychain each time, asking from a background job. A file with mode 600 in the host's own folder is what the socket beside it already relies on.
- **`createFile` sets the mode as it makes the file.** Writing first and then calling `chmod` would leave the key readable by others for a moment.

Add `"MosaicIroh"` to the `mosaic-host` target's dependencies, `import MosaicIroh` to its `main.swift`, and these lines to `serve()` after the listener is made (**verified** to compile and to start, though not to pair through a real relay):

```swift
let desk = PairingDesk(defaults: UserDefaults(suiteName: MosaicPaths.defaultsSuite))
let sharing = HostSharing(host: host, desk: desk, keyFile: MosaicPaths.support.appending(path: "host.key"))
await host.share(through: sharing)
await sharing.resume()
```

The host is now about 17 MB as a debug build, where it was 1.3 MB. That is Iroh.

### The UI

| Where | What |
|---|---|
| Mac, `SettingsMain` | A "Devices" section: the list from `session.devices()`, each with a remove button that calls `session.forget(device:)`, and "Pair a Device…". |
| Mac, the pairing sheet | Calls `session.offerPairing()` and shows `qrCode(for: PairingCode(offer).url.absoluteString)` with `.interpolation(.none)`. Count down to `offer.expires`. Dismiss when the event loop sees `.devices` with a device that wasn't there. |
| Mac, the event loop | `case .devices(let devices)`: keep them where the settings view can observe them. |
| Both apps | Nothing calls `Router.handle` yet. Add `.onOpenURL { state.router.handle($0) }` to `AppRoot`, and a `pair` case in `handle` that builds a `PairingCode` and passes it to the host store from step 10. |

There is no switch for "let devices attach". A device that isn't paired is closed before a single frame is read, so listening admits nobody new, and removing the last device stops the listening at the next launch.

### Verify

Extend step 8's in-process test with a real `PairingDesk` and a `HostSharing` made with `presetMinimal()` and a key file in a scratch folder. Attach an owner over a pipe and ask it for an offer. The scratch build's version printed this:

```
offer names this host: true key file mode: 600
unpaired attach: refused
wrong secret accepted: false
right secret accepted: true
secret reused accepted: false
attached to: Mac
owner told of: ["Phone"]
paired devices: 1
forgotten attach: refused
code round trip: true qr: true url chars: 126
```

One more test with no network in it: give a host a fake `Sharing`, attach an owner and a guest, and check that the guest's `offerPairing()` and `devices()` throw `.notAllowed` and that only the owner receives `.devices` after `devicesChanged()`.

On real devices: `make install-host`, open the pairing sheet on the Mac and point the iPhone's Camera at it. Mosaic should open. Until step 10 exists nothing visible happens after that, so log the `PairReply` and check the device appears in the Mac's list. `ls -l ~/Library/Application\ Support/Mosaic/host.key` shows `-rw-------`.

---

## Step 10 — Attach the phone, to more than one host

The last piece is the phone's bookkeeping: which hosts it knows, a session for each, and keeping them attached while the app is on screen.

### The host store

`MosaicKit/Hosts/HostStore.swift` is a main-actor, observable class that `AppState` owns on the phone:

| State | Saved | Purpose |
|---|---|---|
| `hosts: [KnownHost]`, each an Iroh ID and a name | Yes, in defaults | The hosts this device has paired with |
| `sessions: [String: HostSession]`, by host ID | No | One per known host, created once and reattached as needed |
| `layouts: [String: LayoutSync]`, by host ID | No | One per session. Each host numbers its own revisions. |
| `owners: [String: String]`, workspace ID to host ID | Yes | Which host each workspace in the saved arrangement came from |
| `node: IrohNode?` | The key, in the Keychain | Made the first time it is needed, with `listens: false` |

Keeping one host attached is step 7's loop with a different `dial` (**sketch**, built from verified calls):

```swift
await session.stayAttached {
    try await node.dial(node.address(of: host.id))
} attached: { [weak self] welcome in
    self?.attached(welcome, from: host)
}
```

The wait between tries grows to thirty seconds here, so a Mac that is asleep isn't hammered.

| Method | Behavior |
|---|---|
| `pair(_ code: PairingCode)` | Calls `node.pair(with:secret:deviceName:)`. On `accepted`, adds a `KnownHost` named from the reply, saves, and starts a `stayAttached` task for it. |
| `resume()` | Starts a `stayAttached` task for each known host that doesn't have one. |
| `pause()` | Cancels those tasks, which detaches their sessions. |
| `forget(_ host:)` | Cancels its task, removes it, removes its workspaces from the arrangement, deletes its mirror. |

Drive `resume` and `pause` from the scene phase in `AppRoot`: resume on `.active`, pause on `.background`. iOS suspends the app soon after it leaves the screen and the connections die regardless. Pausing just makes the app's view of things match.

### Many sessions, one window

`AppState` now runs the event loop once per session, and everything that took "the session" has to learn which one. This is the part that is easy to get wrong:

- **The phone's own host is one more session.** The in-process host from step 5 is still there for folders on the phone. Treat it as a host that is always attached, under a fixed ID such as `"local"` in `owners`, with no mirror.
- **A workspace's ID is already unique across hosts.** Each host makes a UUID. No prefixing needed.
- **`reconcile` only touches its own session's workspaces.** Step 5's version removes every workspace missing from the list it was given. With two hosts, that would make each host's update delete the other's. Filter by `owners[id] == host.id` before removing.
- **Each workspace's layout goes to its own host.** `panesChanged` offers a workspace through `layouts[owners[id]]`, and each `LayoutSync` adopts into the same `PaneStore`.
- **Don't prune a host's workspaces while it is detached.** When the phone launches, no host has answered yet. If the arrangement dropped everything it couldn't see, the phone would forget where it was on every launch. Keep the saved arrangement for workspaces whose owner is a known host, and show them as unavailable. Only remove one when its host is attached and its welcome doesn't list it, or when the host is forgotten.
- **What you rearrange while detached doesn't last.** `reset` replaces it with the host's at the next attach. Disable the commands that open, close and move panes for a workspace whose host isn't attached, so there is nothing to lose.
- **Give remote workspaces a mirror.** `WorkspaceFiles(info:session:mirror:)` with a `FileMirror` rooted at `Caches/hosts/<host ID>/<workspace ID>`.
- **A reattach is a rescan.** After each successful attach, call `noteChanges(in: [], rescan: true)` on that host's workspaces. That bumps the epoch `WorkspaceFiles` already has, clears the listings and the mirror, and every visible view reloads.

`PanesCompactView` already draws the shared model its own way: one pane at a time, every pane a page, floating or not. Paging is focusing, and focus is the phone's own, so swiping through a tab's panes sends the host nothing.

For the switcher, `workspaceLabel` in `AppRoot` already builds a `PaneLabel` per workspace ID. Look up the owner's session there and swap the icon when its status isn't `.attached`.

### Verify

With the host running and the phone paired:

| Do this | Expect |
|---|---|
| Launch Mosaic on the phone | The Mac's workspaces appear in the switcher within a second or two, with the tabs they have on the Mac |
| Open a folder, then a Markdown file | The listing appears. The file is copied into the mirror and shown by the same viewer as on the Mac. In the Mac app, the same pane now shows the same file. |
| Swipe between a tab's panes on the phone | Nothing on the Mac changes |
| On the Mac, split a pane | The phone's pager has one more page, and stays on the page it was showing |
| On the Mac, close the pane the phone is showing | The phone moves to the pane before it |
| Open a PDF or an image | Quick Look or the image viewer shows it, from the mirror |
| On the Mac, add a file to the folder the phone is showing | The phone's listing updates |
| On the Mac, open another workspace | It appears on the phone, and the phone stays where it was |
| Quit the Mac app | The phone carries on. Open a file on it, launch the Mac app, and the file is in that pane. |
| Send the phone app to the background for a minute, then return | It reattaches and the view reloads, on the tab and pane you left |
| `launchctl bootout gui/$(id -u)/work.hungryfoolish.Mosaic.host`, then launch the phone app | The Mac's workspaces are still listed, marked unavailable, arranged as they were. `make install-host` brings them back. |
| Remove the phone from the Mac's device list | The phone's next attach is refused and it stays unavailable |
| Pair the phone with a second Mac | Both Macs' workspaces sit in one switcher |

---

## How it comes together

Opening a file on the phone, from tap to pixels:

```
Phone                                                 Mac
─────                                                 ───
FileView.task
  └─ WorkspaceFiles.inspect(path)
       └─ materialize(path)
            └─ FileMirror.fetch
                 └─ HostSession.read ──┐
                      Frame.request    │
                      IrohTransport    │   QUIC, direct or relayed
                      length + JSON ───┼──────────────────────────► IrohNode.listen
                                       │                              (ID on the allowlist?)
                                       │                            HostConnection.serve
                                       │                              └─ answer(.read)
                                       │                                   └─ WorkspaceHost.read
                                       │                                        └─ the folder on disk
                 pending[id] resumes ◄─┼─────────────────────────── Frame.response(.chunk)
            copy lands in the mirror   │
       FileInfo.inspect(local URL)     │
  OpenFile(url:) → the viewer          │
                                       │
A file changes on the Mac:             │
                                       │                            FolderWatcher
                                       │                              └─ WorkspaceHost.noteChanges
                                       │                                   └─ publish(.changed)
HostSession.receive ◄──────────────────┴─────────────────────────── Frame.event
  └─ events → AppState
       └─ WorkspaceFiles.noteChanges
            └─ revision goes up, the mirror forgets, the view's task runs again
```

The Mac app's own path is the left column with `SocketTransport` in place of `IrohTransport`, role `.owner` in place of the allowlist check, and no mirror.

And that same tap as the Mac app sees it, since opening a file is also a change to the layout:

```
Phone                                   Mac: mosaic-host                         Mac: Mosaic.app
─────                                   ──────────────                         ─────────────
PaneStore.open(.file(path))
  the pane shows the file at once
AppState.panesChanged
  workspace.shared ≠ settled
  LayoutSync.offer(data)
    HostSession.arrange ───Iroh───────▶ HostConnection.answer(.arrange)
                                          WorkspaceHost.arrange
                                            the revision matches
                                            LayoutStore.save
                                            publish(skipping: the phone) ─socket─▶ HostSession.receive
    ◀── .layout(…, accepted: true) ────                                             events → AppState
  known = the new revision                                                         LayoutSync.note
                                                                                     AppState.adopt
                                                                                       Workspace.adopt
                                                                                       focus and selection kept
                                                                                 the pane shows the file
```

The host is in the middle of every arrow, and it is the only place a layout's revision moves. No client talks to another.

## What's next

Each of these stands alone. Roughly in the order they are likely to matter:

- **Ship the host inside Mosaic.app.** `make install-host` suits the Mac you build on. To give Mosaic to anyone else, the host has to come with the app: put `mosaic-host` in the bundle and register it with `SMAppService.agent`. A sandboxed build, which the Mac App Store requires, adds two problems. The socket has to live in an app group's container that both programs can reach. And access to a picked folder can't be sent as a path, so the app has to pass the host a bookmark made for it. Until then, an app that finds no host could run one in its own process and listen on the socket itself, which is step 5 again.
- **Let the host read a layout.** Today only a client can open a pane. An agent that wants to show you a file, or a `mosaic open notes.md` command, has to ask the host, and the host can't act on bytes it doesn't understand. Moving PaneKit's model files to where MosaicCore can import them fixes that, at the cost of making public what the views use from them. The host could then also check what a guest sends.
- **Share settings.** Which viewer a kind of file opens in, and the Markdown theme, are still each device's own. The same revision scheme carries them: one more named document beside the layouts.
- **Send less.** Every change sends a workspace's whole layout, histories included. Sending one tab, or leaving out history that hasn't changed, is the first thing to try if the phone feels slow over a relay.
- **Carry on where you were.** Scroll position is each client's own. Sharing it per pane is what would make picking up the phone feel like the same page.
- **Check the mirror instead of wiping it.** Add a modification date to `FileChunk`, keep copies across reattaches, and refetch only what changed. Once copies survive, showing them while the host is unreachable is a small step, and that is read-only offline.
- **Pictures in remote Markdown.** Materialize a document's referenced pictures after it loads, as described in step 5.
- **Write.** A `write` request, with the revision the client last saw so the host can refuse a stale save. Decide what a refused save looks like before writing any code.
- **Time out requests.** A host that stops answering leaves a caller parked until the connection dies. Race each `send` against a sleep.
- **Open a workspace from the phone.** A request that lists folders outside any workspace, limited to places the Mac's owner has allowed.
- **Share the host list.** `NSUbiquitousKeyValueStore` would carry `hosts` to your other devices. Each device still pairs on its own, since each has its own key.
- **A scanner in the app.** `DataScannerViewController` for when the Camera app's banner is one tap too many.
- **A binary frame for file data.** Send chunk bytes raw after a small JSON header, and drop the Base64 overhead.
- **Your own relay.** Swap `presetN0()` for one that points at a relay you run.
- **Tailscale as a second way to dial.** A TCP transport with the same length-prefix framing, for people who already have a tailnet.
