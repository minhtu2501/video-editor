import Foundation

/// Why a chosen file cannot be used. The app turns each case into an everyday sentence.
public enum ClipProblem: Error, Equatable, Sendable {
    /// Damaged, protected, or not a photo or video at all.
    case unreadable
    /// Moved, renamed or deleted since it was chosen.
    case missing
    /// The file is there, but macOS does not let the app open it.
    case noAccess
    /// Stored online only; its contents are not on this Mac.
    case notOnThisMac
    /// A kind of video this version does not handle yet.
    case unsupported
    /// Another video has the name by now, so the marks made in the earlier one mean nothing.
    case anotherVideo
    /// Another photo has the name by now. It is not used unless the user chooses it.
    case anotherPhoto

    /// Opening it did not come to an end. Most often its disk does not answer.
    case stuck
    /// Those before it did not answer, so nobody has waited for this one, too.
    case notTried

    // The rest only happens on the way from the Photos app.
    /// The Photos app gave nothing, whatever the reason. Most often it is only stored online.
    case notHandedOver
    /// It would have to be fetched, and there is no connection.
    case offline
    /// Nothing moved on for a long time.
    case noAnswer
    /// The disk is almost full.
    case noRoom
    /// The app keeps as many copies as it may.
    case tooMuch
    /// Even alone it is larger than that.
    case tooLarge
    /// All of that is taken by another video, and this one is still empty.
    case roomTaken
    /// It was taken by the video of last time, which has gone since.
    case roomAgain

    init(opening error: Int32) {
        self = switch error {
        case ENOENT, ENOTDIR: .missing
        case EACCES, EPERM: .noAccess
        default: .unreadable
        }
    }

    /// Why this file could not be used, once something has gone wrong with it.
    init(with url: URL) {
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        self = file < 0 ? ClipProblem(opening: errno) : .unreadable
        if file >= 0 { close(file) }
    }
}
