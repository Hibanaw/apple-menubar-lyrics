import AppKit
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case menuBar
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L("通用", "General")
        case .menuBar: return L("菜单栏", "Menu Bar")
        case .diagnostics: return L("诊断", "Diagnostics")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .menuBar: return "menubar.rectangle"
        case .diagnostics: return "stethoscope"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppUIState
    @State private var selectedTab: SettingsTab = .menuBar

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            ScrollView {
                Group {
                    switch selectedTab {
                    case .general:
                        GeneralSettingsPane(state: state)
                    case .menuBar:
                        MenuBarSettingsPane(state: state)
                    case .diagnostics:
                        DiagnosticsSettingsPane()
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 580, height: 500)
        .id(state.appLanguage)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 16, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 11, weight: selectedTab == tab ? .semibold : .regular))
                    }
                    .frame(width: 96, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selectedTab == tab ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(selectedTab == tab ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @ObservedObject var state: AppUIState

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Dev"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: L("语言 / Language", "Language")) {
                HStack {
                    Text(L("界面语言", "Interface Language"))
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { state.appLanguage },
                            set: { state.setAppLanguage($0) }
                        )
                    ) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 320)
                }
            }

            SettingsCard(title: L("导出歌词默认选项", "Lyrics Export Options")) {
                VStack(spacing: 12) {
                    SettingsToggleRow(
                        title: L("导出与拷贝时包含翻译", "Include Translation"),
                        isOn: Binding(
                            get: { state.exportIncludeTranslation },
                            set: { state.setExportIncludeTranslation($0) }
                        )
                    )

                    SettingsToggleRow(
                        title: L("导出与拷贝时包含发音", "Include Pronunciation"),
                        isOn: Binding(
                            get: { state.exportIncludeTransliteration },
                            set: { state.setExportIncludeTransliteration($0) }
                        )
                    )
                }
            }

            SettingsCard(title: L("关于", "About")) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Menubar Lyrics")
                        .font(.system(size: 13, weight: .semibold))
                    Text(L("版本 ", "Version ") + version)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Menu Bar

private struct MenuBarSettingsPane: View {
    @ObservedObject var state: AppUIState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: L("卡拉 OK 歌词颜色", "Karaoke Colors")) {
                VStack(spacing: 12) {
                    HStack {
                        ColorPicker(
                            L("高亮颜色", "Active Color"),
                            selection: Binding(
                                get: { state.menuBarActiveColor },
                                set: { state.setMenuBarActiveColor($0) }
                            ),
                            supportsOpacity: true
                        )
                        Spacer(minLength: 24)
                        ColorPicker(
                            L("未高亮颜色", "Inactive Color"),
                            selection: Binding(
                                get: { state.menuBarInactiveColor },
                                set: { state.setMenuBarInactiveColor($0) }
                            ),
                            supportsOpacity: true
                        )
                    }

                    HStack {
                        Text(L("默认颜色会随菜单栏深浅自动切换。", "Default colors follow the menu bar's light or dark look."))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("恢复默认颜色", "Reset Colors")) {
                            state.resetMenuBarColors()
                        }
                        .controlSize(.small)
                    }
                }
            }

            SettingsCard(title: L("逐字高亮", "Word Highlight")) {
                SettingsToggleRow(
                    title: L("无逐字数据时模拟逐字推进", "Simulate Word-by-Word Sweep"),
                    isOn: Binding(
                        get: { state.menuBarSimulateWordTiming },
                        set: { state.setMenuBarSimulateWordTiming($0) }
                    )
                )
            }
        }
    }
}

// MARK: - Diagnostics

private struct DiagnosticsSettingsPane: View {
    @State private var logText: String = DiagnosticLogger.shared.contents()
    @State private var filterText: String = ""
    @State private var copiedFeedback = false

    private var filteredLog: String {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return logText }
        return logText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.localizedCaseInsensitiveContains(query) }
            .joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: L("诊断日志", "Diagnostic Log")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField(L("搜索日志关键字…", "Filter logs…"), text: $filterText)
                            .textFieldStyle(.roundedBorder)
                        Button(L("刷新", "Refresh")) {
                            logText = DiagnosticLogger.shared.contents()
                        }
                        Button(copiedFeedback ? L("已复制", "Copied") : L("复制", "Copy")) {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(DiagnosticLogger.shared.contents(), forType: .string)
                            copiedFeedback = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedFeedback = false
                            }
                        }
                        Button(L("在访达中显示", "Reveal in Finder")) {
                            DiagnosticLogger.shared.prepareFile()
                            NSWorkspace.shared.activateFileViewerSelecting([DiagnosticLogger.shared.logFileURL])
                        }
                    }

                    ScrollView {
                        Text(filteredLog.isEmpty ? L("暂无日志", "No logs yet") : filteredLog)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 190)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.06))
                    )
                }
            }
        }
        .onAppear {
            logText = DiagnosticLogger.shared.contents()
        }
    }
}

// MARK: - Shared UI Components

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
            content
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
    }
}

private struct SettingsToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}
