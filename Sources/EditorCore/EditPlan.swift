import CoreMedia
import Foundation

/// Everything the user has decided: which clips, in which order, which parts of each to keep, how it should look, and with
/// which music.
public struct EditPlan: Codable, Equatable, Sendable {
    public var clips: [Clip]
    public var look: Look
    /// None unless the user chooses some.
    public var music: Music?

    /// What a template may exchange or take away again.
    public enum Piece: String, Codable, Sendable { case title, music, backdrop }
    /// What a template has brought and the user has not decided since. Everything else is the user's own, also if it happens to be
    /// the same, and in work that says nothing about it.
    public var fromTemplate: Set<Piece> = []
    /// The user has said that there shall be none. Otherwise none only means that nobody has chosen any yet.
    public private(set) var hasDeclinedMusic = false

    /// The user has decided about this piece, even if it is as it was.
    public mutating func decide(_ piece: Piece) {
        fromTemplate.remove(piece)
        if piece == .music { hasDeclinedMusic = music == nil }
    }

    public init(clips: [Clip] = [], look: Look = Look(), music: Music? = nil) {
        self.clips = clips
        self.look = look
        self.music = music
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clips = try container.decode([Clip].self, forKey: .clips)
        // Not there before version 1.3. A video that was begun then is finished like a new one.
        look = try container.decodeIfPresent(Look.self, forKey: .look) ?? decoder.userInfo[.newLook] as? Look ?? Look()
        // Not there before version 1.4.
        music = try container.decodeIfPresent(Music.self, forKey: .music)
        // Not there before version 1.6.
        fromTemplate = try container.decodeIfPresent(Set<Piece>.self, forKey: .fromTemplate) ?? []
        hasDeclinedMusic = try container.decodeIfPresent(Bool.self, forKey: .hasDeclinedMusic) ?? false
    }

    public subscript(id: Clip.ID) -> Clip? {
        get { clips.first { $0.id == id } }
        set {
            guard let index = clips.firstIndex(where: { $0.id == id }), let newValue else { return }
            clips[index] = newValue
        }
    }

    /// How long the video will be.
    public var duration: CMTime { CMTimeMultiply(Assembly.frameDuration, multiplier: Int32(Schedule(self).pictureCount)) }

    /// Where to go on after a clip has been removed: to the one after it, or else before it.
    public func neighbor(of id: Clip.ID) -> Clip.ID? {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return nil }
        return clips.indices.contains(index + 1) ? clips[index + 1].id : index > 0 ? clips[index - 1].id : nil
    }

    public mutating func move(_ id: Clip.ID, by offset: Int) {
        guard let index = clips.firstIndex(where: { $0.id == id }),
              clips.indices.contains(index + offset) else { return }
        clips.swapAt(index, index + offset)
    }

    /// Puts a clip where another one is now. That one and those in between make room.
    public mutating func move(_ id: Clip.ID, toPlaceOf other: Clip.ID) {
        guard let from = clips.firstIndex(where: { $0.id == id }), let to = clips.firstIndex(where: { $0.id == other }) else { return }
        clips.insert(clips.remove(at: from), at: to)
    }

    public enum Order: Sendable { case name, dateTaken }

    /// Clips that are equal in this respect stay in the order they have.
    public mutating func sort(by order: Order) {
        clips = clips.enumerated().sorted { one, other in
            switch order {
            case .name:
                let result = one.element.url.lastPathComponent.localizedStandardCompare(other.element.url.lastPathComponent)
                if result != .orderedSame { return result == .orderedAscending }
            case .dateTaken:
                let dates = (one.element.taken ?? .distantFuture, other.element.taken ?? .distantFuture)
                if dates.0 != dates.1 { return dates.0 < dates.1 }
            }
            return one.offset < other.offset
        }.map(\.element)
    }
}

extension CodingUserInfoKey {
    /// The `Look` of a new video, for work that says nothing about it.
    static let newLook = CodingUserInfoKey(rawValue: "newLook")!
}

