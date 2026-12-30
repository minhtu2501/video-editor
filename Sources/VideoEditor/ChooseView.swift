import EditorCore
import SwiftUI

struct ChooseView: View {
    /// Where VoiceOver goes when the button it was on is no longer there.
    enum Spot: Hashable { case start, clip(Clip.ID) }

    @Environment(AppModel.self) private var model
    @AccessibilityFocusState private var spoken: Spot?

    var body: some View {
        screen.onChange(of: model.clips.isEmpty) { _, isEmpty in
            if isEmpty { Task { spoken = .start } }
        }
    }

    @ViewBuilder private var screen: some View {
        if model.updates.isBusy {
            Fitting { UpdateProgress(updates: model.updates).frame(maxWidth: .infinity, maxHeight: .infinity) }
        } else if let fetching = model.fetching {
            Fitting { FetchingView(fetching: fetching).frame(maxWidth: .infinity, maxHeight: .infinity) }
        } else if model.isOpeningFiles {
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Opening your photos and videos…").textStyle(.body)
                if model.canStopOpening { Button("Stop") { model.stopOpening() }.buttonStyle(.big()) }
            }
        } else if model.isAskingAboutLastTime {
            StartScreen {
                if let work = model.workOfLastTime {
                    LastTime(work: work)
                } else {
                    Text("Your last video cannot be opened again.").textStyle(.title)
                    Text("Your original photos and videos are safe. What you had chosen is not deleted, so someone may still be able to help with it.")
                        .textStyle(.body)
                    Button { model.startFresh() } label: { Label("Start a New Video", systemImage: "plus") }
                        .buttonStyle(.big(.primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
        } else if model.clips.isEmpty {
            StartScreen {
                Text("Make one video from your best moments").textStyle(.title)
                Text("Start by choosing the photos and videos you want to use. The originals will not be changed.").textStyle(.body)
                Button { model.chooseFiles() } label: {
                    Label("Choose Photos and Videos", systemImage: "folder").textStyle(.title).padding(16)
                }
                .buttonStyle(.big(.primary))
                .accessibilityFocused($spoken, equals: .start)
                .keyboardShortcut(.defaultAction)
                Button { model.photosRequest = .more } label: { Label("Choose from the Photos App", systemImage: "photo.on.rectangle.angled").padding(6) }
                    .buttonStyle(.big())
            }
        } else {
            VStack(spacing: 0) {
                if model.isKeepingWorkImpossible {
                    Warning(text: Text("What you choose cannot be kept for next time. Please save your video before you close the app."))
                        .padding(.horizontal, 28).padding(.vertical, 10)
                    Divider()
                }
                ClipList(spoken: $spoken)
                Divider()
                BottomBar {
                    Button { model.chooseFiles() } label: { Label("Add More Photos and Videos", systemImage: "plus") }
                        .buttonStyle(.big())
                    Button { model.photosRequest = .more } label: { Label("From the Photos App", systemImage: "photo.on.rectangle.angled") }
                        .buttonStyle(.big())
                        .accessibilityLabel("Add more from the Photos app")
                    Group {
                        if model.videos.isEmpty {
                            Button { model.show(.preview) } label: { Label("Watch Preview", systemImage: "play.rectangle") }
                        } else {
                            Button { model.show(.pick) } label: { Label("Pick the Parts to Keep", systemImage: "arrow.right") }
                        }
                    }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

/// One thing to decide in the middle, in lines that are not too long to read, and the offer of an update below.
private struct StartScreen<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    @ViewBuilder let content: Content

    var body: some View {
        Fitting {
            VStack(spacing: 0) {
                Spacer(minLength: 20)
                VStack(spacing: 22) { content }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 680 * scale)
                Spacer(minLength: 20)
                UpdateOffer(updates: model.updates).padding(.bottom, 20)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Shows enough of the unfinished video to know it again.
private struct LastTime: View {
    @Environment(AppModel.self) private var model
    let work: EditPlan

    var body: some View {
        let shown = work.clips.prefix(4), more = work.clips.count - shown.count
        Text("Do you want to carry on with your last video?").textStyle(.title)
        HStack(spacing: 12) {
            ForEach(shown) { Thumbnail(clip: $0, time: $0.keptRanges[0].start).frame(width: 136) }
            if more > 0 { Text("and \(more) more").textStyle(.heading).fixedSize() }
        }
        Text("It is not finished yet. \(Text(work.summary))").textStyle(.body)
        if model.isLastWorkElsewhere {
            Warning(text: Text("This video is still open in another copy of the app. Close that one, then press Carry On again."))
        }
        Flow(spacing: 16) {
            Button { Task { await model.carryOn() } } label: { Label("Carry On", systemImage: "arrow.right") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            Button { model.startFresh() } label: { Label("Start a New Video", systemImage: "plus") }
                .buttonStyle(.big())
        }
    }
}

extension EditPlan {
    /// How much there is, and about how long the video will be.
    var summary: LocalizedStringKey {
        "Photos and videos: \(clips.count). The video will be about \(duration.inWords) long."
    }
}

/// The photos and videos in their order. A card can be dragged to the place of another; near the top or bottom edge the
/// list moves along.
private struct ClipList: View {
    @Environment(AppModel.self) private var model
    @State private var dragged: Clip.ID?
    @State private var pointer = CGPoint.zero
    /// Where the cards on screen are, seen from the top left corner of the list.
    @State private var frames: [Clip.ID: CGRect] = [:]
    @State private var height: CGFloat = 0
    let spoken: AccessibilityFocusState<ChooseView.Spot?>.Binding

    private var target: Clip.ID? {
        guard let dragged, let found = card(at: pointer), found != dragged else { return nil }
        return found
    }

    /// Going down the list, a card takes the place after the one it is held over, and going up the place before it.
    private var isAfterTarget: Bool {
        guard let dragged, let target else { return false }
        return model.number(of: dragged) < model.number(of: target)
    }

    private func move(_ clip: Clip, by offset: Int, _ scroller: ScrollViewProxy) {
        animated {
            model.move(clip, by: offset)
            scroller.scrollTo(clip.id)
        }
        // At either end the button that was pressed can no longer be used.
        if [model.clips.first?.id, model.clips.last?.id].contains(clip.id) { speak(clip.id) }
    }

    private func remove(_ clip: Clip, _ scroller: ScrollViewProxy) {
        let next = model.session.plan.neighbor(of: clip.id)
        animated {
            model.remove(clip)
            // Only what is on screen can be spoken. Without another one the start screen comes back and takes over.
            if let next { scroller.scrollTo(next) }
        }
        if let next { speak(next) }
    }

    /// Once the list looks the way it will.
    private func speak(_ id: Clip.ID) { Task { spoken.wrappedValue = .clip(id) } }

    private func card(at point: CGPoint) -> Clip.ID? { frames.first { $0.value.insetBy(dx: 0, dy: -8).contains(point) }?.key }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(spacing: 16) {
                    overview
                    ForEach(model.clips) { clip in
                        ClipCard(clip: clip, number: model.number(of: clip.id), problem: model.troubles[clip.id],
                                 isFirst: clip.id == model.clips.first?.id, isLast: clip.id == model.clips.last?.id,
                                 spoken: spoken, move: { move(clip, by: $0, scroller) }, remove: { remove(clip, scroller) })
                            .overlay(alignment: isAfterTarget ? .bottom : .top) {
                                if clip.id == target {
                                    // In the middle of the gap between two cards.
                                    Capsule().fill(Palette.primary.color).overlay(Capsule().strokeBorder(Palette.fillEdge.color))
                                        .frame(height: 8).offset(y: isAfterTarget ? 12 : -12)
                                }
                            }
                            .opacity(clip.id == dragged ? 0.4 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("list")) } action: { frames[clip.id] = $0 }
                            .onDisappear { frames[clip.id] = nil }
                    }
                }
                .frame(maxWidth: 1040)
                .padding(.horizontal, 28).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .named("list"))
                    .onChanged { drag in
                        if dragged == nil { dragged = card(at: drag.startLocation) }
                        pointer = drag.location
                    }
                    .onEnded { _ in
                        if let dragged, let target {
                            animated { model.move(dragged, toPlaceOf: target) }
                            speak(dragged)
                        }
                        dragged = nil
                    })
            }
            .coordinateSpace(.named("list"))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .overlay(alignment: .topLeading) {
                if let clip = dragged.flatMap({ id in model.clips.first { $0.id == id } }) {
                    Thumbnail(clip: clip, time: clip.keptRanges[0].start)
                        .frame(width: 200)
                        .shadow(radius: 8)
                        .offset(x: pointer.x - 100, y: pointer.y - 56)
                        .allowsHitTesting(false)
                }
            }
            // What needs a look should not have to be searched for.
            .onChange(of: model.rejections.isEmpty) { _, isEmpty in
                if isEmpty, let marked = model.clips.first(where: { model.troubles[$0.id] != nil }) {
                    animated { scroller.scrollTo(marked.id, anchor: .center) }
                }
            }
            .task(id: dragged) {
                while dragged != nil, !Task.isCancelled {
                    scrollAlong(scroller)
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
        }
        .clipped()
    }

    /// One card at a time while the pointer is held near an edge.
    private func scrollAlong(_ scroller: ScrollViewProxy) {
        let edge: CGFloat = 60, ids = model.clips.map(\.id)
        let shown = ids.indices.filter { frames[ids[$0]].map { $0.maxY > 0 && $0.minY < height } == true }
        guard let first = shown.first, let last = shown.last, let top = frames[ids[first]], let bottom = frames[ids[last]] else { return }
        animated(.linear(duration: 0.3)) {
            if pointer.y < edge {
                scroller.scrollTo(ids[top.minY < 0 ? first : max(first - 1, 0)], anchor: .top)
            } else if pointer.y > height - edge {
                scroller.scrollTo(ids[bottom.maxY > height ? last : min(last + 1, ids.count - 1)], anchor: .bottom)
            }
        }
    }

    private var overview: some View {
        Flow(ends: .leading) {
            Text(model.session.plan.summary).textStyle(.body)
            if model.clips.count > 1 {
                Button("Sort by Name") { animated { model.sort(by: .name) } }
                    .disabled(model.isSorted(by: .name))
                Button("Sort by Date Taken") { animated { model.sort(by: .dateTaken) } }
                    .disabled(model.isSorted(by: .dateTaken))
            }
        }
        .buttonStyle(.big())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ClipCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    let clip: Clip
    let number: Int
    let problem: ClipProblem?
    let isFirst: Bool
    let isLast: Bool
    let spoken: AccessibilityFocusState<ChooseView.Spot?>.Binding
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            if model.clips.count > 1 { handle }
            Thumbnail(clip: clip, time: clip.keptRanges[0].start).frame(width: 220 / scale)
                .id(problem == nil ? clip.file : nil) // looks again when the file is back, or another one
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(number). \(Text(clip.isPhoto ? "Photo" : "Video"))").textStyle(.heading)
                    Text(clip.url.friendlyName).textStyle(.body).lineLimit(1).truncationMode(.middle)
                    if let problem {
                        Warning(text: Text(problem.message))
                    } else if clip.isPhoto {
                        Text("Shown for \(clip.duration.inWords)").textStyle(.body)
                    } else {
                        Text(clip.duration.inWords).textStyle(.body)
                        KeptSummary(clip: clip)
                        if clip.isMuted { SoundOff() }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityFocused(spoken, equals: .clip(clip.id))
                if let problem {
                    problemButtons(problem)
                } else if clip.isPhoto {
                    timeButtons
                } else {
                    Button { model.pickParts(of: clip) } label: { Label("Pick the Parts", systemImage: "flag.fill") }
                        .buttonStyle(.big())
                        .accessibilityLabel("Pick the parts to keep, video \(number)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 8) {
                Button { move(-1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    .disabled(isFirst)
                    .accessibilityLabel(clip.isPhoto ? "Move Up, photo \(number)" : "Move Up, video \(number)")
                Button { move(1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    .disabled(isLast)
                    .accessibilityLabel(clip.isPhoto ? "Move Down, photo \(number)" : "Move Down, video \(number)")
                // Far enough away that an unsteady hand does not hit it by mistake.
                Button { remove() } label: { Label("Remove", systemImage: "xmark") }
                    .buttonStyle(.big(.remove, fillsWidth: true))
                    .padding(.top, 18)
                    .accessibilityLabel(clip.isPhoto ? "Remove, photo \(number)" : "Remove, video \(number)")
            }
            .buttonStyle(.big(fillsWidth: true))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .card()
    }

    /// Shows that the card can be dragged. It works anywhere on the card; with the keyboard there are Move Up and Move Down.
    private var handle: some View {
        VStack(spacing: 2) {
            Image(systemName: "line.3.horizontal").font(.system(size: 26 * scale, weight: .semibold))
            Text("Drag").textStyle(.small)
        }
        .foregroundStyle(Palette.quietInk.color)
        .fixedSize()
        .accessibilityHidden(true)
    }

    @ViewBuilder private func problemButtons(_ problem: ClipProblem) -> some View {
        if [.missing, .noAccess, .anotherPhoto, .stuck, .notTried].contains(problem) || model.isCopy(clip) {
            Button { model.chooseAgain(clip) } label: { Label("Choose It Again", systemImage: model.isCopy(clip) ? "photo.on.rectangle.angled" : "folder") }
                .buttonStyle(.big())
                .accessibilityLabel(clip.isPhoto ? "Choose again, photo \(number)" : "Choose again, video \(number)")
        }
        if [.notOnThisMac, .unreadable, .unsupported].contains(problem), !model.isCopy(clip) {
            Button { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) } label: {
                Label(clip.isPhoto ? "Show the Photo in Finder" : "Show the Video in Finder", systemImage: "folder")
            }
            .buttonStyle(.big())
            .accessibilityLabel(clip.isPhoto ? "Show in Finder, photo \(number)" : "Show in Finder, video \(number)")
        }
    }

    private var timeButtons: some View {
        Flow(ends: .leading, spacing: 8) {
            Button { model.showLonger(clip, by: -1) } label: { Label("Shorter", systemImage: "minus") }
                .disabled(!clip.canShowLonger(by: -1))
                .accessibilityLabel("Show for less time, photo \(number)")
            Button { model.showLonger(clip, by: 1) } label: { Label("Longer", systemImage: "plus") }
                .disabled(!clip.canShowLonger(by: 1))
                .accessibilityLabel("Show for more time, photo \(number)")
        }
        .buttonStyle(.big())
    }
}

struct SoundOff: View {
    var body: some View { Label("Sound off", systemImage: "speaker.slash.fill").textStyle(.label) }
}

/// "Whole clip kept" or how much of the clip is kept.
struct KeptSummary: View {
    let clip: Clip

    var body: some View {
        Group {
            if clip.isKeptInFull {
                Label("Whole video kept", systemImage: "checkmark")
            } else {
                Label("Keeping \(clip.keptDuration.inWords)", systemImage: "flag.fill")
            }
        }
        .textStyle(.label)
    }
}
