import SwiftUI
import AppKit

final class SubVoiceAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    
    func applicationWillTerminate(_ notification: Notification) {
        // Always restore normal macOS lid-close sleep and remove virtual display on quit
        ClamshellManager.shared.deactivateSync()
    }
    
    /// Keep SubVoice alive in the macOS menu bar tray when the user closes the main window
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Task { @MainActor in
            self.appState?.isMainWindowVisible = false
        }
        return false
    }
    
    /// Clicking the Dock icon restores the main window cleanly
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            Task { @MainActor in
                self.appState?.showMainWindow()
            }
        }
        return true
    }
}

@main
struct SubVoiceApp: App {
    @NSApplicationDelegateAdaptor(SubVoiceAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()
    
    var body: some Scene {
        WindowGroup {
            MainView(appState: appState)
                .background(MainWindowConfigurator(appState: appState))
                .navigationTitle("SubVoice — Озвучка субтитров")
                .frame(minWidth: 480, minHeight: 380)
                .onAppear {
                    appDelegate.appState = appState
                    appState.isMainWindowVisible = true
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 780, height: 600)
        .windowResizability(.automatic)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Управление") {
                Button(appState.isRunning ? "Приостановить озвучку" : "Запустить озвучку") {
                    appState.toggleListening()
                }
                .keyboardShortcut(.space, modifiers: [])
                
                Button("Обновить список окон") {
                    Task {
                        await appState.refreshWindows()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
                
                Divider()
                
                Button(appState.isFloatingHUDVisible ? "Скрыть плавающую мини-панель" : "Показать плавающую мини-панель поверх игры") {
                    appState.toggleFloatingHUD()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                
                Button(appState.isMainWindowPinned ? "Открепить главное окно" : "Закрепить главное окно поверх всех") {
                    appState.toggleMainWindowPin()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                
                Button(appState.isMainWindowVisible ? "Спрятать окно в трей" : "Показать главное окно") {
                    if appState.isMainWindowVisible {
                        appState.hideMainWindowToTray()
                    } else {
                        appState.showMainWindow()
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                
                Button(appState.showMenuBarIcon ? "Скрыть значок в трее" : "Показать значок в трее") {
                    appState.settings.showMenuBarIcon.toggle()
                }
                
                Divider()
                
                Button("Очистить журнал") {
                    appState.clearLog()
                }
                .keyboardShortcut("k", modifiers: [.command])
            }
        }
        
        // Native macOS Menu Bar Tray Icon & Full Control Popover (toggleable in Settings)
        MenuBarExtra(isInserted: menuBarInsertedBinding) {
            MenuBarTrayView(appState: appState)
        } label: {
            Image(systemName: appState.isRunning ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
    
    /// Deduplicated, async-safe binding for MenuBarExtra(isInserted:).
    /// Prevents macOS MenuBarExtraController KVO callbacks from triggering an infinite SwiftUI update loop.
    private var menuBarInsertedBinding: Binding<Bool> {
        Binding(
            get: { appState.showMenuBarIcon },
            set: { newValue in
                guard appState.showMenuBarIcon != newValue else { return }
                DispatchQueue.main.async {
                    if appState.showMenuBarIcon != newValue {
                        appState.showMenuBarIcon = newValue
                    }
                    if appState.settings.showMenuBarIcon != newValue {
                        appState.settings.showMenuBarIcon = newValue
                    }
                }
            }
        )
    }
}
