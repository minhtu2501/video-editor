import SwiftUI

/// Buttons next to each other, and on more lines when they do not fit. With large text nothing is cut off that way.
struct Flow: Layout {
    enum Ends { case leading, center, apart }
    /// `apart` puts the last one at the other end when all are on one line.
    var ends = Ends.center
    var spacing: CGFloat = 12

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [[(index: Int, size: CGSize)]] {
        var lines: [[(index: Int, size: CGSize)]] = [], used: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if lines.isEmpty || used + spacing + size.width > width + 0.5 {
                lines.append([])
                used = size.width
            } else {
                used += spacing + size.width
            }
            lines[lines.count - 1].append((index, size))
        }
        return lines
    }

    private func width(_ line: [(index: Int, size: CGSize)]) -> CGFloat {
        line.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(line.count - 1)
    }
    private func height(_ line: [(index: Int, size: CGSize)]) -> CGFloat { line.map(\.size.height).max() ?? 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(proposal.width ?? .infinity, subviews)
        let needed = lines.map(width).max() ?? 0
        let isStretched = ends == .apart && proposal.width.map(\.isFinite) == true
        return CGSize(width: isStretched ? max(needed, proposal.width!) : needed,
                      height: lines.reduce(0) { $0 + height($1) } + spacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = lines(bounds.width, subviews)
        var y = bounds.minY
        for line in lines {
            var x = ends == .center ? bounds.midX - width(line) / 2 : bounds.minX
            for (place, item) in line.enumerated() {
                if ends == .apart, lines.count == 1, place > 0, place == line.count - 1 { x = bounds.maxX - item.size.width }
                subviews[item.index].place(at: CGPoint(x: x, y: y + (height(line) - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += height(line) + spacing
        }
    }
}

/// Takes all the room there is. If that is not enough, because the window is low or the text large, it can be scrolled.
struct Fitting<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { room in
            ScrollView {
                AtLeast(height: room.size.height) { content }.frame(width: room.size.width)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private struct AtLeast: Layout {
        let height: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let least = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)) ?? .zero
            return CGSize(width: proposal.width ?? least.width, height: max(height, least.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}
