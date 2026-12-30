// Only local builds fetch Spotify's covers, so this isn't in an app that ships at all.
// docs/adr/0005-player-integration-in-local-builds.md says why.
#if PLAYER_INTEGRATION

import Foundation

/// Fetches the covers of Spotify's songs. Spotify doesn't hand over a picture, it says
/// where on its server there is one.
///
/// The address comes from another app, so it isn't believed: only the server that the
/// user was told about gets a request, over HTTPS, and no redirect leads anywhere else.
/// Nothing is kept, neither on disk nor from one request to the next.
nonisolated final class SpotifyCovers: NSObject, URLSessionTaskDelegate, Sendable {
    /// Where Spotify's links are known to point. Nobody has held that against the app yet.
    /// A cover from anywhere else stays a gradient. `covers` names them, so keep it in step.
    static let hosts: Set = ["i.scdn.co"]

    /// Covers are 640 pixels wide and about 100 KB.
    private static let largest = 10_000_000

    private let session: URLSession
    /// What the session really works with. It has a copy of what it was given.
    var configuration: URLSessionConfiguration { session.configuration }

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
    }

    /// The note is what the button "Connect Spotify" says. `scripts/check-build.sh` looks
    /// for that sentence to tell whether this file is in an app, so reword both.
    var covers: LinkedCovers {
        LinkedCovers(
            note: "Covers come from i.scdn.co",
            howToAllow: "Turn it off and on again to see covers too. They come from i.scdn.co."
        ) { await self.cover(at: $0) }
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host() else { return false }
        return hosts.contains(host) && [nil, 443].contains(url.port) && url.user() == nil
    }

    func cover(at link: String) async -> Data? {
        guard let url = URL(string: link), Self.allows(url),
            let (data, response) = try? await session.data(from: url, delegate: self),
            // A redirect that was turned down ends up here, as what it is.
            (response as? HTTPURLResponse)?.statusCode == 200,
            data.count < Self.largest
        else { return nil }
        return data
    }

    /// With the completion handler, because Swift 6.4 crashes while compiling the `async`
    /// spelling of this one.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.allows(request.url) ? request : nil)
    }
}

#endif
