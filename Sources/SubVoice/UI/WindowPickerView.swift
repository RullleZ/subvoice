import SwiftUI

public struct WindowPickerView: View {
    @ObservedObject var appState: AppState
    
    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "display.and.arrow.down")
                .foregroundColor(.accentColor)
                .font(.title3)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Источник захвата:")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                
                Picker("", selection: $appState.selectedTarget) {
                    if appState.availableTargets.isEmpty {
                        Text("Поиск...").tag(nil as CaptureTarget?)
                    } else {
                        ForEach(appState.availableTargets) { target in
                            Text(target.displayName).tag(target as CaptureTarget?)
                        }
                    }
                }
                .labelsHidden()
                .frame(minWidth: 110, maxWidth: 300)
                .disabled(appState.isRunning)
            }
            
            Button {
                Task {
                    await appState.refreshTargets()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Обновить список источников")
            .disabled(appState.isRunning)
            
            Button {
                appState.startInteractiveRegionSelection()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "crop")
                    Text("Зона")
                        .font(.caption)
                }
            }
            .help("Выделить область субтитров прямо поверх экрана игры")
            
            Spacer(minLength: 4)
            
            // Floating Mini-Panel Overlay toggle
            Button {
                appState.toggleFloatingHUD()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: appState.isFloatingHUDVisible ? "pip.exit" : "pip.enter")
                    Text("Мини-окно")
                        .font(.caption.bold())
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundColor(appState.isFloatingHUDVisible ? .white : .primary)
                .background(appState.isFloatingHUDVisible ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Открыть плавающую мини-панель поверх PS Remote Play (работает даже поверх полного экрана, ⌘⇧F)")
            
            // Pin Main Window Always-on-Top
            Button {
                appState.toggleMainWindowPin()
            } label: {
                Image(systemName: appState.isMainWindowPinned ? "pin.fill" : "pin")
                    .font(.caption.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .foregroundColor(appState.isMainWindowPinned ? .orange : .secondary)
                    .background(appState.isMainWindowPinned ? Color.orange.opacity(0.18) : Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Закрепить главное окно поверх других окон (⌘⇧T)")
            
            // Hide Main Window to Menu Bar Tray
            Button {
                appState.hideMainWindowToTray()
            } label: {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .font(.caption.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .foregroundColor(.secondary)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Спрятать окно в верхнюю панель (трей) — озвучка продолжит работать в фоне (⌘⇧H)")
            
            // Status Pill
            HStack(spacing: 5) {
                Circle()
                    .fill(appState.isRunning ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(appState.statusMessage)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)
        }
        .padding(10)
        .background(Color(NSColor.windowBackgroundColor).opacity(0.8))
        .cornerRadius(10)
    }
}
