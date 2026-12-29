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
        clip.stopKeepingHere(at: CMTime(seconds: 0.39998, preferredTimescale: 90_000)) // rounded down by some clock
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
        change { $0[a.id]?.keepFromHere(at: seconds(1)) }
        change { $0[a.id]?.stopKeepingHere(at: seconds(2)) }
        change { $0[a.id]?.moments.removeAll() }
        change { $0.clips.removeAll { $0.id == b.id } }

        while history.count > 1 {
            #expect(session.plan == history.removeLast())
            #expect(session.canUndo)
            session.undo()
        }
        #expect(session.plan == EditPlan())
        #expect(!session.canUndo)
        session.undo()
        #expect(session.plan == EditPlan())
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
