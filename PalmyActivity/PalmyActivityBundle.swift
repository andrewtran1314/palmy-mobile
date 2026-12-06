import ActivityKit
import SwiftUI
import WidgetKit

/// Widget extension target hosting the meeting Live Activity. Marigold dot
/// + Palmy mark only — system dark material, no glass of our own.
@main
struct PalmyActivityBundle: WidgetBundle {
    var body: some Widget {
        MeetingLiveActivity()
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
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    buttons(ctx.state)
                }
            } compactLeading: {
                Image("palmy-mark")
                    .resizable()
                    .frame(width: 16, height: 16)
            } compactTrailing: {
                elapsedText(ctx.state)
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Circle().fill(marigold).frame(width: 8, height: 8)
            }
        }
    }

    @ViewBuilder
    private func lockScreen(_ ctx: ActivityViewContext<MeetingActivityAttributes>) -> some View {
        if ctx.state.phase == "ready" {
            HStack(spacing: 10) {
                Image("palmy-mark").resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Meeting notes ready")
                        .font(.headline)
                    Text("\(ctx.state.durationSeconds / 60) min · \(ctx.state.todoCount) to-dos")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(marigold).frame(width: 8, height: 8)
                    Text(ctx.state.paused ? "Palmy · Paused" : "Palmy · Recording")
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

    @ViewBuilder
    private func elapsedText(_ state: MeetingActivityAttributes.ContentState) -> some View {
        if state.paused {
            Text(Duration.seconds(Int(state.elapsedBeforeStart)),
                 format: .time(pattern: .minuteSecond))
        } else {
            Text(timerInterval: state.startedAt...Date.distantFuture,
                 countsDown: false)
        }
    }

    @ViewBuilder
    private func buttons(_ state: MeetingActivityAttributes.ContentState) -> some View {
        HStack(spacing: 12) {
            if state.paused {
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
