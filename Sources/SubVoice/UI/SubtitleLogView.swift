import SwiftUI

public struct SubtitleLogView: View {
    @ObservedObject var appState: AppState
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Журнал субтитров (\(appState.subtitleLog.count))")
                    .font(.headline)
                
                Spacer()
                
                Button(role: .destructive) {
                    appState.clearLog()
                } label: {
                    Label("Очистить", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(appState.subtitleLog.isEmpty)
            }
            .padding(.horizontal, 4)
            
            if appState.subtitleLog.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary.opacity(0.6))
                    Text("Здесь будут появляться распознанные и озвученные субтитры")
                        .foregroundColor(.secondary)
                        .font(.callout)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.4))
                .cornerRadius(8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.subtitleLog) { entry in
                            SubtitleLogRow(entry: entry)
                        }
                    }
                    .padding(4)
                }
                .background(Color(NSColor.controlBackgroundColor).opacity(0.4))
                .cornerRadius(8)
            }
        }
    }
}

struct SubtitleLogRow: View {
    let entry: SubtitleLogEntry
    
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(entry.formattedTime)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .padding(.top, 2)
            
            badge(for: entry.role)
            
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.fullText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                
                if let spoken = entry.spokenText, !spoken.isEmpty {
                    Text("🗣️ Озвучено: \(spoken)")
                        .font(.system(size: 12))
                        .foregroundColor(.accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(Color(NSColor.windowBackgroundColor).opacity(0.6))
        .cornerRadius(6)
    }
    
    @ViewBuilder
    private func badge(for role: SubtitleRole) -> some View {
        switch role {
        case .femaleDialogue(let speaker, _):
            HStack(spacing: 4) {
                Text("👩")
                Text(speaker)
            }
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.pink.opacity(0.2))
            .foregroundColor(.pink)
            .cornerRadius(4)
            
        case .maleDialogue(let speaker, _):
            HStack(spacing: 4) {
                Text("👨")
                Text(speaker)
            }
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.blue.opacity(0.2))
            .foregroundColor(.blue)
            .cornerRadius(4)
            
        case .actionHint:
            HStack(spacing: 4) {
                Text("📢")
                Text("Подсказка")
            }
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.2))
            .foregroundColor(.orange)
            .cornerRadius(4)
        }
    }
}
