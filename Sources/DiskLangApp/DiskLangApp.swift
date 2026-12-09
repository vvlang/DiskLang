import SwiftUI
import AppKit

@main
struct DiskLangApp: App {
    init() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-screenshots"), idx + 1 < args.count {
            NSApplication.shared.setActivationPolicy(.accessory)
            DemoScreenshotRenderer.renderAll(to: args[idx + 1])
            Foundation.exit(0)
        }
        // Ensure the app appears in the Dock and can receive focus when launched via `swift run`.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("DiskLang — macOS 硬盘分区管理器") {
            ContentView()
                .frame(minWidth: 1020, minHeight: 680)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 DiskLang") {
                    NSApplication.shared.orderFrontStandardAboutPanel(
                        options: [
                            .applicationName: "DiskLang",
                            .applicationVersion: "0.1.0",
                            .version: "1",
                            .credits: NSAttributedString(
                                string: "macOS 硬盘分区与底层磁盘管理工具\n开发者：AIYeon",
                                attributes: [
                                    .font: NSFont.systemFont(ofSize: 12),
                                    .foregroundColor: NSColor.secondaryLabelColor
                                ]
                            ),
                            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "Copyright © 2026 AIYeon. All rights reserved."
                        ]
                    )
                }
            }
        }
    }
}
