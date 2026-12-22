import ActivityKit
import SwiftUI
import WidgetKit

/// Widget extension target hosting the meeting Live Activity. Marigold dot
/// + Palmy mark only — system dark material, no glass of our own.
@main
struct PalmyActivityBundle: WidgetBundle {
    var body: some Widget {
        MeetingLiveActivity()
        DictateLockScreenWidget()
        if #available(iOS 18.0, *) {
            DictateControl()
        }
    }
}

private let marigold = Color(red: 0.93, green: 0.62, blue: 0.10)

struct MeetingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingActivityAttributes.self) { ctx in
            lockScreen(ctx).widgetURL(link(for: ctx))
        } dynamicIsland: { ctx in
            let url = link(for: ctx)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Image("palmy-mark").resizable().scaledToFit()
                                .frame(width: 16, height: 16)
                                .accessibilityHidden(true)
                            Text(title(for: ctx))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .privacySensitive()
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsedText(ctx.state)
                        .font(.caption.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(width: 58, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.center) {
                    if ctx.state.canControl && !ctx.isStale && !ctx.state.lastLine.isEmpty {
                        Text(ctx.state.lastLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.head)
                            .privacySensitive()
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if ctx.state.canControl, !ctx.isStale, let id = ctx.attributes.recordingId {
                        buttons(ctx.state, id: id)
                    } else {
                        Text(status(ctx)).font(.caption)
                    }
                }
            } compactLeading: {
                // Small app glyph hugging the island.
                Image("palmy-mark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
            } compactTrailing: {
                // Small monospaced clock hugging the island; pause glyph +
                // frozen time when paused, check when ready.
                if ctx.isStale || !ctx.state.canControl {
                    Image(systemName: statusIcon(ctx)).font(.system(size: 10, weight: .bold))
                        .foregroundStyle(marigold)
                } else if ctx.state.phase == "paused" || ctx.state.muted == true {
                    HStack(spacing: 3) {
                        Image(systemName: statusIcon(ctx))
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(marigold)
                        elapsedText(ctx.state)
                            .font(.system(size: 11).monospacedDigit())
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 48)
                    }
                    .fixedSize()
                } else {
                    // Text(timerInterval:) grabs all width — pin it to a
                    // "0:00:00"-sized monospaced frame hugging the island.
                    elapsedText(ctx.state)
                        .font(.system(size: 11).monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52, alignment: .trailing)
                        .lineLimit(1)
                }
            } minimal: {
                if ctx.isStale || ctx.state.phase != "recording" || ctx.state.muted == true {
                    Image(systemName: statusIcon(ctx))
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(marigold)
                } else {
                    Circle().fill(marigold).frame(width: 8, height: 8)
                }
            }
            .widgetURL(url)
        }
    }

    @ViewBuilder
    private func lockScreen(_ ctx: ActivityViewContext<MeetingActivityAttributes>) -> some View {
        switch ctx.state.phase {
        case "ready":
            Link(destination: link(for: ctx)) {
                HStack(spacing: 12) {
                    Image("palmy-mark").resizable().scaledToFit()
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title(for: ctx))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .privacySensitive()
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(marigold)
                                .accessibilityHidden(true)
                            Text("Meeting saved")
                            Text("·")
                            if ctx.state.transcriptionPending == true {
                                Text("Transcription pending")
                            } else {
                                elapsedText(ctx.state)
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        Text("Open")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(marigold.opacity(0.18), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        case "saving":
            HStack(spacing: 10) {
                Image("palmy-mark").resizable().frame(width: 28, height: 28)
                Text("Saving…")
                    .font(.headline)
                Spacer()
                ProgressView()
            }
            .padding()
        default:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(marigold).frame(width: 8, height: 8)
                    Text(status(ctx))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if !ctx.isStale {
                        elapsedText(ctx.state).font(.caption.monospacedDigit())
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72, alignment: .trailing)
                    }
                }
                Link(destination: link(for: ctx)) {
                    Text(title(for: ctx))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .privacySensitive()
                }
                if !ctx.isStale && !ctx.state.lastLine.isEmpty {
                    Text(ctx.state.lastLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .privacySensitive()
                }
                if !ctx.isStale, let id = ctx.attributes.recordingId { buttons(ctx.state, id: id) }
            }
            .padding()
        }
    }

    /// Recording: ticking clock (effective start = run start minus banked
    /// elapsed). Paused: the frozen elapsed as a static string.
    @ViewBuilder
    private func elapsedText(_ state: MeetingActivityAttributes.ContentState) -> some View {
        if state.phase != "recording" {
            let seconds = state.phase == "paused" ? Int(state.pausedElapsed) : state.durationSeconds
            Text(Duration.seconds(seconds), format: .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
        } else {
            Text(timerInterval: state.startedAt
                .addingTimeInterval(-state.pausedElapsed)...Date.distantFuture,
                 countsDown: false)
        }
    }

    @ViewBuilder
    private func buttons(_ state: MeetingActivityAttributes.ContentState, id: UUID) -> some View {
        HStack(spacing: 8) {
            if state.phase == "paused" {
                Button(intent: ResumeMeetingIntent(recordingId: id)) {
                    Label("Resume", systemImage: "play.fill").labelStyle(.iconOnly).frame(minWidth: 30, minHeight: 30)
                }
            } else {
                Button(intent: PauseMeetingIntent(recordingId: id)) {
                    Label("Pause", systemImage: "pause.fill").labelStyle(.iconOnly).frame(minWidth: 30, minHeight: 30)
                }
            }
            Button(intent: MuteMeetingIntent(recordingId: id, muted: state.muted != true)) {
                Label(state.muted == true ? "Unmute" : "Mute", systemImage: state.muted == true ? "mic.slash.fill" : "mic.fill")
                    .labelStyle(.iconOnly).frame(minWidth: 30, minHeight: 30)
            }
            Spacer()
            Button(intent: StopMeetingIntent(recordingId: id)) {
                Label("Stop and save", systemImage: "stop.fill").frame(minHeight: 30)
            }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .tint(marigold)
    }

    private func link(for ctx: ActivityViewContext<MeetingActivityAttributes>) -> URL {
        MeetingActivityRoute(recordingId: ctx.state.canControl ? ctx.attributes.recordingId : nil,
                             itemId: ctx.state.phase == "ready" ? ctx.attributes.itemId : nil).url
    }

    private func title(for ctx: ActivityViewContext<MeetingActivityAttributes>) -> String {
        ctx.attributes.title.isEmpty ? String(localized: "Meeting") : ctx.attributes.title
    }

    private func status(_ ctx: ActivityViewContext<MeetingActivityAttributes>) -> LocalizedStringKey {
        if ctx.isStale { return "Open Palmy to check recording" }
        switch ctx.state.phase {
        case "saving": return "Saving…"
        case "ready": return "Meeting saved"
        case "paused": return "Palmy · Paused"
        default: return ctx.state.muted == true ? "Microphone muted" : "Palmy · Recording"
        }
    }

    private func statusIcon(_ ctx: ActivityViewContext<MeetingActivityAttributes>) -> String {
        if ctx.isStale { return "exclamationmark.circle" }
        switch ctx.state.phase {
        case "paused": return "pause.fill"
        case "saving": return "hourglass"
        case "ready": return "checkmark"
        default: return ctx.state.muted == true ? "mic.slash.fill" : "waveform"
        }
    }
}
