import SwiftUI

/// What VoiceOver says by itself, for whatever comes up without anybody going there. A banner is gone after eight
/// seconds, and nobody would look for it in the meantime.
enum Announcement: Equatable {
    /// Something went wrong or needs the user. Nothing cuts it off.
    case matters(String)
    /// What the last key has done. The next one may cut it off.
    case passing(String)

    var words: String {
        switch self {
        case .matters(let words), .passing(let words): words
        }
    }

    func post() {
        var words = AttributedString(words)
        if case .matters = self { words.accessibilitySpeechAnnouncementPriority = .high }
        AccessibilityNotification.Announcement(words).post()
    }
}
