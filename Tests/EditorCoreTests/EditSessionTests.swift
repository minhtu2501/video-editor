import CoreMedia
import Foundation
import Testing
@testable import EditorCore

private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }
private func range(_ start: Double, _ end: Double) -> CMTimeRange {
    CMTimeRange(start: seconds(start), end: seconds(end))
}
private func makeClip(_ name: String = "a", length: Double = 10) -> Clip {
    Clip(media: .video(URL(filePath: "/tmp/\(name).mp4")), duration: seconds(length),
         frameDuration: CMTime(value: 1, timescale: 30))
}

struct EditSessionTests {
    @Test func unmarkedClipIsKeptInFull() {
        #expect(makeClip().keptRanges == [range(0, 10)])
        #expect(makeClip().isKeptInFull)
    }

    @Test func twoMomentsStayInSourceOrderWhateverOrderTheyWereMarkedIn() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(6)); clip.stopKeepingHere(at: seconds(8))
        clip.keepFromHere(at: seconds(1)); clip.stopKeepingHere(at: seconds(2))
        #expect(clip.keptRanges == [range(1, 2), range(6, 8)])
    }

    @Test func missedEndMarkRunsToTheEndOfTheClipAndCanStillBeFinishedLater() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(4))
        #expect(clip.keptRanges == [range(4, 10)])
        #expect(clip.unfinishedMoment != nil)
        clip.stopKeepingHere(at: seconds(5))
        #expect(clip.keptRanges == [range(4, 5)])
        #expect(clip.unfinishedMoment == nil)
    }

    @Test func startingEarlierWhileUnfinishedLeavesTheFirstMomentRunningToTheEnd() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(5))
        clip.keepFromHere(at: seconds(1))
        clip.stopKeepingHere(at: seconds(3))
        #expect(clip.keptRanges == [range(1, 3), range(5, 10)])
    }

    @Test func overlappingMomentsAreNeverPlayedTwice() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(1)); clip.stopKeepingHere(at: seconds(4))
        clip.keepFromHere(at: seconds(3)); clip.stopKeepingHere(at: seconds(6))
        #expect(clip.keptRanges == [range(1, 6)])
        #expect(clip.moments.count == 1)
    }

    @Test func marksSnapToTheFrameOnScreen() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(1.02))   // frame 30 is on screen from 1.0 to 1.0333
        clip.stopKeepingHere(at: seconds(2.05)) // frame 61
        #expect(clip.keptRanges == [CMTimeRange(start: CMTime(value: 30, timescale: 30),
                                                end: CMTime(value: 61, timescale: 30))])
    }

    @Test func marksSnapToTheFrameOnScreenEvenWhenPicturesComeUnevenly() {
        let starts = [0, 0.05, 0.06, 0.31, 0.4, 0.9].map(seconds)
        var clip = Clip(media: .video(URL(filePath: "/tmp/a.mov")), duration: seconds(1), pictureStarts: starts)
        clip.keepFromHere(at: seconds(0.3))
        clip.stopKeepingHere(at: seconds(0.41))
        #expect(clip.keptRanges == [CMTimeRange(start: starts[2], end: starts[4])])
        clip.keepFromHere(at: seconds(0.99))
        clip.stopKeepingHere(at: seconds(1))
        #expect(clip.moments.last?.start == starts[5])
        #expect(clip.moments.last?.end == seconds(1))
    }

    @Test func marksThatWouldKeepNothingAreIgnored() {
        var clip = makeClip()
        clip.stopKeepingHere(at: seconds(3))
        #expect(clip.isKeptInFull)
        clip.keepFromHere(at: seconds(10))
        #expect(clip.isKeptInFull)
        clip.keepFromHere(at: seconds(5))
        clip.stopKeepingHere(at: seconds(5))
        clip.stopKeepingHere(at: seconds(4))
        #expect(clip.keptRanges == [range(5, 10)])
        clip.keepFromHere(at: seconds(7))
        #expect(clip.moments.count == 1)
    }

    @Test func removingTheLastMomentKeepsTheWholeClipAgain() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(1)); clip.stopKeepingHere(at: seconds(4))
        clip.moments.removeAll()
        #expect(clip.isKeptInFull)
    }

    // MARK: Moving the edges of a part

    /// A clip of ten seconds with the given parts.
    private func clip(keeping parts: (Double, Double)...) -> Clip {
        var clip = makeClip()
        for part in parts {
            clip.keepFromHere(at: seconds(part.0))
            clip.stopKeepingHere(at: seconds(part.1))
        }
        return clip
    }

    @Test func edgesMoveByWholeSecondsUpToTheEndsOfTheClip() {
        var clip = clip(keeping: (1.5, 8.5))
        let id = clip.moments[0].id
        clip.shift(.start, of: id, by: 1)
        clip.shift(.end, of: id, by: -1)
        #expect(clip.keptRanges == [range(2.5, 7.5)])
        for _ in 0..<5 {
            clip.shift(.start, of: id, by: -1)
            clip.shift(.end, of: id, by: 1)
        }
        #expect(clip.keptRanges == [range(0, 10)])
        #expect(!clip.canShift(.start, of: id, by: -1))
        #expect(!clip.canShift(.end, of: id, by: 1))
        #expect(!clip.isKeptInFull) // still a part, which can be made smaller again
    }

    @Test func edgesStopAtTheNextPartAndNeverRunIntoIt() {
        var clip = clip(keeping: (1, 3), (3.5, 6), (8, 9))
        let ids = clip.moments.map(\.id)
        clip.shift(.end, of: ids[0], by: 1)
        #expect(clip.keptRanges == [range(1, 3.5), range(3.5, 6), range(8, 9)])
        #expect(!clip.canShift(.end, of: ids[0], by: 1))
        #expect(!clip.canShift(.start, of: ids[1], by: -1))
        clip.shift(.start, of: ids[2], by: -1)
        clip.shift(.start, of: ids[2], by: -1)
        #expect(clip.keptRanges.last == range(6, 9))
        #expect(clip.moments.map(\.id) == ids)
        #expect(clip.keptDuration == seconds(8))
    }

    /// Marking allows a new part to begin inside another one. Until it has an end, both are there.
    @Test func anEdgeInsideAnotherPartOnlyMovesOutOfIt() {
        var clip = clip(keeping: (1, 5))
        clip.keepFromHere(at: seconds(2))
        let old = clip.moments[0].id, open = clip.moments[1].id
        #expect(!clip.canShift(.start, of: open, by: -1)) // 1 to 2 is kept already
        #expect(!clip.canShift(.end, of: old, by: 1))     // and so is 5 to 6
        #expect(clip.canShift(.start, of: old, by: -1))
        clip.shift(.start, of: open, by: 1)
        clip.shift(.end, of: old, by: -1)
        #expect(clip.moments.map(\.start) == [seconds(1), seconds(3)] && clip.moments[0].end == seconds(4))
        clip.shift(.end, of: old, by: -1)
        #expect(clip.keptRanges == [range(1, 3), range(3, 10)]) // side by side, and there they stay
        #expect(!clip.canShift(.end, of: old, by: 1) && !clip.canShift(.start, of: open, by: -1))
    }

    /// As version 1.1 could leave them: one part inside another, and two that share an end.
    @Test func partsThatOverlapAlreadyNeverOverlapMore() {
        var clip = makeClip()
        clip.moments = [(1, 8), (3, 5), (6, 8)].map { Moment(start: seconds($0), end: seconds($1)) }
        let ids = clip.moments.map(\.id)
        for (edge, id) in [(Clip.Edge.start, ids[1]), (.start, ids[2])] { #expect(!clip.canShift(edge, of: id, by: -1)) }
        #expect(!clip.canShift(.end, of: ids[1], by: 1))
        func overlap(_ clip: Clip) -> Double { clip.moments.reduce(0) { $0 + clip.range(of: $1).duration.seconds } - clip.keptDuration.seconds }
        for id in ids { for edge in [Clip.Edge.start, .end] { for step in [-1, 1] {
            var changed = clip
            changed.shift(edge, of: id, by: step)
            #expect(overlap(changed) <= overlap(clip))
        } } }
        var session = EditSession(EditPlan(clips: [clip]))
        session.change { $0[clip.id]?.shift(.start, of: ids[1], by: -1) }
        #expect(!session.canUndo) // nothing happened
        session.change { $0[clip.id]?.shift(.start, of: ids[1], by: 1) }
        #expect(session.undo() == clip.id && session.plan.clips[0] == clip)
    }

    /// Two parts that begin at the same picture, or one picture apart, may change places when a start is moved.
    @Test(arguments: [0.0, 1.0 / 30]) func movingAStartPastAnotherOneLosesNothing(gap: Double) {
        let clip = clip(keeping: (2 + gap, 5)), old = clip.moments[0].id
        var session = EditSession(EditPlan(clips: [clip]))
        session.change { $0[clip.id]?.keepFromHere(at: seconds(2)) }
        session.change { $0[clip.id]?.shift(.start, of: old, by: 1) }
        #expect(session.plan.clips[0].moments.map(\.start) == [seconds(2), clip.moments[0].start + seconds(1)])
        let open = session.plan
        session.change { $0[clip.id]?.stopKeepingHere(at: seconds(4)) }
        #expect(session.plan.clips[0].keptRanges == [range(2, 5)])
        #expect(session.plan.clips[0].moments.count == 1)
        session.undo()
        #expect(session.plan == open)
        session.undo(); session.undo()
        #expect(session.plan.clips == [clip])
    }

    /// Whatever is pressed, in whatever order: parts stay in the order of the video, joining them keeps exactly what they kept,
    /// and moving an edge neither takes anything from the other parts nor lets the part run further into them.
    @Test func noOrderOfButtonsLosesAnythingThatIsKept() {
        var random = SplitMix(state: 12)
        for _ in 0..<3000 {
            var clip = makeClip(), pressed: [String] = []
            for _ in 0..<12 {
                let before = clip, time = seconds(Double(Int.random(in: 0...20, using: &random)) / 2)
                switch Int.random(in: 0..<4, using: &random) {
                case 0:
                    clip.keepFromHere(at: time)
                    pressed.append("keep \(time.seconds)")
                case 1:
                    clip.stopKeepingHere(at: time)
                    pressed.append("stop \(time.seconds)")
                    // The same parts, with the open one ending here.
                    var expected = before
                    if before.canStopKeeping(at: time) { expected.moments[expected.moments.firstIndex { $0.end == nil }!].end = time }
                    #expect(clip.keptRanges == expected.keptRanges, "\(pressed)")
                default:
                    guard let moment = clip.moments.randomElement(using: &random) else { continue }
                    let edge = Bool.random(using: &random) ? Clip.Edge.start : .end, step = Bool.random(using: &random) ? 1 : -1
                    clip.shift(edge, of: moment.id, by: step)
                    pressed.append("\(edge) of \(moment.start.seconds) by \(step)")
                    var others = before
                    others.moments.removeAll { $0.id == moment.id }
                    guard !others.moments.isEmpty else { break }
                    let all = clip.moments.reduce(0) { $0 + clip.range(of: $1).duration.seconds }
                    let allBefore = before.moments.reduce(0) { $0 + before.range(of: $1).duration.seconds }
                    #expect(all - clip.keptDuration.seconds <= allBefore - before.keptDuration.seconds + 0.001, "\(pressed)")
                    #expect(others.keptRanges.allSatisfy { part in clip.keptRanges.contains { $0.union(part) == $0 } }, "\(pressed)")
                }
                #expect(zip(clip.moments, clip.moments.dropFirst()).allSatisfy { $0.start <= $1.start }, "\(pressed)")
            }
        }
    }

    /// Random, but the same every time.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    @Test func halfASecondOfAPartAlwaysStays() {
        var clip = clip(keeping: (1, 2.5), (5, 5.2))
        let ids = clip.moments.map(\.id)
        clip.shift(.start, of: ids[0], by: 1)
        #expect(clip.keptRanges[0] == range(2, 2.5))
        #expect(!clip.canShift(.start, of: ids[0], by: 1))
        #expect(!clip.canShift(.end, of: ids[0], by: -1))
        let before = clip
        clip.shift(.end, of: ids[0], by: -1)
        #expect(clip == before)
        // One that was marked shorter can only grow.
        #expect(!clip.canShift(.start, of: ids[1], by: 1))
        #expect(!clip.canShift(.end, of: ids[1], by: -1))
        clip.shift(.end, of: ids[1], by: 1)
        #expect(clip.keptRanges[1] == range(5, 6.2))
    }

    @Test func thePartThatIsStillOpenGetsAnEndWhenThatIsMoved() {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(4))
        let id = clip.moments[0].id
        #expect(!clip.canShift(.end, of: id, by: 1))
        clip.shift(.start, of: id, by: -1)
        #expect(clip.unfinishedMoment != nil)
        clip.shift(.end, of: id, by: -1)
        #expect(clip.keptRanges == [range(3, 9)])
        #expect(clip.unfinishedMoment == nil)
    }

    @Test func movedEdgesLandOnPicturesAndShowTheOnesThatAreKept() {
        let starts = [0, 0.4, 0.9, 1.1, 1.6, 2.3, 2.9].map(seconds)
        var clip = Clip(media: .video(URL(filePath: "/tmp/a.mov")), duration: seconds(3), pictureStarts: starts)
        clip.keepFromHere(at: starts[1])
        clip.stopKeepingHere(at: starts[4])
        let id = clip.moments[0].id
        #expect(clip.picture(at: .start, of: clip.moments[0]) == starts[1])
        #expect(clip.picture(at: .end, of: clip.moments[0]) == starts[3]) // the one at 1.6 is the first that is left out
        clip.shift(.end, of: id, by: 1) // 2.6 is in the middle of a picture
        #expect(clip.moments[0].end == starts[5])
        clip.shift(.end, of: id, by: 1)
        #expect(clip.moments[0].end == seconds(3))
        #expect(clip.picture(at: .end, of: clip.moments[0]) == starts[6])
    }

    @Test func movingAnEdgeCanBeUndone() {
        var session = EditSession(EditPlan(clips: [clip(keeping: (2, 5))]))
        let clip = session.plan.clips[0], id = clip.moments[0].id
        session.change { $0[clip.id]?.shift(.start, of: id, by: -1) }
        session.change { $0[clip.id]?.shift(.end, of: id, by: 1) }
        session.change { $0[clip.id]?.shift(.end, of: id, by: 100) } // as far as there is room
        session.change { $0[clip.id]?.shift(.end, of: id, by: 1) } // nothing left to do, and nothing to undo
        #expect(session.plan.clips[0].keptRanges == [range(1, 10)])
        var seen: [CMTimeRange] = []
        while session.canUndo {
            #expect(session.undo() == clip.id)
            seen += session.plan.clips[0].keptRanges
        }
        #expect(seen == [range(1, 6), range(1, 5), range(2, 5)])
    }

    @Test func thePlanKnowsItsLengthAndWhereToGoOnAfterRemoving() {
        var plan = EditPlan(clips: [clip(keeping: (1, 3), (5, 6)), makeClip("b"), Clip(photo: URL(filePath: "/tmp/c.jpg"))])
        let ids = plan.clips.map(\.id)
        #expect(plan.duration == CMTime(value: 540 - 10 - 10 - 15, timescale: 30)) // what each two of them share
        plan.look.hasFades = false
        #expect(plan.duration == seconds(18))
        #expect(ids.map(plan.neighbor) == [ids[1], ids[2], ids[1]])
        plan.clips.removeLast(2)
        #expect(plan.neighbor(of: ids[0]) == nil)
        #expect(EditPlan(clips: []).duration == .zero)
    }

    @Test func clipsMoveUpAndDownAndStopAtTheEdges() {
        let a = makeClip("a"), b = makeClip("b"), c = makeClip("c")
        var plan = EditPlan(clips: [a, b, c])
        plan.move(c.id, by: -1)
        #expect(plan.clips.map(\.id) == [a.id, c.id, b.id])
        plan.move(a.id, by: -1)
        plan.move(b.id, by: 1)
        #expect(plan.clips.map(\.id) == [a.id, c.id, b.id])
        plan.move(a.id, by: 1)
        #expect(plan.clips.map(\.id) == [c.id, a.id, b.id])
    }

    @Test func aDraggedClipTakesThePlaceAndTheOthersMakeRoom() {
        let clips = ["a", "b", "c", "d"].map { makeClip($0) }
        func order(_ from: Int, _ to: Int) -> [String] {
            var plan = EditPlan(clips: clips)
            plan.move(clips[from].id, toPlaceOf: clips[to].id)
            return plan.clips.map { $0.url.deletingPathExtension().lastPathComponent }
        }
        #expect(order(0, 3) == ["b", "c", "d", "a"])
        #expect(order(3, 0) == ["d", "a", "b", "c"])
        #expect(order(1, 2) == ["a", "c", "b", "d"])
        #expect(order(2, 2) == ["a", "b", "c", "d"])
    }

    @Test func sortingPutsNumbersInTheirNaturalOrderAndUnknownDatesLast() {
        func photo(_ name: String, day: Double?) -> Clip {
            Clip(photo: URL(filePath: "/tmp/\(name).jpg"), taken: day.map { Date(timeIntervalSince1970: $0 * 86_400) })
        }
        let clips = [photo("IMG_10", day: 1), photo("IMG_9", day: nil), photo("img_1", day: 3), photo("IMG_2", day: 2), photo("Ảnh", day: 2)]
        func names(_ plan: EditPlan) -> [String] { plan.clips.map { $0.url.deletingPathExtension().lastPathComponent } }
        var plan = EditPlan(clips: clips)
        plan.sort(by: .name)
        #expect(names(plan) == ["Ảnh", "img_1", "IMG_2", "IMG_9", "IMG_10"])
        plan.sort(by: .dateTaken) // the same date: stays in the order it had
        #expect(names(plan) == ["IMG_10", "Ảnh", "IMG_2", "img_1", "IMG_9"])
    }

    @Test func aFileOpenedAgainIsNothingToUndo() {
        let clip = makeClip()
        var marked = clip
        marked.keepFromHere(at: seconds(8))
        var session = EditSession(EditPlan(clips: [clip]))
        #expect(!session.canUndo)
        session.change { $0[clip.id] = marked }
        // The same file: marks stay, now and after undoing.
        session.update(clip.id, with: makeClip())
        #expect(session.plan.clips == [marked])
        // Another video by now: no mark may reach past its end, even after undoing.
        session.change { $0.clips = [] }
        session.update(clip.id, with: makeClip(length: 4))
        session.undo()
        #expect(session.plan.clips[0].keptRanges == [range(0, 4)])
        session.undo()
        #expect(session.plan.clips[0].keptRanges == [range(0, 4)])
    }

    @Test func undoReversesEveryKindOfChangeInOrder() {
        let a = makeClip("a"), b = makeClip("b")
        var session = EditSession()
        var history: [EditPlan] = [session.plan]
        func change(_ body: (inout EditPlan) -> Void) {
            session.change(body)
            history.append(session.plan)
        }
        change { $0.clips = [a, b] }
        change { $0.move(b.id, by: -1) }
        change { $0.move(b.id, toPlaceOf: a.id) }
        change { $0.move(a.id, toPlaceOf: b.id) }
        change { $0.sort(by: .name) }
        change { $0.move(b.id, by: -1) }
        change { $0[a.id]?.keepFromHere(at: seconds(1)) }
        change { $0[a.id]?.stopKeepingHere(at: seconds(2)) }
        change { $0[a.id]?.moments.removeAll() }
        change { $0.clips.removeAll { $0.id == b.id } }

        while history.count > 1 {
            #expect(session.plan == history.removeLast())
            #expect(session.canUndo)
            session.undo()
        }
        #expect(session.plan == EditPlan(clips: []))
        #expect(!session.canUndo)
        session.undo()
        #expect(session.plan == EditPlan(clips: []))
    }

    @Test func changesThatChangeNothingDoNotNeedUndo() {
        var session = EditSession()
        session.change { $0.clips.removeAll() }
        #expect(!session.canUndo)
    }

    @Test func undoSaysWhichClipChanged() {
        let a = makeClip("a"), b = makeClip("b")
        var session = EditSession()
        session.change { $0.clips = [a, b] }
        session.change { $0[b.id]?.keepFromHere(at: seconds(1)) }
        #expect(session.undo() == b.id)
        #expect(session.undo() == nil)
    }

    @Test func photosAreShownShorterOrLongerWithinReason() {
        let photo = Clip(photo: URL(filePath: "/tmp/a.jpg"))
        var session = EditSession()
        session.change { $0.clips = [photo] }
        #expect(session.plan.clips[0].duration == seconds(5))
        for _ in 0..<20 { session.change { $0[photo.id]?.showLonger(by: 1) } }
        #expect(session.plan.clips[0].duration == seconds(15))
        #expect(!session.plan.clips[0].canShowLonger(by: 1))
        for _ in 0..<20 { session.change { $0[photo.id]?.showLonger(by: -1) } }
        #expect(session.plan.clips[0].keptRanges == [range(0, 2)])
        #expect(!session.plan.clips[0].canShowLonger(by: -1))
        #expect(session.undo() == photo.id)
        #expect(session.plan.clips[0].duration == seconds(3))
        #expect(!makeClip().canShowLonger(by: 1))
    }

    @Test func planSurvivesEncoding() throws {
        var clip = makeClip()
        clip.keepFromHere(at: seconds(1)); clip.stopKeepingHere(at: seconds(4))
        clip.keepFromHere(at: seconds(6))
        let plan = EditPlan(clips: [clip, Clip(photo: URL(filePath: "/tmp/a.jpg"))])
        let decoded = try JSONDecoder().decode(EditPlan.self, from: JSONEncoder().encode(plan))
        #expect(decoded == plan)
    }
}
