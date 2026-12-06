import SwiftUI

/// Shared chat bubbles (iMessage/ChatGPT pattern): the user talks from the
/// right in accentSoft, Palmy answers from the left in a surfaced bubble
/// with its mascot. Used by AskPalmyView and MeetingAskSheet.

/// One speech-bubble shape — the 6pt "tail" corner varies by side.
private func bubbleShape(user: Bool) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
        topLeadingRadius: 18,
        bottomLeadingRadius: user ? 18 : 6,
        bottomTrailingRadius: user ? 6 : 18,
        topTrailingRadius: 18,
        style: .continuous)
}

/// Right-aligned user message — accentSoft, 6pt bottom-trailing corner.
struct UserBubble<Content: View>: View {
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    init(text: String) where Content == Text {
        self.init { Text(text) }
    }

    var body: some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 6) { content() }
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(PalmyTheme.accentSoft,
                            in: bubbleShape(user: true))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Left-aligned Palmy message — surfaceRaised + hairline, 6pt
/// bottom-leading corner, mascot avatar on the group's last bubble.
struct PalmyBubble<Content: View>: View {
    /// False keeps a 28pt gutter so consecutive bubbles stay aligned.
    var showAvatar = true
    var mascotState: PalmyState = .idle
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if showAvatar {
                PalmyMascot(state: mascotState, size: 28)
            } else {
                Color.clear.frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(12)
                .background(PalmyTheme.surfaceRaised,
                            in: bubbleShape(user: false))
                .overlay(bubbleShape(user: false)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
    }
}

/// Palmy is working: mascot + three dots in a staggered wave, with an
/// optional rotating caption that fades in after `captionDelay` seconds.
struct ThinkingBubble: View {
    /// Rotated every ~2.5s once shown ("Reading the transcript…" etc.).
    var captions: [String] = []
    /// Seconds before the first caption appears (~3s feels patient).
    var captionDelay: TimeInterval = 3.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wave = false
    @State private var captionIndex = 0
    @State private var showCaption = false
    @State private var captionTask: Task<Void, Never>?

    var body: some View {
        PalmyBubble(mascotState: .reading) {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(PalmyTheme.fgMuted)
                        .frame(width: 6, height: 6)
                        .opacity(wave ? 1 : 0.3)
                        .animation(
                            reduceMotion
                                ? .easeInOut(duration: 2.4)
                                    .repeatForever(autoreverses: true)
                                : .easeInOut(duration: 0.45)
                                    .repeatForever(autoreverses: true)
                                    .delay(0.15 * Double(i)),
                            value: wave)
                }
            }
            .padding(.vertical, 4)
            if showCaption, !captions.isEmpty {
                Text(captions[captionIndex % captions.count])
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .id(captionIndex)
                    .transition(.opacity)
            }
        }
        .accessibilityIdentifier("thinkingBubble")
        .onAppear {
            wave = true
            guard !captions.isEmpty else { return }
            captionTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(captionDelay * 1e9))
                withAnimation(.easeInOut(duration: 0.25)) { showCaption = true }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) { captionIndex += 1 }
                }
            }
        }
        .onDisappear { captionTask?.cancel() }
    }
}
