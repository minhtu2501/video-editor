import Foundation

/// When a song plays under a video, and how loud it is at every moment. Counted in samples of the result, 48,000 a second.
///
/// It lies under the whole video, comes and goes softly, and gets out of the way of clips with sound of their own. A song that
/// is too short begins again before it is over, so that nobody hears where.
struct MusicBed {
    /// One time the song is played, from its beginning.
    struct Round: Equatable {
        let start: Int
        let count: Int
        var end: Int { start + count }
    }
    struct Point: Equatable {
        let place: Int
        let volume: Double
    }

    private static let second = MovieWriter.sampleRate
    /// Under pictures without any sound, and under those with some.
    static let full = 0.45, low = 0.14
    /// How long the music takes to make room, and to come back. It only comes back if it can stay for a while: up and down
    /// again at every short photo would be worse than staying low.
    static let fall = second * 6 / 10, rise = second, leastStay = second
    static let longestOverlap = 2 * second

    /// What everything together may reach. The rest is for the saved file: compressing moves every peak a little.
    static let mostHeight = 0.9
    /// How far a video with music and with clips that have sound is turned down, all of it alike, for a song that reaches
    /// `height`. A clip can be as high as a file can hold, or even higher: `peak` is the highest sample of all the clips. At the
    /// same moment two rounds of the song can share one peak, which makes √2 of it. The quieter clips under the music at its full
    /// level have even more room, see `SoundTrack.highest`.
    static func level(for height: Double, besideClips peak: Double) -> Double { mostHeight / (max(peak, 1) + low * 2.0.squareRoot() * height) }

    let count: Int
    let rounds: [Round]
    private let gain: Double
    /// Where the level changes. In between, it goes straight from one to the next.
    private let levels: [Point]
    private let coming: Int, going: Int

    /// `talks` is where the music has to be low, in the order they come.
    init(under count: Int, songOf length: Int, gain: Double, talks: [Range<Int>]) {
        self.count = count
        self.gain = gain
        let overlap = min(Self.longestOverlap, length / 4)
        var rounds = [Round(start: 0, count: min(length, count))]
        while let last = rounds.last, last.end < count {
            let start = last.end - overlap
            rounds.append(Round(start: start, count: min(length, count - start)))
        }
        self.rounds = rounds
        coming = min(count < 8 * Self.second ? Self.second / 2 : Self.second * 3 / 2, count * 35 / 100)
        going = min(Self.second * 5 / 2, count * 35 / 100)

        var lows: [Range<Int>] = []
        for talk in talks {
            if let last = lows.last, talk.lowerBound - last.upperBound < Self.rise + Self.leastStay + Self.fall {
                lows[lows.count - 1] = last.lowerBound..<talk.upperBound
            } else if talk.lowerBound < Self.fall + Self.leastStay {
                lows.append(0..<talk.upperBound)
            } else {
                lows.append(talk)
            }
        }
        if let last = lows.last, count - last.upperBound < Self.rise + Self.leastStay { lows[lows.count - 1] = last.lowerBound..<count }
        levels = lows.flatMap { low in
            (low.lowerBound > 0 ? [Point(place: low.lowerBound - Self.fall, volume: Self.full)] : [])
                + [Point(place: low.lowerBound, volume: Self.low), Point(place: low.upperBound, volume: Self.low)]
                + (low.upperBound < count ? [Point(place: low.upperBound + Self.rise, volume: Self.full)] : [])
        }
    }

    /// Between fully there and gone, whatever the round.
    func level(at place: Int) -> Double {
        guard let next = levels.firstIndex(where: { $0.place > place }) else { return levels.last?.volume ?? Self.full }
        guard next > 0 else { return levels[0].volume }
        let one = levels[next - 1], other = levels[next]
        return one.volume + (other.volume - one.volume) * Double(place - one.place) / Double(other.place - one.place)
    }

    func volume(of index: Int, at place: Int) -> Double {
        let ends = min(1, Double(place) / Double(max(coming, 1)), Double(count - place) / Double(max(going, 1)))
        var share = 1.0
        // Two rounds share this moment, and together they are as strong as one.
        if index > 0, place < rounds[index - 1].end {
            share = sin(.pi / 2 * Double(place - rounds[index].start) / Double(rounds[index - 1].end - rounds[index].start))
        }
        if index + 1 < rounds.count, place > rounds[index + 1].start {
            share = cos(.pi / 2 * Double(place - rounds[index + 1].start) / Double(rounds[index].end - rounds[index + 1].start))
        }
        return gain * level(at: place) * max(ends, 0) * share
    }

    /// The volume of one round, as straight lines that are never further than a hair from what it should be.
    func curve(of index: Int) -> [Point] {
        let round = rounds[index]
        var turns: Set = [round.start, round.end, coming, count - going]
        if index > 0 { turns.insert(rounds[index - 1].end) }
        if index + 1 < rounds.count { turns.insert(rounds[index + 1].start) }
        turns.formUnion(levels.map(\.place))
        func point(_ place: Int) -> Point { Point(place: place, volume: volume(of: index, at: place)) }
        func bend(_ one: Point, _ other: Point) -> [Point] {
            let middle = point((one.place + other.place) / 2)
            guard other.place - one.place > 960, abs(middle.volume - (one.volume + other.volume) / 2) > 0.001 else { return [other] }
            return bend(one, middle) + bend(middle, other)
        }
        let points = turns.filter { (round.start...round.end).contains($0) }.sorted().map(point)
        return points.prefix(1) + zip(points, points.dropFirst()).flatMap(bend)
    }
}
