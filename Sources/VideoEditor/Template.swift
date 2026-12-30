import EditorCore
import SwiftUI

/// Everything for one occasion at once: background, drawings around the words, a song and a title. It is nothing but what can
/// also be chosen piece by piece, and any of it can be changed afterwards.
enum Template: CaseIterable, Identifiable {
    case birthday, travel, tet

    var id: Self { self }

    init?(_ accent: Look.Accent?) {
        guard let found = Self.allCases.first(where: { $0.accent == accent }) else { return nil }
        self = found
    }

    var accent: Look.Accent {
        switch self {
        case .birthday: .balloons
        case .travel: .journey
        case .tet: .blossoms
        }
    }

    var name: LocalizedStringResource {
        switch self {
        case .birthday: "Birthday"
        case .travel: "Travel"
        case .tet: "Tet"
        }
    }

    var backdrop: Look.Backdrop { self == .tet ? .cream : .soft }

    /// Tet has none. The festive one among the built-in songs is music for a feast at a king's court in Europe, and no family in
    /// Vietnam would think of Tet when they hear it.
    var song: Music? {
        let id: String? = switch self {
        case .birthday: "happy-day"
        case .travel: "warm-guitar"
        case .tet: nil
        }
        return SongCatalog.current.songs.first { $0.id == id }.map(Music.init)
    }

    /// To begin with the first is used. The others are offered where the words are typed.
    var titles: [String] {
        switch self {
        case .birthday: [String(localized: "Happy Birthday"), String(localized: "Our Little One’s Birthday"), String(localized: "Long Life to Grandpa and Grandma")]
        case .travel: [String(localized: "A Trip to Remember"), String(localized: "The Whole Family on a Trip"), String(localized: "Back in Our Home Village")]
        case .tet: [String(localized: "Happy New Year"), String(localized: "Tet with the Whole Family"), String(localized: "Spring Comes to Every Home")]
        }
    }

    var notes: [String] {
        switch self {
        case .birthday: [String(localized: "Thank you all for celebrating with us"), String(localized: "Always healthy and happy")]
        case .travel: [String(localized: "Until the next trip"), String(localized: "Such happy days")]
        case .tet: [String(localized: "Peace and prosperity"), String(localized: "May all your wishes come true")]
        }
    }
}

extension EditPlan {
    var template: Template? { Template(look.accent) }

    /// Nil takes away what a template has brought. What the user has typed stays in any case, and so does music that they chose.
    mutating func use(_ next: Template?, hasPhotoMotion: Bool) {
        let old = template
        guard next != old else { return }
        /// Only what came from a template is replaced, or nothing at all.
        func words(_ now: String, _ earlier: [String]?, _ later: [String]?, isWanted: Bool) -> String {
            if Look.tidy(now).isEmpty { return isWanted ? later?.first ?? "" : now }
            guard let index = earlier?.firstIndex(of: now) else { return now }
            return later.map { $0[min(index, $0.count - 1)] } ?? ""
        }
        look.title = words(look.title, old?.titles, next?.titles, isWanted: true)
        look.note = words(look.note, old?.notes, next?.notes, isWanted: false)
        if music == nil || music == old?.song { music = next?.song }
        look.accent = next?.accent
        look.backdrop = next?.backdrop ?? .soft
        guard next != nil else { return }
        look.hasFades = true
        look.hasPhotoMotion = hasPhotoMotion
    }
}
