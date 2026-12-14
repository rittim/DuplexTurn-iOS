//
//  CaptionView.swift
//  VoiceAgentApp
//
//  The words as they're said, under the orb, and the sources a reply cited.
//

import SwiftUI

// MARK: - CaptionView

/// A caption: whoever is talking, as one steady paragraph. The agent's words in white, the user's in grey.
///
/// Text arrives as "everything so far", several times a second. Only what's new moves: the words already on screen
/// stay exactly where they are (the paragraph is left-aligned and never re-cut, so nothing reflows), the new words
/// fade up into place one after another, and when the paragraph outgrows the space the older lines glide up and fade
/// out at the top.
struct CaptionView: View {

    var caption: Caption?

    /// How much of the paragraph shows: about five calm editorial lines.
    static let visibleHeight: CGFloat = 168

    @State private var pieces: [CaptionPiece] = []
    @State private var speaker: Caption.Speaker = .agent
    /// Until when some words are still fading in (the timeline runs only until then).
    @State private var fadingUntil = Date.distantPast
    @State private var textHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: fadingUntil < .now)) { timeline in
            paragraph
                .textRenderer(FadeInRenderer(now: timeline.date.timeIntervalSinceReferenceDate,
                                             animated: !reduceMotion))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
        .offset(y: -overflow)
        .frame(maxWidth: 520)
        .frame(height: Self.visibleHeight, alignment: .top)
        .clipped()
        .mask(alignment: .top) { fadeMask }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: overflow)
        .opacity(caption == nil ? 0 : 1)
        .animation(.easeInOut(duration: 0.3), value: caption == nil)
        .onChange(of: caption, initial: true) { _, new in update(to: new) }
        .accessibilityElement()
        .accessibilityLabel(Text(accessibilityText))
    }

    // MARK: Layout

    private var paragraph: some View {
        pieces.reduce(Text(verbatim: "")) { text, piece in
            Text("\(text)\(Text(verbatim: piece.text).customAttribute(FadeIn(start: piece.start)))")
        }
        .font(.title2.weight(speaker == .agent ? .regular : .medium))
        .foregroundStyle(speaker == .agent ? Theme.primaryText.opacity(0.94) : Theme.secondaryText)
        .multilineTextAlignment(.center)
        .lineSpacing(5)
        .frame(maxWidth: .infinity, alignment: .center)
        .fixedSize(horizontal: false, vertical: true)
        .contentTransition(.identity)
    }

    /// How far the paragraph has outgrown the space: its oldest lines scroll out of view by this much.
    private var overflow: CGFloat { max(0, textHeight - Self.visibleHeight) }

    /// Fades the top edge once older lines are scrolling out under it.
    private var fadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: overflow > 0 ? 28 : 0)
            Color.black
        }
    }

    private var accessibilityText: String {
        guard let caption else { return "" }
        return caption.speaker == .agent ? String(localized: "Reply: \(caption.text)")
                                         : String(localized: "You: \(caption.text)")
    }

    // MARK: Updates

    /// Keeps what's unchanged, and adds what's new as a piece that fades in from now.
    private func update(to caption: Caption?) {
        guard let caption else { return }                       // fades out as it was
        let now = Date.now.timeIntervalSinceReferenceDate
        if caption.speaker != speaker {
            speaker = caption.speaker
            pieces = []
        }
        pieces = CaptionPiece.merge(pieces, into: caption.text, at: now)
        fadingUntil = .now.addingTimeInterval(FadeInRenderer.longest + 0.05)
    }
}

// MARK: - CaptionPiece

