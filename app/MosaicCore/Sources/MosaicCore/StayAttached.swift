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
