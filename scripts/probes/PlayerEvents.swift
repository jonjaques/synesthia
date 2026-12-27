import AppKit
import CoreServices

/// Apple Events to one Player, made here and sent with `AESendMessage`, the way
/// `PlayerRemote` is to do it in 2.0. Every call blocks until the Player answers, and the first
/// one until somebody has answered macOS, so none belongs on the main thread.
nonisolated struct PlayerEvents: Sendable {
    let player: Player

    struct Answer {
        /// 0, or what macOS or the Player had against it.
        var code: Int
        var milliseconds: Double
        var value: NSAppleEventDescriptor?
    }

    // MARK: - What macOS allows

    /// Asks macOS, which answers without asking anybody. 0 is yes, -1743 no, -1744 not
    /// asked yet, and -600 that the Player isn't running.
    func permission() -> Int {
        guard let target = target.aeDesc else { return Int(errAECoercionFail) }
        return Int(AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false))
    }

    // MARK: - Events

    func get(_ object: NSAppleEventDescriptor) -> Answer {
        send(event("getd", object))
    }

    func set(_ object: NSAppleEventDescriptor, to value: NSAppleEventDescriptor) -> Answer {
        let event = event("setd", object)
        event.setParam(value, forKeyword: code("data"))
        return send(event)
    }

    /// `property of container`, or of the app.
    static func property(
        _ name: String, of container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor {
        specifier(
            type: "prop", container: container, form: "prop",
            data: NSAppleEventDescriptor(typeCode: code(name)))
    }

    /// The first `element of container`.
    static func first(_ element: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(type: element, container: container, form: "indx", data: NSAppleEventDescriptor(int32: 1))
    }

    private static func specifier(
        type: String, container: NSAppleEventDescriptor, form: String, data: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(type)), forKeyword: code("want"))
        record.setDescriptor(container, forKeyword: code("from"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(data, forKeyword: code("seld"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    private var target: NSAppleEventDescriptor {
        player.bundleID == Player.madeUp.bundleID
            ? .currentProcess() : NSAppleEventDescriptor(bundleIdentifier: player.bundleID)
    }

    private func event(_ id: String, _ object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: code("core"), eventID: code(id), targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: code("----"))
        return event
    }

    private func send(_ event: NSAppleEventDescriptor) -> Answer {
        let began = ContinuousClock.now
        var reply = AppleEvent()
        // Two minutes, in ticks of 1/60 s, because somebody may have to find the question first.
        let status = AESendMessage(event.aeDesc, &reply, AESendMode(kAEWaitReply), 120 * 60)
        let took = (ContinuousClock.now - began) / .milliseconds(1)
        guard status == noErr else { return Answer(code: Int(status), milliseconds: took) }
        let answer = NSAppleEventDescriptor(aeDescNoCopy: &reply)
        let error = answer.paramDescriptor(forKeyword: code("errn")).map { Int($0.int32Value) } ?? 0
        return Answer(
            code: error, milliseconds: took, value: answer.paramDescriptor(forKeyword: code("----")))
    }
}

/// Lets this app answer as a Player would, so that the probe can be tried without one
/// and without a question. An app may always send events to itself.
///
/// It takes the specifiers apart again, so it would notice one that is put together
/// wrongly. It can't say whether Music and Spotify agree.
final class MadeUpPlayer: NSObject {
    private nonisolated static let began = ContinuousClock.now
    private nonisolated(unsafe) static var jumped = 0.0
    private static let shared = MadeUpPlayer()
    /// Without anything in it, because the sandbox allows no more.
    nonisolated static let saysAfterJump = "com.jonjaques.Synesthia.probes.jumped"

    static func start() {
        for id in ["getd", "setd"] {
            NSAppleEventManager.shared().setEventHandler(
                shared, andSelector: #selector(answer(_:reply:)), forEventClass: code("core"),
                andEventID: code(id))
        }
    }

    private nonisolated static var position: Double {
        (ContinuousClock.now - began) / .seconds(1) + jumped
    }

    @objc nonisolated func answer(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let object = event.paramDescriptor(forKeyword: code("----"))
        let path = Self.path(object)
        var value: NSAppleEventDescriptor?
        switch (fourCharacters(event.eventID), path) {
        case ("getd", ["pPlS"]): value = NSAppleEventDescriptor(enumCode: code("kPSP"))
        case ("getd", ["pPos"]): value = NSAppleEventDescriptor(double: Self.position)
        case ("getd", ["pDur", "pTrk"]): value = NSAppleEventDescriptor(double: 215)
        case ("getd", ["pRaw", "cArt 1", "pTrk"]):
            value = NSAppleEventDescriptor(
                descriptorType: code("tdta"),
                data: Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 96))
            )
        case ("getd", ["aUrl", "pTrk"]):
            value = NSAppleEventDescriptor(string: "https://covers.example.com/image/1234")
        case ("setd", ["pPos"]):
            let wanted = event.paramDescriptor(forKeyword: code("data"))?.doubleValue ?? 0
            Self.jumped += wanted - Self.position
            // Before the answer, which is the harder case for whoever waits for it.
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name(Self.saysAfterJump), object: nil, deliverImmediately: true)
            return
        default:
            reply.setParam(NSAppleEventDescriptor(int32: -1728), forKeyword: code("errn"))
        }
        if let value { reply.setParam(value, forKeyword: code("----")) }
    }

    /// `pRaw of cArt 1 of pTrk` as a list, from the inside out.
    private nonisolated static func path(_ object: NSAppleEventDescriptor?) -> [String] {
        guard let object, let record = object.coerce(toDescriptorType: code("reco")),
            let data = record.forKeyword(code("seld"))
        else { return [] }
        let name =
            record.forKeyword(code("form"))?.enumCodeValue == code("indx")
            ? "\(fourCharacters(record.forKeyword(code("want"))?.typeCodeValue ?? 0)) \(data.int32Value)"
            : fourCharacters(data.typeCodeValue)
        return [name] + path(record.forKeyword(code("from")))
    }
}