/// What the app adds to the photos and videos. All of it but the words is there from the start.
public struct Look: Codable, Equatable, Sendable {
    /// What is seen beside a picture that does not fill the video, and behind words.
    public enum Backdrop: String, Codable, CaseIterable, Sendable {
        /// The picture itself, large and blurred.
        case soft
        case cream, slate, black
    }

    public var backdrop = Backdrop.soft
    /// Parts turn into each other, and the whole video begins and ends softly.
    public var hasFades = true
    /// Photos grow a little while they are shown.
    public var hasPhotoMotion = true
    /// Words before the first and after the last picture. Empty for none.
    public var title = ""
    public var note = ""
    /// Drawn around these words. Nil for none, and in work from before version 1.6.
    public var accent: Accent?

    public init(hasPhotoMotion: Bool = true) { self.hasPhotoMotion = hasPhotoMotion }

    /// Only what is in the clips, as while picking parts.
    static let plain = {
        var look = Look()
        look.backdrop = .black
        look.hasFades = false
        look.hasPhotoMotion = false
        return look
    }()

    /// More would be too small to read, or gone before it is read.
    public static let mostLetters = 80

    /// As they are counted and shown: in one piece, whatever they were copied from.
    public static func tidy(_ words: String) -> String {
        words.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// As much of them as gets into the video. Nobody can choose more, so this is for a file that says otherwise.
    static func shown(_ words: String) -> String { String(tidy(words).prefix(mostLetters)) }
}

/// One item on the timeline. All times count from the clip's first picture.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public enum Media: Codable, Equatable, Sendable {
        case video(URL)
        case photo(URL)
    }

    public let id: UUID
    public internal(set) var media: Media
    public internal(set) var duration: CMTime
    /// When each picture appears. Phones do not space them evenly.
    public internal(set) var pictureStarts: [CMTime]
    /// When it was taken, if the camera noted it.
    public internal(set) var taken: Date?
    /// What the file was like when it was opened.
    public internal(set) var file: FileStamp?
    public var moments: [Moment] = []
    /// Nil if nobody has looked, as in work from before version 1.3.
    public internal(set) var hasSound: Bool?
    /// Never false but nil, which is what work from before version 1.3 says.
    private var muted: Bool?
    /// The video is shown without its sound.
    public var isMuted: Bool {
        get { muted == true }
        set { muted = newValue ? true : nil }
    }

    public init(id: UUID = UUID(), media: Media, duration: CMTime, pictureStarts: [CMTime], taken: Date? = nil, file: FileStamp? = nil,
                hasSound: Bool? = nil) {
        self.id = id
        self.media = media
        self.duration = duration
        self.pictureStarts = pictureStarts
        self.taken = taken
        self.file = file
        self.hasSound = hasSound
    }

    public var url: URL {
        switch media {
        case .video(let url), .photo(let url): url
        }
    }
}

extension Clip {
    /// Whether the clip that was opened just now shows something else, whatever its file is called.
    public func isAnother(than found: Clip) -> Bool {
        guard let file, let other = found.file else { return !isPhoto && duration != found.duration }
        return file != other
    }

    /// Goes on with a file that was opened again, perhaps in another place. The marks only stay if it is the same video.
    mutating func takeOver(_ found: Clip) {
        let isAnother = isAnother(than: found)
        media = found.media
        pictureStarts = found.pictureStarts
        file = found.file
        hasSound = found.hasSound
        guard isAnother else { return }
        isMuted = false
        taken = found.taken
        guard !isPhoto else { return }
        duration = found.duration
        moments = []
    }
}

/// A photo is a clip that is always kept in full. Only how long it is shown can change.
extension Clip {
    public init(photo url: URL, taken: Date? = nil, file: FileStamp? = nil) {
        self.init(media: .photo(url), duration: CMTime(value: 5, timescale: 1), pictureStarts: [.zero], taken: taken, file: file)
    }

    public var isPhoto: Bool { if case .photo = media { true } else { false } }

    public func canShowLonger(by seconds: Int) -> Bool {
        isPhoto && (2...15).contains(duration.seconds + Double(seconds))
    }

    /// Fewer seconds when negative.
    public mutating func showLonger(by seconds: Int) {
        guard canShowLonger(by: seconds) else { return }
        duration = duration + CMTime(value: CMTimeValue(seconds), timescale: 1)
    }
}

