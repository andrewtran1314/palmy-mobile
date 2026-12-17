import SwiftUI

/// Shared auto-scrolling live transcript surface (dictation, meetings, asks).
///
/// Behaviour mirrors Apple dictation / Otter: the caret line stays pinned to
/// the bottom while text grows — the follow is instant, not animated, so a
/// ~10 Hz partial stream reads as smooth growth instead of stacked scroll
/// animations. When the user drags up, the pin releases and a "jump to
/// latest" pill appears until tapped. Partial (non-final) text renders muted
/// inline right after the finalized text, which never reflows backwards.
struct LiveTranscriptView<Content: View>: View {
    var minHeight: CGFloat = 0
    var maxHeight: CGFloat = 200
    /// Fires the bottom-follow; pass the combined rendered text.
    var tick: String
    @ViewBuilder var content: Content

    @State private var pinnedToBottom = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(minHeight: CGFloat = 0, maxHeight: CGFloat = 200, tick: String,
         @ViewBuilder content: () -> Content) {
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.tick = tick
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    content
                    Color.clear.frame(height: 1).id(tailId)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
            }
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .scrollDismissesKeyboard(.never)
            .simultaneousGesture(
                DragGesture(minimumDistance: 1).onChanged { _ in pinnedToBottom = false }
            )
            .onChange(of: tick) { _, _ in
                if pinnedToBottom {
                    var t = Transaction()
                    t.animation = nil
                    withTransaction(t) { proxy.scrollTo(tailId, anchor: .bottom) }
                }
            }
            .onAppear {
                if pinnedToBottom { proxy.scrollTo(tailId, anchor: .bottom) }
            }
            .overlay(alignment: .bottom) { jumpPill(proxy) }
        }
    }

    private var tailId: String { "liveTranscript.tail" }

    @ViewBuilder private func jumpPill(_ proxy: ScrollViewProxy) -> some View {
        if !pinnedToBottom {
            Button {
                pinnedToBottom = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    proxy.scrollTo(tailId, anchor: .bottom)
                }
            } label: {
                Label(String(localized: "Latest"), systemImage: "arrow.down")
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(PalmyTheme.accent, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 6)
            .accessibilityLabel("Jump to latest")
            .accessibilityIdentifier("jumpToLatest")
            .transition(.opacity)
        }
    }
}

extension LiveTranscriptView where Content == Text {
    /// Finalized text in full color with the in-flight partial appended
    /// inline in muted color — one flowing line, no mid-sentence break.
    init(final: String, partial: String,
         placeholder: String = String(localized: "Listening…"),
         font: Font = PalmyFont.body,
         minHeight: CGFloat = 0, maxHeight: CGFloat = 200) {
        self.init(minHeight: minHeight, maxHeight: maxHeight,
                  tick: final + partial) {
            transcriptText(settled: final, preview: partial, placeholder: placeholder)
                .font(font)
        }
    }
}

func transcriptText(settled: String, preview: String, placeholder: String) -> Text {
    guard !settled.isEmpty || !preview.isEmpty else {
        return Text(placeholder).foregroundStyle(PalmyTheme.fgMuted)
    }
    var text = AttributedString(settled)
    text.foregroundColor = PalmyTheme.fg
    if !preview.isEmpty {
        var muted = AttributedString(settled.isEmpty || settled.last?.isWhitespace == true ? preview : " " + preview)
        muted.foregroundColor = PalmyTheme.fgMuted
        text.append(muted)
    }
    return Text(text)
}
