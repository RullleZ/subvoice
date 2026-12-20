import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

struct SubVoiceLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SubVoiceActivityAttributes.self) { context in
            // Lock Screen / Banner Live Activity
            LockScreenLiveActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                // Expanded UI
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        statusIcon(for: state)
                            .font(.headline)
                        Text("SubVoice")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        if state.queueCount > 0 {
                            Text("+\(state.queueCount)")
                                .font(.caption2.monospacedDigit().bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.35), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        Text(state.engineName)
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.18), in: Capsule())
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(displaySubtitle(for: state))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 8) {
                            Button(intent: ToggleSubVoicePauseIntent()) {
                                Label(
                                    state.isPaused ? "Продолжить" : "Пауза",
                                    systemImage: state.isPaused ? "play.fill" : "pause.fill"
                                )
                                .font(.caption2.bold())
                                .frame(maxWidth: .infinity)
                            }
                            .tint(state.isPaused ? .green : .orange)

                            Button(intent: StopSubVoiceSpeechIntent()) {
                                Label("Стоп", systemImage: "stop.fill")
                                    .font(.caption2.bold())
                                    .frame(maxWidth: .infinity)
                            }
                            .tint(.red)
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                statusIcon(for: state)
                    .font(.caption)
            } compactTrailing: {
                if state.isPaused {
                    Image(systemName: "pause.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if state.queueCount > 0 {
                    Text("\(state.queueCount)")
                        .font(.caption2.monospacedDigit().bold())
                        .foregroundStyle(.cyan)
                } else if state.isSpeaking {
                    Image(systemName: "waveform")
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                } else if state.isBroadcastActive {
                    Circle()
                        .fill(.green)
                        .frame(width: 8, height: 8)
                } else {
                    Text("SV")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                statusIcon(for: state)
                    .font(.caption2)
            }
            .widgetURL(URL(string: "subvoice://open"))
        }
    }

    private func statusIcon(for state: SubVoiceActivityAttributes.ContentState) -> some View {
        let symbol: String
        let color: Color
        if state.isPaused {
            symbol = "speaker.slash.fill"
            color = .orange
        } else if state.isSpeaking {
            symbol = "waveform.circle.fill"
            color = .cyan
        } else if state.isBroadcastActive {
            symbol = "text.bubble.fill"
            color = .green
        } else {
            symbol = "captions.bubble"
            color = .gray
        }
        return Image(systemName: symbol)
            .foregroundStyle(color)
    }

    private func displaySubtitle(for state: SubVoiceActivityAttributes.ContentState) -> String {
        if !state.lastText.isEmpty {
            return state.lastText
        }
        return state.status
    }
}

private struct LockScreenLiveActivityView: View {
    let state: SubVoiceActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: state.isPaused ? "speaker.slash.fill" : (state.isSpeaking ? "waveform" : "captions.bubble.fill"))
                    .foregroundStyle(state.isPaused ? .orange : (state.isSpeaking ? .cyan : (state.isBroadcastActive ? .green : .gray)))

                Text("SubVoice")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)

                Text(state.engineName)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.18), in: Capsule())
                    .foregroundStyle(.white.opacity(0.9))

                Spacer()

                if state.queueCount > 0 {
                    Text("Очередь: \(state.queueCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.cyan)
                } else {
                    Text(state.isPaused ? "Пауза" : (state.isBroadcastActive ? "В эфире" : "Ожидание"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            Text(state.lastText.isEmpty ? state.status : state.lastText)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)

            HStack(spacing: 10) {
                Button(intent: ToggleSubVoicePauseIntent()) {
                    Label(
                        state.isPaused ? "Продолжить" : "Пауза",
                        systemImage: state.isPaused ? "play.fill" : "pause.fill"
                    )
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isPaused ? .green : .orange)

                Button(intent: StopSubVoiceSpeechIntent()) {
                    Label("Стоп", systemImage: "stop.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(14)
    }
}
