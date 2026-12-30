import CoreMedia

/// When everything is on screen, counted in pictures of the result. The preview, the saved video and the length that is
/// shown beforehand all come from this.
///
/// With fades, the end of a part and the start of the next one share a moment, in which one turns into the other. Nothing
/// that was kept is left out, so the video gets shorter by the time they share.
struct Schedule {
    enum Content: Equatable {
        case title, note
        /// The place of the clip in the plan, and what is kept of it here.
        case part(Int, CMTimeRange)
    }

    struct Entry: Equatable {
        let content: Content
        let first: Int
        let count: Int
        /// How many pictures it shares with the one before it.
        let fade: Int
        var end: Int { first + count }
    }

    private(set) var entries: [Entry] = []
    private(set) var pictureCount = 0
    /// How many pictures it takes until the first one is fully there, and for the last one to go.
    let opening: Int, closing: Int

    /// Half a second between two parts and at the start, a whole one at the end.
    static let fade = 15, longestClosing = 30

    init(_ plan: EditPlan) {
        var contents: [(Content, Int)] = plan.clips.enumerated().flatMap { index, clip in
            clip.keptRanges.map { (.part(index, $0), Assembly.pictures(for: $0.duration)) }
        }
        if !contents.isEmpty {
            if let count = Self.pictures(toRead: plan.look.title) { contents.insert((.title, count), at: 0) }
            if let count = Self.pictures(toRead: plan.look.note) { contents.append((.note, count)) }
        }
        let longest = plan.look.hasFades ? Self.fade : 0
        for (content, count) in contents {
            let fade = min(entries.last.map { Self.fade(in: $0.count, longest: longest) } ?? 0, Self.fade(in: count, longest: longest))
            entries.append(Entry(content: content, first: pictureCount - fade, count: count, fade: fade))
            pictureCount += count - fade
        }
        opening = Self.fade(in: contents.first?.1 ?? 0, longest: longest)
        closing = Self.fade(in: contents.last?.1 ?? 0, longest: plan.look.hasFades ? Self.longestClosing : 0)
    }

    /// Up to a third of a part fades at either end, so that every one is seen by itself for at least another third. What is
    /// left of a fade in a very short part would only look like a flicker, so there the picture simply changes.
    private static func fade(in count: Int, longest: Int) -> Int {
        let fade = min(longest, count / 3)
        return fade < 5 ? 0 : fade
    }

    /// 3.5 seconds, and longer for more than a few words. Nil without any.
    private static func pictures(toRead text: String) -> Int? {
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        return count == 0 ? nil : 105 + max(0, count - 40) * 2
    }
}