/// A stretch of the caption, and when it appeared (`-infinity`: settled, drawn as is).
nonisolated struct CaptionPiece: Equatable, Sendable {
    var text: String
    var start: TimeInterval

    static let settled = -TimeInterval.infinity

    /// The pieces for `text`: the words it shares with what's on screen keep their pieces (and their fades), and the
    /// rest is a new piece starting at `now`. Pieces that have finished fading are folded together.
    static func merge(_ pieces: [CaptionPiece], into text: String, at now: TimeInterval) -> [CaptionPiece] {
        let old = pieces.map(\.text).joined()
        let kept = sharedPrefix(old, text)

        var result: [CaptionPiece] = []
        var remaining = kept
        for piece in pieces where remaining > 0 {
            let take = min(piece.text.count, remaining)
            let start = now - piece.start > FadeInRenderer.longest ? settled : piece.start
            let part = String(piece.text.prefix(take))
            if let last = result.last, last.start == start {
                result[result.count - 1].text += part
            } else {
                result.append(CaptionPiece(text: part, start: start))
            }
            remaining -= take
        }
        let fresh = String(text.dropFirst(kept))
        if !fresh.isEmpty { result.append(CaptionPiece(text: fresh, start: now)) }
        return result
    }

    /// How many leading characters two texts share. When the new text revises a word (live transcripts do), it backs
    /// off to that word's start, so a half-changed word fades in whole (text without spaces, like Chinese, keeps every
    /// shared character).
    static func sharedPrefix(_ a: String, _ b: String) -> Int {
        let count = zip(a, b).prefix { $0 == $1 }.count
        guard count < a.count, count < b.count else { return count }      // one extends the other
        let prefix = b.prefix(count)
        guard let space = prefix.lastIndex(where: \.isWhitespace) else { return count }
        return prefix.distance(from: prefix.startIndex, to: space) + 1
    }
}

// MARK: - Fading in

/// Marks caption text with the moment it appeared.
nonisolated struct FadeIn: TextAttribute {
    var start: TimeInterval
}

/// Draws the caption with each new piece fading up into place, a glyph at a time from left to right.
nonisolated struct FadeInRenderer: TextRenderer {

    var now: TimeInterval
    var animated: Bool

    static let duration = 0.45
    /// Between one glyph starting and the next, and the most a piece's last glyph waits.
    static let stagger = 0.014
    static let maxStagger = 0.5
    /// From a piece appearing to its last glyph settling.
    static let longest = duration + maxStagger

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var glyphs: [TimeInterval: Int] = [:]            // each piece's glyphs so far, across lines
        for line in layout {
            for run in line {
                guard animated, let fade = run[FadeIn.self], fade.start.isFinite else {
                    context.draw(run)
                    continue
                }
                var index = glyphs[fade.start, default: 0]
                for slice in run {
                    let delay = min(Double(index) * Self.stagger, Self.maxStagger)
                    let t = min(1, max(0, (now - fade.start - delay) / Self.duration))
                    let eased = 1 - pow(1 - t, 3)
                    if eased >= 1 {
                        context.draw(slice)
                    } else if eased > 0 {
                        var glyph = context
                        glyph.opacity = eased
                        glyph.translateBy(x: 0, y: (1 - eased) * 6)
                        glyph.draw(slice)
                    }
                    index += 1
                }
                glyphs[fade.start] = index
            }
        }
    }
}

// MARK: - SourcesChip

/// "2 sources": the latest reply's citations, opening the transcript where they're listed.
struct SourcesChip: View {

    var count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(count == 1 ? String(localized: "1 source") : String(localized: "\(count) sources"))
            } icon: {
                Image(systemName: "link")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.primaryText.opacity(0.8))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .adaptiveGlass(in: Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityHint(Text("Shows them in the transcript"))
    }
}

#Preview {
    @Previewable @State var caption = Caption(text: "Light showers", speaker: .agent)
    VStack(spacing: 30) {
        CaptionView(caption: caption)
        Button("More") {
            caption.text += [" in the afternoon,", " about a 60% chance,", " so take an umbrella.",
                             " It clears up by the evening."].randomElement()!
        }
    }
    .padding(28)
    .frame(maxHeight: .infinity)
    .background(.black)
}
