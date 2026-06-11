import SwiftUI
import AppKit

@main
struct DeepSeekMenuMonitorApp: App {
    @StateObject private var appState = AppState()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(appState)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chart.pie.fill")
                Text(appState.menuBarTitle)
            }
        }
        .menuBarExtraStyle(.window)

        Window("DeepSeek Monitor 设置", id: "settings") {
            SettingsWindowView()
                .environmentObject(appState)
        }
        .defaultSize(width: 620, height: 560)

        Window("DeepSeek 登录浏览器", id: "login-browser") {
            DeepSeekLoginBrowserWindowView()
                .environmentObject(appState)
        }
        .defaultSize(width: 900, height: 700)
    }
}
