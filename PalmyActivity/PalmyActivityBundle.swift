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
            // Lock Screen / StandBy
            lockScreen(ctx)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Link(destination: URL(string: "palmy://notetaker")!) {
                        Label(ctx.attributes.title, image: "palmy-mark")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsedText(ctx.state)
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.center) {
                    if !ctx.state.lastLine.isEmpty {
                        Text(ctx.state.lastLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.head)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    buttons(ctx.state)
                }
            } compactLeading: {
                // Small app glyph hugging the island.
                Image("palmy-mark")
                    .resizable()
                    .frame(width: 18, height: 18)
                    .padding(3)
                    .background(marigold.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 6))
            } compactTrailing: {
                // Small monospaced clock hugging the island; pause glyph +
                // frozen time when paused, check when ready.
                if ctx.state.phase == "paused" {
                    HStack(spacing: 3) {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(marigold)
                        elapsedText(ctx.state)
                            .font(.system(size: 11).monospacedDigit())
                    }
                    .fixedSize()
                } else if ctx.state.phase == "ready" || ctx.state.phase == "saving" {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(marigold)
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
                if ctx.state.phase == "paused" {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(marigold)
                } else if ctx.state.phase == "ready" || ctx.state.phase == "saving" {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(marigold)
                } else {
                    Circle().fill(marigold).frame(width: 8, height: 8)
                }
            }
        }
    }

    @ViewBuilder
    private func lockScreen(_ ctx: ActivityViewContext<MeetingActivityAttributes>) -> some View {
        switch ctx.state.phase {
        case "ready":
            Link(destination: URL(string: "palmy://notetaker")!) {
                HStack(spacing: 10) {
                    Image("palmy-mark").resizable().frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Meeting notes ready")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("\(ctx.state.durationSeconds / 60) min · \(ctx.state.todoCount) to-dos")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .padding()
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
                    Text(ctx.state.phase == "paused" ? "Palmy · Paused" : "Palmy · Recording")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    elapsedText(ctx.state)
                        .font(.caption.monospacedDigit())
                }
                Link(destination: URL(string: "palmy://notetaker")!) {
                    Text(ctx.attributes.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if !ctx.state.lastLine.isEmpty {
                    Text(ctx.state.lastLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                buttons(ctx.state)
            }
            .padding()
        }
    }

    /// Recording: ticking clock (effective start = run start minus banked
    /// elapsed). Paused: the frozen elapsed as a static string.
    @ViewBuilder
    private func elapsedText(_ state: MeetingActivityAttributes.ContentState) -> some View {
        if state.phase == "paused" {
            Text(Duration.seconds(Int(state.pausedElapsed)),
                 format: .time(pattern: .minuteSecond))
        } else {
            Text(timerInterval: state.startedAt
                .addingTimeInterval(-state.pausedElapsed)...Date.distantFuture,
                 countsDown: false)
        }
    }

    @ViewBuilder
    private func buttons(_ state: MeetingActivityAttributes.ContentState) -> some View {
        HStack(spacing: 12) {
            if state.phase == "paused" {
                Button(intent: ResumeMeetingIntent()) {
                    Label("Resume", systemImage: "play.fill")
                }
            } else {
                Button(intent: PauseMeetingIntent()) {
                    Label("Pause", systemImage: "pause.fill")
                }
            }
            Spacer()
            Button(intent: StopMeetingIntent()) {
                Label("Stop", systemImage: "stop.fill")
            }
            .tint(.red)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
    }
}
