import SwiftUI
import AppKit

@main
struct DiskLangApp: App {
    @State private var settings = AppSettings.shared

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
        WindowGroup(settings.t("DiskLang — macOS 硬盘分区管理器", "DiskLang — macOS Disk & Partition Manager")) {
            ContentView()
                .environment(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
                .frame(minWidth: 1020, minHeight: 680)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(settings.t("关于 DiskLang", "About DiskLang")) {
                    NSApplication.shared.orderFrontStandardAboutPanel(
                        options: [
                            .applicationName: "DiskLang",
                            .applicationVersion: "0.2.0",
                            .version: "2",
                            .credits: NSAttributedString(
                                string: settings.t(
                                    "macOS 硬盘分区管理、数据恢复、坏道诊断与磁盘基准测试工具\n开发者：AIYeon",
                                    "Native macOS Disk Partition Manager, Data Recovery, Diagnostics & Benchmark Utility\nDeveloper: AIYeon"
                                ),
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

            CommandMenu(settings.t("语言与外观", "Language & Appearance")) {
                Picker(settings.t("界面语言", "Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.label(isEnglish: settings.isEnglish)).tag(lang)
                    }
                }
                Divider()
                Picker(settings.t("外观主题", "Appearance"), selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.label(isEnglish: settings.isEnglish)).tag(mode)
                    }
                }
            }
        }
    }
}
