import Foundation
import Synchronization
import Testing

@testable import Synesthia

// This one is in an `#if`, because the code it tests is. `PlayerIntegrationTests` fails if
// the test target ever loses the condition, so these can't vanish without a word.
#if PLAYER_INTEGRATION

/// Where the app goes for Spotify's covers, and where it doesn't. No test uses the network:
/// `MadeUpWeb` answers every request that a session of its configuration makes.
@Suite(.serialized)
struct SpotifyCoversTests {
    private let covers: SpotifyCovers = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MadeUpWeb.self]
        return SpotifyCovers(configuration: configuration)
    }()

    @Test func aCoverIsFetched() async {
        MadeUpWeb.answer { _ in .picture }
        #expect(await covers.cover(at: "https://i.scdn.co/image/ab67") == Data("picture".utf8))
        #expect(MadeUpWeb.requests.map(\.url?.absoluteString) == ["https://i.scdn.co/image/ab67"])
    }

    @Test(arguments: [
        "http://i.scdn.co/image/1",
        "https://scdn.co/image/1",
        "https://mosaic.scdn.co/640/1",
        "https://i.scdn.co.example.com/image/1",
        "https://example.com/i.scdn.co/image/1",
        "https://i.scdn.co@example.com/image/1",
        "https://user:secret@i.scdn.co/image/1",
        "https://i.scdn.co:8443/image/1",
        "file:///etc/hosts",
        "data:image/png;base64,AAAA",
        "spotify:image:1",
        "",
    ])
    func noOtherAddressGetsARequest(link: String) async {
        MadeUpWeb.answer { _ in .picture }
        #expect(await covers.cover(at: link) == nil)
        #expect(MadeUpWeb.requests.isEmpty)
    }

    /// The server that is allowed sends the app somewhere that isn't.
    @Test(arguments: [
        "https://example.com/image/2", "http://i.scdn.co/image/2", "https://i.scdn.co:8443/image/2",
    ])
    func aRedirectLeadsNowhereElse(target: String) async {
        MadeUpWeb.answer { $0.url?.path() == "/image/1" ? .redirect(target) : .picture }
        #expect(await covers.cover(at: "https://i.scdn.co/image/1") == nil)
        #expect(MadeUpWeb.requests.count == 1)
    }

    /// Otherwise the test above would also pass if redirects never worked at all.
    @Test func aRedirectWithinTheServerIsFollowed() async {
        MadeUpWeb.answer {
            $0.url?.path() == "/image/1" ? .redirect("https://i.scdn.co/image/2") : .picture
        }
        #expect(await covers.cover(at: "https://i.scdn.co/image/1") == Data("picture".utf8))
        #expect(MadeUpWeb.requests.count == 2)
    }

    /// The app uses the first of these. The second would keep everything if it could. Asked of
    /// the session itself, because cookies and the cache are no part of what `MadeUpWeb` sees.
    @Test(arguments: [SpotifyCovers(), SpotifyCovers(configuration: .default)])
    func nothingIsKept(covers: SpotifyCovers) {
        let configuration = covers.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func anErrorIsNoCover() async {
        MadeUpWeb.answer { _ in .status(404) }
        #expect(await covers.cover(at: "https://i.scdn.co/image/1") == nil)
    }

    /// What people read before they click has to name every server.
    @Test func theNoteNamesTheServer() {
        let note = String(localized: covers.covers.note)
        for host in SpotifyCovers.hosts { #expect(note.contains(host)) }
    }
}

/// The web, as far as these tests are concerned.
private nonisolated final class MadeUpWeb: URLProtocol, @unchecked Sendable {
    enum Answer {
        case picture
        case redirect(String)
        case status(Int)
    }

    private struct State {
        var requests: [URLRequest] = []
        var answer: @Sendable (URLRequest) -> Answer = { _ in .status(404) }
    }

    private static let state = Mutex(State())

    static var requests: [URLRequest] { state.withLock { $0.requests } }

    static func answer(_ answer: @escaping @Sendable (URLRequest) -> Answer) {
        state.withLock { $0 = State(answer: answer) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = request
        let answer = Self.state.withLock { state in
            state.requests.append(request)
            return state.answer
        }
        switch answer(request) {
        case .picture:
            respond(200)
            client?.urlProtocol(self, didLoad: Data("picture".utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            client?.urlProtocol(
                self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .status(let code):
            respond(code)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func respond(_ status: Int) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
    }
}

#endif
