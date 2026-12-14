//
//  TranscriptSheet.swift
//  VoiceAgentApp
//
//  The whole conversation as text, kept across conversations until the app quits.
//

import SwiftUI

// MARK: - TranscriptSheet

struct TranscriptSheet: View {

    var lines: [ExchangeLine]
    var characterName: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if lines.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing yet", systemImage: "text.bubble")
                    } description: {
                        Text("What you and \(characterName) say shows up here.")
                    }
                } else {
                    transcript
                }
            }
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !lines.isEmpty {
                        ShareLink(item: plainText) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel(Text("Share the conversation"))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(lines) { line in
                    VStack(alignment: line.said.isUser ? .trailing : .leading, spacing: 4) {
                        Text(line.said.isUser ? String(localized: "You") : characterName)
                            .font(.caption2.weight(.semibold))
                            .textCase(.uppercase)
                            .tracking(0.8)
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.horizontal, 4)
                        switch line.said {
                        case .user(let turn): UserTurnRow(turn: turn)
                        case .agent(let turn): AgentCard(turn: turn)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: line.said.isUser ? .trailing : .leading)
                }
            }
            .padding(.horizontal, Theme.Metrics.margin)
            .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)                // the newest first in view
    }

    /// The conversation as plain text, to share.
    private var plainText: String {
        lines.map { line in
            switch line.said {
            case .user(let turn): "You: \(turn.text)"
            case .agent(let turn):
                "\(characterName): \(turn.text)" + turn.links.map { "\n  \($0.label) <\($0.url)>" }.joined()
            }
        }
        .joined(separator: "\n\n")
    }
}
