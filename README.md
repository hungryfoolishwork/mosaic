# Mosaic

Mosaic is a Mac and iPhone app for working in folders. A folder you open is a workspace, and a workspace is a window of tabs and panes that show its folders and files. A small program on the Mac, the host, has the open workspaces and how they are arranged, so the Mac app and a paired phone show the same arrangement. A Claude Code session started in a folder becomes that folder's agent, and a pane lets you talk to it from either device.

## What it does

- **Workspaces, tabs and panes.** Panes split in four directions, move, expand to fill the tab, and float over the others. A new pane takes an equal share of its row or column, and Balance Panes (⌃⌘=) evens out the whole tab. Each pane has its own back and forward history. On a phone each pane is a page you swipe between.
- **A command palette** (⇧⌘P) for every command, the files in the folder you are in, and recent workspaces.
- **Go to File** (⌘P) finds a file or folder anywhere in the workspace by its name or part of its path, and opens it in the focused pane. It shows the folder each one is in, and before you type it lists the files that were open lately. Tab completes what you typed to the selected match's path, as Finder's Go to Folder does. A path from the top of the workspace, such as `Books/World Brain/`, lists that folder and what is in it, and Return goes to the folder. Type on after the `/` to narrow to what matches inside it, what is directly in the folder first. A name's case doesn't matter, and a path can't leave the workspace: a `/` at its start is the top of the workspace. A search by name leaves out what a folder's own list hides, and doesn't look inside packages, links to folders, or folders of fetched code such as `node_modules`. A path is read from the disk, so it does reach into those folders, though not into what a list hides. A workspace of more than 100,000 items is searched only that far, nearest the top first. A folder on another device can't be searched yet, nor can one on a phone.
- **File viewers.** Markdown as a reading view or as source, text and code in an editor with syntax colors, images, and Quick Look for the rest. "Show As" changes the viewer in the focused pane only, so one note can be read in one pane and edited as text in the pane beside it. The choice goes with the pane: its back and forward history, the saved layout, and the other devices showing the workspace.
- **New files and folders.** New File (⌘N) and New Folder (⇧⌘N) ask for a name and make it in the folder the focused pane is in. A new file opens in the editor, ready to type in. A folder on another device can't be added to yet.
- **A web browser pane.** New Browser opens one beside what is showing, and Open Location (⌘L) types an address into the focused one. Its title bar is the address field: an address goes to that page, `localhost:3000` and other servers nearby are asked over http, and anything else is searched for. Each page is a step in the pane's own history, so back and forward work as they do everywhere else, and the saved layout and the other devices have the page too. Reload Page is ⌘R. A download, or a link to another app, is handed to the default browser.
- **Stream packages.** A folder named `something.stream` with a `config.json` plays a live feed from YouTube, Rumble or Kick:

  ```json
  { "kind": "youtube", "id": "NASA", "name": "NASA" }
  ```

