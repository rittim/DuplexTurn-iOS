//
//  TranscriptRows.swift
//  VoiceAgentApp
//
//  The conversation as text: the user's words, the agent's backchannels and replies, and the sources they cited.
//

import SwiftUI

// MARK: - ExchangeLine

/// A line of the log with its place in it (its identity: the log only ever grows).
struct ExchangeLine: Identifiable, Equatable {
    let id: Int
    let said: Said
}

// MARK: - UserTurnRow

/// The user's turn as one row: the agent's backchannels on the left, the user's words on the right.
struct UserTurnRow: View {

    var turn: UserTurn

    var body: some View {
        UserTurnLayout {
            if !turn.acks.isEmpty {
                AckBubble(acks: turn.acks)
            }
            Text(turn.text)
                .font(.body)
                .foregroundStyle(Theme.primaryText.opacity(0.92))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.userBubble, in: UnevenRoundedRectangle(
                    topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18))
                .textSelection(.enabled)
                .accessibilityLabel(Text("You: \(turn.text)"))
        }
    }
}

// MARK: - AckBubble

/// The agent's backchannels while the user spoke ("Mm-hm. Right."), in a bubble of the agent's.
struct AckBubble: View {

    var acks: [String]

    var body: some View {
        Text(acks.joined(separator: " "))
            .font(.subheadline)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.agentCard, in: UnevenRoundedRectangle(
                topLeadingRadius: 16, bottomLeadingRadius: 6, bottomTrailingRadius: 16, topTrailingRadius: 16))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 6, bottomTrailingRadius: 16,
                                            topTrailingRadius: 16).strokeBorder(Theme.hairline))
    }
}

// MARK: - UserTurnLayout

/// The user's row, sized as the web page sizes it: the agent's backchannels on the left, up to 40% of the width, and
/// the user's words on the right, up to 85% of what's left; both sit on the row's bottom edge. (An `HStack` would
/// squeeze one or the other when the words run long.)
private struct UserTurnLayout: Layout {

    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measure(subviews, width: proposal.width)
        let width = proposal.width ?? sizes.map(\.width).reduce(spacing * CGFloat(max(sizes.count - 1, 0)), +)
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(subviews, width: bounds.width)
        for (index, size) in sizes.enumerated() {
            let isWords = index == sizes.count - 1
            let x = isWords ? bounds.maxX - size.width : bounds.minX
            subviews[index].place(at: CGPoint(x: x, y: bounds.maxY - size.height), proposal: ProposedViewSize(size))
        }
    }

    /// The backchannels first (if any), then the words in the room left beside them.
    private func measure(_ subviews: Subviews, width: CGFloat?) -> [CGSize] {
        guard let width else { return subviews.map { $0.sizeThatFits(.unspecified) } }
        guard subviews.count == 2 else {
            return subviews.map { $0.sizeThatFits(ProposedViewSize(width: width * 0.85, height: nil)) }
        }
        let acks = subviews[0].sizeThatFits(ProposedViewSize(width: width * 0.4, height: nil))
        let room = max(0, width - acks.width - spacing)
        let words = subviews[1].sizeThatFits(ProposedViewSize(width: room * 0.85, height: nil))
        return [acks, words]
    }
}

// MARK: - AgentCard

/// The agent's line: a reply (or a background task's result), whether it was cut off, and its sources.
struct AgentCard: View {

    var turn: AgentTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let task = turn.task {
                Label("Task #\(task) done", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
            }
            replyText
            if !turn.links.isEmpty { SourceLinks(links: turn.links) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.agentCard, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.hairline))
    }

    private var replyText: some View {
        let cutOff = turn.wasCutOff ? Text(" (cut off)").foregroundStyle(Theme.tertiaryText) : Text(verbatim: "")
        return Text("\(turn.text)\(cutOff)")
            .font(.body)
            .foregroundStyle(Theme.primaryText.opacity(0.95))
            .lineSpacing(2)
            .textSelection(.enabled)
    }
}

// MARK: - SourceLinks

/// The sources a reply cited, as chips that open in the browser. Shown, never spoken.
struct SourceLinks: View {

    var links: [SourceLink]

    var body: some View {
        FlowLayout(alignment: .leading, spacing: 8, lineSpacing: 8) {
            ForEach(links) { link in
                if let url = link.webURL {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text(link.label).lineLimit(1)
                            Image(systemName: "arrow.up.right").imageScale(.small)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.primaryText.opacity(0.88))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.1), in: .capsule)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                    }
                    .accessibilityHint(Text(url.host() ?? link.url))
                }
            }
        }
    }
}

#Preview("Transcript rows") {
    VStack(spacing: 14) {
        UserTurnRow(turn: UserTurn(text: "Will it rain in London tomorrow?", acks: ["Mm-hm."]))
        AgentCard(turn: AgentTurn(
            text: "Light showers in the afternoon, about a 60% chance, so take an umbrella.",
            links: [SourceLink(label: "Met Office", url: "https://www.metoffice.gov.uk")], task: nil, wasCutOff: false))
    }
    .padding()
    .frame(maxHeight: .infinity)
    .background(.black)
}