/// A part the user chose to keep. `end == nil` means "Stop Keeping Here" was not pressed yet,
/// so the moment runs to the end of the clip.
public struct Moment: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var start: CMTime
    public var end: CMTime?
}

extension Clip {
    /// Shorter moments could fall between two pictures of the 30-per-second result and vanish.
    static let shortestMoment = CMTime(value: 1, timescale: 30)

    public var isKeptInFull: Bool { moments.isEmpty }

    public var unfinishedMoment: Moment? { moments.first { $0.end == nil } }

    public func range(of moment: Moment) -> CMTimeRange {
        CMTimeRange(start: moment.start, end: moment.end ?? duration)
    }

    /// The half-open `[start, end)` parts that end up in the finished video, in source order, never overlapping.
    public var keptRanges: [CMTimeRange] {
        if moments.isEmpty { return [CMTimeRange(start: .zero, duration: duration)] }
        var result: [CMTimeRange] = []
        for range in moments.map(range(of:)).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, range.start < last.end {
                result[result.count - 1] = last.union(range)
            } else {
                result.append(range)
            }
        }
        return result
    }

    public var keptDuration: CMTime {
        keptRanges.reduce(.zero) { $0 + $1.duration }
    }

    public func canKeep(from time: CMTime) -> Bool {
        let start = startOfPicture(at: time)
        guard duration - start >= Self.shortestMoment else { return false }
        return unfinishedMoment.map { start < $0.start } ?? true
    }

    public func canStopKeeping(at time: CMTime) -> Bool {
        guard let unfinishedMoment else { return false }
        return startOfPicture(at: time) - unfinishedMoment.start >= Self.shortestMoment
    }

    public mutating func keepFromHere(at time: CMTime) {
        guard canKeep(from: time) else { return }
        // Starting again earlier leaves the unfinished moment running to the end of the clip.
        if let index = moments.firstIndex(where: { $0.end == nil }) { moments[index].end = duration }
        moments.append(Moment(start: startOfPicture(at: time), end: nil))
        moments.sort { $0.start < $1.start }
    }

    public mutating func stopKeepingHere(at time: CMTime) {
        guard canStopKeeping(at: time), let index = moments.firstIndex(where: { $0.end == nil }) else { return }
        moments[index].end = startOfPicture(at: time)
        moments = moments.reduce(into: []) { merged, moment in
            if let last = merged.last, let lastEnd = last.end, let end = moment.end, moment.start < lastEnd {
                merged[merged.count - 1].end = max(lastEnd, end)
            } else {
                merged.append(moment)
            }
        }
    }

    public enum Edge: Sendable { case start, end }

    /// Moves one edge of a part, by whole seconds as far as there is room: up to the ends of the clip and to the parts
    /// next to it, so that parts never run into each other. An edge that lies in another part already, which marking
    /// allows, can only move out of it. Half a second always stays.
    public mutating func shift(_ edge: Edge, of id: Moment.ID, by seconds: Int) {
        guard let time = shifted(edge, of: id, by: seconds), let index = moments.firstIndex(where: { $0.id == id }) else { return }
        switch edge {
        case .start: moments[index].start = time
        case .end: moments[index].end = time
        }
        moments.sort { $0.start < $1.start } // the start may have passed that of another part
    }

    public func canShift(_ edge: Edge, of id: Moment.ID, by seconds: Int) -> Bool { shifted(edge, of: id, by: seconds) != nil }

    /// Nil if nothing would change.
    private func shifted(_ edge: Edge, of id: Moment.ID, by seconds: Int) -> CMTime? {
        guard let moment = moments.first(where: { $0.id == id }) else { return nil }
        let range = range(of: moment), others = moments.filter { $0.id != id }.map(range(of:))
        let step = CMTime(value: CMTimeValue(seconds), timescale: 1), least = CMTime(value: 1, timescale: 2)
        let old: CMTime, new: CMTime, length: CMTime
        switch edge {
        case .start:
            let limit = others.filter { $0.start < range.start }.map { min($0.end, range.start) }.max() ?? .zero
            old = range.start
            new = startOfPicture(at: max(range.start + step, limit))
            length = range.end - new
        case .end:
            let limit = others.filter { $0.end > range.end }.map { max($0.start, range.end) }.min() ?? duration
            old = range.end
            new = startOfPicture(at: min(range.end + step, limit))
            length = new - range.start
        }
        // A part that is shorter already may still grow.
        guard new != old, length >= least || length > range.duration else { return nil }
        return new
    }

    /// The first picture of a part, or the last one of it that gets into the finished video. That has 30 pictures a second,
    /// beginning with the start of what is kept, so of a video with 60 the very last one is often left out.
    public func picture(at edge: Edge, of moment: Moment) -> CMTime {
        let end = range(of: moment).end
        guard edge == .end, let kept = keptRanges.first(where: { $0.start <= moment.start && end <= $0.end }) else { return moment.start }
        let last = Assembly.pictures(for: end - kept.start) - 1
        return max(moment.start, startOfPicture(at: kept.start + CMTimeMultiply(Assembly.frameDuration, multiplier: Int32(last))))
    }

    /// The last picture that is kept, or close to it.
    public var lastKeptPicture: CMTime { startOfPicture(at: max(.zero, (keptRanges.last?.end ?? .zero) - CMTime(value: 1, timescale: 1000))) }

    /// Cuts land on the start of the picture the user was looking at, or on the very end of the clip.
    private func startOfPicture(at time: CMTime) -> CMTime {
        if time >= duration { return duration }
        var candidates = pictureStarts[...]
        while candidates.count > 1 {
            let middle = candidates.startIndex + candidates.count / 2
            candidates = pictureStarts[middle] <= time ? candidates[middle...] : candidates[..<middle]
        }
        return candidates.first ?? .zero
    }
}

