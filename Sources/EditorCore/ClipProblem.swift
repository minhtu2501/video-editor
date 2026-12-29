/// Why a chosen file cannot be used. The app turns each case into an everyday sentence.
public enum ClipProblem: Error, Equatable, Sendable {
    /// Damaged, protected, or not a photo or video at all.
    case unreadable
    /// Moved, renamed or deleted since it was chosen.
    case missing
    /// Stored online only; its contents are not on this Mac.
    case notOnThisMac
    /// A kind of video this version does not handle yet.
    case unsupported
    /// Another video has the name by now, so the marks made in the earlier one are gone.
    case changed
}
