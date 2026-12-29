import EditorCore
import SwiftUI

struct ChooseView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.updates.isBusy {
            UpdateProgress()
        } else if model.isOpeningFiles {
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Opening your photos and videos…").font(.bigBody)
            }
        } else if model.isAskingAboutLastTime {
            VStack(spacing: 24) {
                if let work = model.workOfLastTime {
                    Text("Do you want to carry on with your last video?").font(.bigTitle)
                    Text("It is not finished yet. Photos and videos you chose: \(work.clips.count).")
                        .font(.bigBody)
                    HStack(spacing: 16) {
                        Button { Task { await model.carryOn() } } label: { Label("Carry On", systemImage: "arrow.right") }
                            .buttonStyle(.big(.primary))
                            .keyboardShortcut(.defaultAction)
                        Button { model.startFresh() } label: { Label("Start a New Video", systemImage: "plus") }
                            .buttonStyle(.big())
                    }
                } else {
                    Text("Your last video cannot be opened again.").font(.bigTitle)
                    Text("Your original photos and videos are safe. What you had chosen is not deleted, so someone may still be able to help with it.")
                        .font(.bigBody)
                    Button { model.startFresh() } label: { Label("Start a New Video", systemImage: "plus") }
                        .buttonStyle(.big(.primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .multilineTextAlignment(.center)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { UpdateOffer(updates: model.updates) }
        } else if model.clips.isEmpty {
            VStack(spacing: 24) {
                Text("Make one video from your best moments").font(.bigTitle)
                Text("Start by choosing the photos and videos you want to use. The originals will not be changed.")
                    .font(.bigBody)
                    .multilineTextAlignment(.center)
                Button { model.chooseFiles() } label: {
                    Label("Choose Photos and Videos", systemImage: "folder").font(.system(size: 28, weight: .bold)).padding(20)
                }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { UpdateOffer(updates: model.updates) }
        } else {
            VStack(spacing: 0) {
                if model.isKeepingWorkImpossible {
                    Label("What you choose cannot be kept for next time. Please save your video before you close the app.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.bigBody)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28).padding(.vertical, 14)
                    Divider()
                }
                ClipList()
                Divider()
                HStack {
                    Button { model.chooseFiles() } label: { Label("Add More Photos and Videos", systemImage: "plus") }
                        .buttonStyle(.big())
                    Spacer()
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
                .padding(.horizontal, 28).padding(.vertical, 18)
            }
        }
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

    private var target: Clip.ID? {
        guard let dragged, let found = card(at: pointer), found != dragged else { return nil }
        return found
    }

    private func card(at point: CGPoint) -> Clip.ID? { frames.first { $0.value.insetBy(dx: 0, dy: -8).contains(point) }?.key }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(spacing: 16) {
                    if model.clips.count > 1 { ordering }
                    ForEach(model.clips) { clip in
                        ClipCard(clip: clip, number: model.number(of: clip.id), problem: model.troubles[clip.id],
                                 isFirst: clip.id == model.clips.first?.id, isLast: clip.id == model.clips.last?.id,
                                 isTarget: clip.id == target)
                            .opacity(clip.id == dragged ? 0.4 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("list")) } action: { frames[clip.id] = $0 }
                            .onDisappear { frames[clip.id] = nil }
                    }
                }
                .padding(28)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .named("list"))
                    .onChanged { drag in
                        if dragged == nil { dragged = card(at: drag.startLocation) }
                        pointer = drag.location
                    }
                    .onEnded { _ in
                        if let dragged, let target { withAnimation { model.move(dragged, toPlaceOf: target) } }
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
        withAnimation(.linear(duration: 0.3)) {
            if pointer.y < edge {
                scroller.scrollTo(ids[top.minY < 0 ? first : max(first - 1, 0)], anchor: .top)
            } else if pointer.y > height - edge {
                scroller.scrollTo(ids[bottom.maxY > height ? last : min(last + 1, ids.count - 1)], anchor: .bottom)
            }
        }
    }

    private var ordering: some View {
        HStack(spacing: 12) {
            Text("To change the order, drag a photo or video to its new place.").font(.bigBody)
            Spacer(minLength: 0)
            Button("Sort by Name") { withAnimation { model.sort(by: .name) } }
                .disabled(model.isSorted(by: .name))
            Button("Sort by Date Taken") { withAnimation { model.sort(by: .dateTaken) } }
                .disabled(model.isSorted(by: .dateTaken))
        }
        .buttonStyle(.big())
    }
}

private struct ClipCard: View {
    @Environment(AppModel.self) private var model
    let clip: Clip
    let number: Int
    let problem: ClipProblem?
    let isFirst: Bool
    let isLast: Bool
    /// Whether a card that is being dragged would take this place.
    let isTarget: Bool

    var body: some View {
        HStack(spacing: 22) {
            Thumbnail(clip: clip, time: clip.keptRanges[0].start).frame(width: 240)
                .id(problem == nil ? clip.file : nil) // looks again when the file is back, or another one
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(number). \(Text(clip.isPhoto ? "Photo" : "Video"))").font(.bigHeading)
                    Text(clip.url.friendlyName).font(.bigBody).lineLimit(1).truncationMode(.middle)
                    if let problem {
                        Label { Text(problem.message) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .font(.system(size: 20, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    } else if clip.isPhoto {
                        Text("Shown for \(clip.duration.inWords)").font(.bigBody)
                    } else {
                        Text(clip.duration.inWords).font(.bigBody)
                        KeptSummary(clip: clip)
                    }
                }
                .accessibilityElement(children: .combine)
                if let problem, [.missing, .noAccess, .anotherPhoto].contains(problem) {
                    Button { model.chooseAgain(clip) } label: { Label("Choose It Again", systemImage: "folder") }
                        .buttonStyle(.big())
                        .accessibilityLabel(clip.isPhoto ? "Choose again, photo \(number)" : "Choose again, video \(number)")
                }
                if problem == .notOnThisMac {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) } label: { Label(clip.isPhoto ? "Show the Photo in Finder" : "Show the Video in Finder", systemImage: "folder") }
                        .buttonStyle(.big())
                        .accessibilityLabel(clip.isPhoto ? "Show in Finder, photo \(number)" : "Show in Finder, video \(number)")
                }
                if clip.isPhoto, problem == nil { timeButtons }
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Button { model.move(clip, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    .disabled(isFirst)
                    .accessibilityLabel(clip.isPhoto ? "Move Up, photo \(number)" : "Move Up, video \(number)")
                Button { model.move(clip, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    .disabled(isLast)
                    .accessibilityLabel(clip.isPhoto ? "Move Down, photo \(number)" : "Move Down, video \(number)")
                Button { model.remove(clip) } label: { Label("Remove", systemImage: "xmark") }
                    .accessibilityLabel(clip.isPhoto ? "Remove, photo \(number)" : "Remove, video \(number)")
            }
            .buttonStyle(.big(fillsWidth: true))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isTarget ? Color.accentColor : .primary.opacity(0.25), lineWidth: isTarget ? 5 : 1))
    }

    private var timeButtons: some View {
        HStack(spacing: 8) {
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

/// "Whole clip kept" or how much of the clip is kept.
struct KeptSummary: View {
    let clip: Clip

    var body: some View {
        Group {
            if clip.isKeptInFull {
                Label("Whole video kept", systemImage: "checkmark")
            } else {
                Label("Keeping \(clip.keptDuration.inWords)", systemImage: "scissors")
            }
        }
        .font(.system(size: 20, weight: .semibold))
    }
}
