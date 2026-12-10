import MosaicCore
import MosaicProtocol
import SwiftUI

/// The devices that may attach to this Mac's host, and the way to add one.
struct DevicesSection: View {
    @Environment(AppState.self) private var state
    @State private var isPairing = false

    var body: some View {
        Section {
            ForEach(state.pairedDevices) { device in
                SettingsRow(
                    icon: FileEntry.deviceIcon(named: device.name), title: device.name,
                    detail: "Paired \(device.added.formatted(date: .abbreviated, time: .omitted))"
                ) {
                    SettingsRowMenu {
                        Button("Remove", role: .destructive) {
                            Task { try? await state.session.forget(device: device.id) }
                        }
                    }
                }
            }
            Button("Pair a Device…") {
                isPairing = true
            }
            .disabled(state.session.status != .attached)
        } header: {
            Text("Devices")
        } footer: {
            Text("A paired device shows this Mac’s workspaces, arranged as they are here, and can read the files in them.")
        }
        .sheet(isPresented: $isPairing) {
            PairingSheet()
        }
    }
}

/// A code for one device to pair with this Mac's host, shown until a device has used it.
struct PairingSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var offer: Loaded?
    /// Changed to ask the host for another code.
    @State private var attempt = 0

    private enum Loaded {
        case offer(PairingOffer)
        case failed
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Pair a Device")
                .font(.headline)

            switch offer {
            case .offer(let offer):
                code(for: offer)
            case .failed:
                Text("Mosaic’s host couldn’t make a code. Check that it is running and that this Mac is online.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { attempt += 1 }
            case nil:
                ProgressView()
                    .frame(width: 224, height: 224)
            }

            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(width: 320)
        .task(id: attempt) {
            offer = nil
            // The host starts listening for other devices the first time it is asked, which takes a moment.
            offer = (try? await state.session.offerPairing()).map(Loaded.offer) ?? .failed
        }
        .onChange(of: state.pairedDevices.map(\.id)) { before, after in
            // A device that wasn't there is the one that used this code.
            if !Set(after).isSubset(of: before) {
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func code(for offer: PairingOffer) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            if timeline.date < offer.expires {
                if let image = PairingCode(offer).qrCode {
                    image
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 200, height: 200)
                        // A camera needs the white margin, which a dark window wouldn't give it.
                        .padding(12)
                        .background(.white, in: .rect(cornerRadius: 8))
                        .accessibilityLabel("Pairing code")
                }
                Text("Point the iPhone’s camera at this code, then open the link in Mosaic.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("The code works once, for \(Text(timerInterval: timeline.date...offer.expires, countsDown: true)).")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text("This code has expired.")
                    .foregroundStyle(.secondary)
                Button("New Code") { attempt += 1 }
            }
        }
    }
}

/// The hosts on other devices that this one is paired with.
struct HostsSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Section {
            ForEach(state.hosts) { host in
                LabeledContent {
                    Button("Remove", role: .destructive) {
                        state.forget(host)
                    }
                } label: {
                    Text(host.name)
                    Text(state.isAttached(host) ? "Connected" : "Not connected")
                }
            }
            if state.hosts.isEmpty {
                Text("None yet.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Macs")
        } footer: {
            Text("To see a Mac’s workspaces here, open Mosaic’s settings on the Mac, choose Pair a Device, and point this device’s camera at the code.")
        }
    }
}

/// Asks before pairing with the host a link names, and says when it didn't work. A link can come from
/// anywhere, so opening one is never enough by itself.
struct PairingPrompt: ViewModifier {
    @Environment(AppState.self) private var state
    @State private var code: PairingCode?
    @State private var hasFailed = false

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                if let code = PairingCode(url) {
                    self.code = code
                } else {
                    state.router.handle(url)
                }
            }
            .alert("Pair with “\(code?.hostName ?? "")”?", isPresented: isAsking, presenting: code) { code in
                Button("Pair") {
                    Task {
                        do {
                            try await state.pair(code)
                        } catch {
                            hasFailed = true
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its workspaces will be listed on this device, and files you open from them are copied here.")
            }
            .alert("Couldn’t Pair", isPresented: $hasFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The code may have been used or have expired, or the Mac couldn’t be reached. Make a new code on the Mac and try again.")
            }
    }

    private var isAsking: Binding<Bool> {
        Binding { code != nil } set: { if !$0 { code = nil } }
    }
}