/// The current plan plus everything needed to undo each change.
public struct EditSession: Sendable {
    public private(set) var plan: EditPlan
    private var past: [EditPlan] = []

    public init(_ plan: EditPlan = EditPlan()) { self.plan = plan }

    public var canUndo: Bool { !past.isEmpty }

    /// Every file that is used, or would be again after an undo.
    public var files: Set<URL> { Set(([plan] + past).flatMap(\.clips).map(\.url)) }

    public mutating func change(_ body: (inout EditPlan) -> Void) {
        let before = plan
        body(&plan)
        if !plan.looksLike(before) { past.append(before) }
    }

    /// Goes on with a file that was opened again. Nothing the user could undo, and undoing never brings old marks back into
    /// another video.
    public mutating func update(_ id: Clip.ID, with found: Clip) {
        plan[id]?.takeOver(found)
        for index in past.indices { past[index][id]?.takeOver(found) }
    }

    /// The same for the user's own song, which was found again in another place.
    public mutating func update(_ found: Music) {
        func takeOver(_ plan: inout EditPlan) { if plan.music?.isSame(as: found) == true { plan.music = found } }
        takeOver(&plan)
        for index in past.indices { takeOver(&past[index]) }
    }

    /// Whether the next thing to undo is about how the whole video looks and sounds, not about a clip.
    public var undoesLook: Bool { past.last.map { $0.look != plan.look || $0.music != plan.music } == true }

    /// Returns the clip whose kept parts or sound changed, or nil when clips were added, removed or reordered.
    @discardableResult
    public mutating func undo() -> Clip.ID? {
        guard let previous = past.popLast() else { return nil }
        let current = plan
        plan = previous
        guard previous.clips.map(\.id) == current.clips.map(\.id) else { return nil }
        return zip(previous.clips, current.clips).first { $0 != $1 }?.0.id
    }
}

extension EditPlan {
    /// Whether nobody could see or hear a difference. Who has decided something is no reason for a step that can be undone.
    fileprivate func looksLike(_ other: EditPlan) -> Bool { clips == other.clips && look == other.look && music == other.music }
}

extension CMTime: @retroactive Codable {
    private enum CodingKeys: CodingKey { case value, timescale }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(value: try container.decode(CMTimeValue.self, forKey: .value),
                  timescale: try container.decode(CMTimeScale.self, forKey: .timescale))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(timescale, forKey: .timescale)
    }
}
