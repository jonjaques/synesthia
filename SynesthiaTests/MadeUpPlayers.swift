import AppKit
import Synchronization
import Testing

@testable import Synesthia

/// Music and Spotify as the tests need them: they refuse, hang, quit and come back.
///
/// It takes the place of `AppleEventLine` and gets the very events that would go out, so
/// building them and reading the answers is tried along with everything else. And it
/// blocks like the real thing, which is what makes a hang worth testing.
///
/// The real thing would block the canvas if it were called from the main thread, so that
/// fails whichever test it happens in.
nonisolated final class MadeUpPlayers: PlayerLine {
    struct Player {
        var isRunning = true
        /// What macOS says about it: 0 for allowed, -1743 for refused, -1744 when it would
        /// have to ask.
        var permission = -1744
        var hangs = false
        /// Events that it hangs on, while it goes on answering others.
        var hangsOn: Set<String> = []
        /// An event that is too much for it.
        var quitsOn: String?
        var state: ScriptingCode = "kPSP"
        var title = "heart pt. 6"
        var artist = "Kendrick Lamar"
        var album = "GNX"
        /// As scripting spells it, which for Music is hexadecimal.
        var identity = "3D8BE099537BFE4F"
        var seconds = 30.0
        /// Where it is at the moment, for one that really goes on. Without an answer it is at `seconds`.
        var place: (@Sendable () -> Double?)?
        /// Somebody has sent it to another place.
        var goes: (@Sendable (Double) -> Void)?
        /// What it answers when asked for a property of the cover. Nothing is an error.
        var cover: [String: Cover] = [:]

        func isHanging(on event: String) -> Bool { isRunning && (hangs || hangsOn.contains(event)) }
    }

    enum Cover {
        case picture(Data)
        case link(String)
        case missingValue
    }

    struct Sent: Equatable {
        let player: String
        let what: String
    }

    private struct State {
        var players: [String: Player]
        var sent: [Sent] = []
        var arrived: [Sent] = []
        var questions = 0
    }

    private let state: Mutex<State>

    init(music: Player = Player(), spotify: Player = Player()) {
        state = Mutex(State(players: ["music": music, "spotify": spotify]))
    }

    // MARK: - What the tests do and see

    func change(_ player: MediaPlayer, _ change: (inout Player) -> Void) {
        state.withLock { change(&$0.players[player.id]!) }
    }

    func isRunning(_ player: MediaPlayer) -> Bool { state.withLock { $0.players[player.id]!.isRunning } }

    /// Everything a Player has acted on, as `Next` for a command and as `get pPos` or
    /// `set pPos` for a property. What it hung on isn't in here.
    var sent: [Sent] { state.withLock { $0.sent } }

    func sent(to player: MediaPlayer) -> [String] { sent.filter { $0.player == player.id }.map(\.what) }

    /// The same with what it hung on, or is hanging on.
    func arrived(at player: MediaPlayer) -> [String] {
        state.withLock { $0.arrived }.filter { $0.player == player.id }.map(\.what)
    }

    /// How often macOS had to put up its dialog.
    var questions: Int { state.withLock { $0.questions } }

    // MARK: - PlayerLine

    func send(
        _ event: NSAppleEventDescriptor, timeout: Duration, mayAsk: Bool
    ) throws(AppleEventError) -> NSAppleEventDescriptor {
        checkThread()
        let id = Self.player(of: event)
        let what = Self.name(of: event)
        let isAllowed = permission(id, mayAsk: mayAsk)
        guard isAllowed == 0 else { throw AppleEventError(code: isAllowed) }

        let deadline = ContinuousClock.now + timeout
        state.withLock { state in
            state.arrived.append(Sent(player: id, what: what))
            if state.players[id]!.quitsOn == what { state.players[id]!.isRunning = false }
        }
        while state.withLock({ $0.players[id]!.isHanging(on: what) }) {
            guard ContinuousClock.now < deadline else { throw .timeout }
            Thread.sleep(forTimeInterval: 0.002)
        }
        let player: Player? = state.withLock { state in
            guard state.players[id]!.isRunning else { return nil }
            state.sent.append(Sent(player: id, what: what))
            if what == "set pPos" {
                state.players[id]!.seconds = event.paramDescriptor(forKeyword: 0x6461_7461)!.doubleValue
            }
            return state.players[id]!
        }
        guard let player else { throw AppleEventError(code: -609) }
        if what == "set pPos" { player.goes?(player.seconds) }
        switch what {
        case "get pPlS": return NSAppleEventDescriptor(enumCode: player.state.value)
        case "get pnam": return NSAppleEventDescriptor(string: player.title)
        case "get pArt": return NSAppleEventDescriptor(string: player.artist)
        case "get pAlb": return NSAppleEventDescriptor(string: player.album)
        case "get pPIS", "get ID  ": return NSAppleEventDescriptor(string: player.identity)
        case "get pPos": return NSAppleEventDescriptor(double: player.place?() ?? player.seconds)
        case "get pRaw", "get pPCT", "get aUrl":
            switch player.cover[what] {
            case .picture(let data):
                return NSAppleEventDescriptor(descriptorType: ScriptingCode("PNGf").value, data: data)!
            case .link(let link): return NSAppleEventDescriptor(string: link)
            case .missingValue: return NSAppleEventDescriptor(typeCode: ScriptingCode("msng").value)
            case nil: throw AppleEventError(code: -1728)
            }
        default: return .null()
        }
    }

    func permission(for player: MediaPlayer, mayAsk: Bool) -> Int {
        checkThread()
        return permission(player.id, mayAsk: mayAsk)
    }

    /// With `mayAsk` and no answer yet this blocks, like macOS's dialog, until a test
    /// changes `permission`.
    private func permission(_ id: String, mayAsk: Bool) -> Int {
        let answer = state.withLock { state in
            let player = state.players[id]!
            guard player.isRunning else { return -600 }
            if player.permission == -1744, mayAsk { state.questions += 1 }
            return player.permission
        }
        guard answer == -1744, mayAsk else { return answer }
        while true {
            let answer = state.withLock { $0.players[id]!.permission }
            if answer != -1744 { return answer }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    private func checkThread() {
        if Thread.isMainThread { Issue.record("a Player was called from the main thread") }
    }

    // MARK: - Reading events

    /// The Player an event is addressed to.
    static func player(of event: NSAppleEventDescriptor) -> String {
        let address = event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))!
        let bundleID = String(decoding: address.data, as: UTF8.self)
        return MediaPlayer.all.first { $0.bundleID == bundleID }!.id
    }

    /// `Next`, `get pPos`, `set pPos`.
    static func name(of event: NSAppleEventDescriptor) -> String {
        guard spelled(event.eventClass) == "core" else { return spelled(event.eventID) }
        let object = event.paramDescriptor(forKeyword: keyDirectObject)!
        let property = object.forKeyword(AEKeyword(keyAEKeyData))!.typeCodeValue
        return (spelled(event.eventID) == "setd" ? "set " : "get ") + spelled(property)
    }

    static func spelled(_ code: FourCharCode) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }
}
