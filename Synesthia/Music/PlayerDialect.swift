#if MUSIC_APP_SOURCE

import Foundation

/// Everything Synesthia asks a Player or tells it to do.
nonisolated enum PlayerCommand: CaseIterable, Sendable {
    case playPause, nextTrack, previousTrack
    /// What it is doing and what is playing.
    case state, title, artist, album, identity
    /// Where in the song it is, and going somewhere else in it.
    case position, jump
    case cover
}

/// How one Player wants to be spoken to, as the four-letter codes of its scripting
/// dictionary. What both dictionaries have in common is in `event(_:to:value:)`.
///
/// There is a row for every Player with `isScriptable`, and no field is optional. So
/// a Player either understands every command or none, and `PlayerDialectTests` builds
/// them all.
nonisolated struct PlayerDialect: Sendable {
    enum Cover: Equatable, Sendable {
        /// It hands over the picture, in the first of these properties of its first
        /// artwork that has one.
        case picture([ScriptingCode])
        /// It says where on the web the picture is.
        case link(ScriptingCode)
    }

    /// The suite that play, next and previous belong to.
    let suite: ScriptingCode
    /// The property of a track that its broadcasts call it by.
    let identity: ScriptingCode
    let cover: Cover

    /// Music's codes are from its own dictionary, `com.apple.Music.sdef` inside
    /// Music.app on macOS 27, and a test looks them up there. `raw data` is the original
    /// JPEG or PNG. `data` is Music's own conversion of it, for covers without one.
    ///
    /// Spotify's are from published copies of `Spotify.sdef`, which didn't change
    /// between 2018 and 2025. Nobody has held them against the app yet, because it
    /// wasn't installed. `artwork` is in there as well, and "will never be set".
    private static let all: [MediaPlayer.ID: PlayerDialect] = [
        MediaPlayer.music.id: PlayerDialect(
            suite: "hook", identity: "pPIS", cover: .picture(["pRaw", "pPCT"])),
        MediaPlayer.spotify.id: PlayerDialect(
            suite: "spfy", identity: "ID  ", cover: .link("aUrl")),
    ]

    static func of(_ player: MediaPlayer) -> PlayerDialect? { all[player.id] }

    // MARK: - Building events

    /// The event for a command. `value` is where to go, for `jump`.
    func event(
        _ command: PlayerCommand, to player: MediaPlayer, value: Double = 0
    ) -> NSAppleEventDescriptor {
        switch command {
        case .playPause: Self.event(suite, "PlPs", to: player)
        case .nextTrack: Self.event(suite, "Next", to: player)
        case .previousTrack: Self.event(suite, "Prev", to: player)
        case .state: Self.get(Self.property("pPlS"), from: player)
        case .title: Self.get(Self.property("pnam", of: Self.currentTrack), from: player)
        case .artist: Self.get(Self.property("pArt", of: Self.currentTrack), from: player)
        case .album: Self.get(Self.property("pAlb", of: Self.currentTrack), from: player)
        case .identity: Self.get(Self.property(identity, of: Self.currentTrack), from: player)
        case .position: Self.get(Self.property("pPos"), from: player)
        case .jump: Self.set(Self.property("pPos"), to: NSAppleEventDescriptor(double: value), in: player)
        case .cover: coverEvents(to: player)[0]
        }
    }

    /// Every way to ask for the cover, the best one first.
    func coverEvents(to player: MediaPlayer) -> [NSAppleEventDescriptor] {
        switch cover {
        case .picture(let properties):
            let artwork = Self.element("cArt", 1, of: Self.currentTrack)
            return properties.map { Self.get(Self.property($0, of: artwork), from: player) }
        case .link(let property):
            return [Self.get(Self.property(property, of: Self.currentTrack), from: player)]
        }
    }

    private static func event(
        _ suite: ScriptingCode, _ id: ScriptingCode, to player: MediaPlayer
    ) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: suite.value, eventID: id.value,
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: player.bundleID),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func get(
        _ object: NSAppleEventDescriptor, from player: MediaPlayer
    ) -> NSAppleEventDescriptor {
        let event = event("core", "getd", to: player)
        event.setParam(object, forKeyword: keyDirectObject)
        return event
    }

    private static func set(
        _ object: NSAppleEventDescriptor, to value: NSAppleEventDescriptor, in player: MediaPlayer
    ) -> NSAppleEventDescriptor {
        let event = event("core", "setd", to: player)
        event.setParam(object, forKeyword: keyDirectObject)
        event.setParam(value, forKeyword: AEKeyword(keyAEData))
        return event
    }

    // MARK: - Naming things

    private static var currentTrack: NSAppleEventDescriptor { property("pTrk") }

    /// `property of container`. Without a container it belongs to the app itself.
    private static func property(
        _ code: ScriptingCode, of container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor {
        specifier(
            "prop", form: OSType(formPropertyID), NSAppleEventDescriptor(typeCode: code.value), of: container)
    }

    private static func element(
        _ type: ScriptingCode, _ index: Int32, of container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        specifier(
            type, form: OSType(formAbsolutePosition), NSAppleEventDescriptor(int32: index), of: container)
    }

    private static func specifier(
        _ type: ScriptingCode, form: OSType, _ key: NSAppleEventDescriptor,
        of container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(
            NSAppleEventDescriptor(typeCode: type.value), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        return record.coerce(toDescriptorType: typeObjectSpecifier) ?? record
    }

    // MARK: - Reading answers

    /// What a Player says about its own state, in the codes both of them use. Winding
    /// is playing. Nil for a code that isn't one.
    static func state(_ answer: NSAppleEventDescriptor) -> PlayerState? {
        switch ScriptingCode(answer.enumCodeValue) {
        case "kPSP", "kPSF", "kPSR": .playing
        case "kPSp": .paused
        case "kPSS": .stopped
        default: nil
        }
    }

    static func text(_ answer: NSAppleEventDescriptor) -> String? {
        // `missing value`, which would read as "msng".
        guard answer.descriptorType != typeType else { return nil }
        return answer.stringValue
    }

    /// `doubleValue` is 0 for what isn't a number, and 0 is a place in a song.
    static func number(_ answer: NSAppleEventDescriptor) -> Double? {
        answer.coerce(toDescriptorType: typeIEEE64BitFloatingPoint)?.doubleValue
    }

    /// The id of a track as its broadcast spells it. Music's scripting says it in
    /// hexadecimal and its notification as a signed number. Told apart, every pause
    /// would look like a new track.
    func identity(_ answer: NSAppleEventDescriptor) -> String? {
        guard let text = Self.text(answer) else { return nil }
        guard identity == "pPIS" else { return text }
        return UInt64(text, radix: 16).map { String(Int64(bitPattern: $0)) } ?? text
    }
}

nonisolated enum PlayerState: Sendable {
    case playing, paused, stopped
}

/// A four-letter code, written the way a dictionary spells it.
nonisolated struct ScriptingCode: ExpressibleByStringLiteral, Equatable, Sendable {
    let value: FourCharCode

    init(_ value: FourCharCode) { self.value = value }

    init(stringLiteral text: StaticString) {
        precondition(text.utf8CodeUnitCount == 4, "a code has four characters")
        value = text.withUTF8Buffer { $0.reduce(0) { $0 << 8 | FourCharCode($1) } }
    }
}

#endif
