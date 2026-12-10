import Foundation

/// Reads what is typed into a browser's address field, and says how an address is shown there.
enum BrowserAddress {

    /// What the field says while it is empty.
    static let placeholder = "Search or enter website"

    /// Where what was typed leads: the address it is, or a search for it. Nil when nothing was typed.
    ///
    /// Text is an address when it names its scheme, as `https://example.com` does, or when it starts with
    /// something a site could be called: a name with a dot in it, `localhost`, or a number such as
    /// `127.0.0.1`, each with or without a port and a path. Anything else is searched for, as is anything with
    /// a space in it.
    ///
    /// A site named without a scheme is asked for over HTTPS. One on this device or the network around it is
    /// asked over HTTP, since a server being worked on seldom has a certificate.
    static func url(for typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard !text.contains(where: \.isWhitespace) else { return search(for: text) }

        if text.lowercased().hasPrefix("about:") {
            return URL(string: text) ?? search(for: text)
        }
        if let scheme = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) {
            // A scheme the browser can't show is no address to it.
            let name = text[scheme].dropLast(3).lowercased()
            guard schemes.contains(name), let url = URL(string: text), url.host() != nil || url.isFileURL else {
                return search(for: text)
            }
            return url
        }

        let authority = String(text.prefix { !"/?#".contains($0) })
        guard let host = host(in: authority) else { return search(for: text) }
        return URL(string: "\(isLocal(host) ? "http" : "https")://\(text)") ?? search(for: text)
    }

    /// A search for some words.
    static func search(for words: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: words)]
        return components?.url
    }

    /// What the field shows for a page while it isn't being typed in: the site's name, without the `www.` and
    /// with its port when it has one.
    static func title(for url: URL) -> String {
        if url.isFileURL { return url.lastPathComponent }
        guard var host = url.host() else { return url.absoluteString }
        // What is left has to be a site's name still: `www.com` is one as it stands.
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The schemes a browser pane shows. A link to anything else is handed to the system.
    static let schemes: Set<String> = ["http", "https", "file", "about", "blob", "data"]

    // MARK: Hosts

    /// The host named by the start of an address, without its port, or nil when it isn't one.
    private static func host(in authority: String) -> String? {
        var host = authority
        // An IPv6 address is written in brackets, with the port after them.
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return nil }
            let port = host[host.index(after: end)...]
            guard port.isEmpty || isPort(port) else { return nil }
            host = String(host[...end])
            return host.count > 2 ? host : nil
        }
        if let colon = host.lastIndex(of: ":") {
            guard isPort(host[colon...]) else { return nil }
            host = String(host[..<colon])
        }
        guard !host.isEmpty, !host.contains("@") else { return nil }
        if host.lowercased() == "localhost" || isNumeric(host) { return host }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let last = labels.last, last.count > 1, last.allSatisfy(\.isLetter) else { return nil }
        let isName = labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
        return isName ? host : nil
    }

    /// Whether some text is a colon and a port's number.
    private static func isPort(_ text: Substring) -> Bool {
        text.first == ":" && text.count > 1 && text.dropFirst().allSatisfy(\.isASCIIDigit)
    }

    /// Whether a host is four numbers with dots between them.
    private static func isNumeric(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            part.count <= 3 && part.allSatisfy(\.isASCIIDigit) && Int(part).map { $0 < 256 } == true
        }
    }

    /// Whether a host is on this device or the network around it.
    private static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || isNumeric(host)
            || host.hasPrefix("[")
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