- **One arrangement on every device.** The host keeps each workspace's tabs, panes and splits. What you select and focus stays on the device you are using.
- **Pairing.** A phone pairs with a Mac by scanning a code, and connects to it over [Iroh](https://www.iroh.computer) from anywhere.
- **Folder agents.** Messages both ways, questions with buttons to answer them, and tool approvals, kept by the host for each folder across sessions.

## Requirements

- macOS 26 and iOS 26
- Xcode with Swift 6.4
- `jq`, for `make run-ios`
- [Claude Code](https://claude.com/claude-code), for folder agents

## Getting started

The Mac app is a client of the host, so install the host first. It is built for release, installed in `~/.local/bin`, and kept running by launchd from login on.

```sh
make install-host
make run
```

Open a folder with ⌘O.

`mosaic-host status` lists the open workspaces, and `mosaic-host watch` prints what the host tells its clients as it happens. Both need `~/.local/bin` on your `PATH`.

Run `make install-host` again after a change to MosaicCore. The app and the host are two builds of one protocol.

### The phone

```sh
make run-ios
```

This builds for the first paired iPhone and installs it there. Pass `DEVICE=<udid>` to choose another.

To pair, open Settings on the Mac, choose Pair a Device, and scan the code with the phone's Camera. The phone then lists the Mac's workspaces beside its own.

The phone works only while it can reach the host, so the Mac has to be awake. A file from another device opens read-only.

### Folder agents

```sh
make install-agent
cd ~/some/folder
mosaic-claude
```

`mosaic-claude` starts Claude Code in the folder it is run from, as that folder's agent. Its arguments go on to `claude`, so `mosaic-claude --continue` picks the folder's last conversation back up.

In Mosaic, open the folder or one above it as a workspace and run Talk to Agent from the palette. The command finds the nearest folder at or above what the pane shows that has an agent. A folder has one when a session has spoken for it, or when it holds an `AGENTS.md`.

Two things to know:

- The agent is a Claude Code channel, which is a research preview. Claude Code asks you to confirm the development channel each time a session starts, and channels need a claude.ai or Console login.
- The pane shows what the agent chose to send with its `reply` and `ask` tools. What you type in the terminal, and what it prints there, stay there.

Run `make install-agent` whenever you run `make install-host`.

## Layout

```
app/
├── Mosaic/                 the Mac app
├── Mosaic-iOS/             the iPhone app
├── Config/               Shared.xcconfig: bundle ID, version, deployment targets
├── MosaicCore/             the host and the protocol, a Swift package
│   └── Sources/
│       ├── MosaicProtocol/   what a host and its clients say to each other
│       ├── MosaicCore/       the host, and a client's session with one
│       ├── MosaicIroh/       connections between devices
│       ├── MosaicAgent/      the channel that makes a session a folder's agent
│       ├── mosaic-host/      the host as a program
│       └── mosaic-agent/     the helper Claude Code runs
└── MosaicKit/              the apps' UI, a Swift package
    └── Sources/
        ├── MosaicKit/        workspaces, file viewers, agent chat, pairing, settings
        ├── PaneKit/        the window of workspaces, tabs and panes
        └── MosaicEditor/     the text editor
guides/                   how the host and the agents were built, step by step
scripts/                  mosaic-claude and the host's launchd job
```

Three of the modules are kept apart on purpose. MosaicProtocol depends on nothing. PaneKit knows nothing of Mosaic. MosaicEditor takes a string and gives one back, and knows nothing of files. It has [a README of its own](app/MosaicKit/Sources/MosaicEditor/README.md).

## Make targets

| Target | What it does |
|---|---|
| `make build` | Builds the Mac app |
| `make build-ios` | Builds the iPhone app for the simulator |
| `make test` | Runs every test target through Xcode |
| `make test-fast` | Runs every test but the suites that drive a window, with `swift test` |
| `make run` | Builds and opens the Mac app. `make run-release` for a release build. |
| `make run-ios` | Builds, installs and launches on a connected iPhone. `make run-ios-release` for a release build. |
| `make build-host` | Builds `mosaic-host` |
| `make test-host` | Runs MosaicCore's tests with `swift test` |
| `make install-host` | Installs `mosaic-host` and its launchd job, and restarts it |
| `make uninstall-host` | Stops the host and removes both |
| `make install-agent` | Installs `mosaic-agent` and `mosaic-claude` |
| `make archive`, `make archive-ios` | Archives a release build |

Launch the Mac app with `-preview` to start from a sample layout instead of the saved one. The simulator always does.

## Where things are kept

```
~/.local/bin/
├── mosaic-host
├── mosaic-agent
└── mosaic-claude
~/Library/LaunchAgents/work.hungryfoolish.Mosaic.host.plist
~/Library/Logs/mosaic-host.log
~/Library/Application Support/Mosaic/
├── host.sock                     where clients on this Mac attach
├── agent.sock                    where agents' helpers attach
├── host.key                      the host's identity on the network
├── layouts/<workspace ID>.json   one workspace's layout
└── agents/<hash>/chat.jsonl      one agent's conversation
```

Set `MOSAIC_SUPPORT` to another folder to try a host without touching the real one's files.

## Guides

The two guides in `guides/` are the long form of how the host and the agents work, and why. Each starts with a table of where the code now differs from it.

- [001 — Attach the phone to a host](guides/001-attach-the-phone-to-a-host.md)
- [002 — Talk to a folder's agent](guides/002-talk-to-a-folders-agent.md)
