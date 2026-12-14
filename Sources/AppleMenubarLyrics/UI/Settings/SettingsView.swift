import AppKit
import SwiftUI

/// All settings on one scrolling page: menu bar first, then general options and diagnostics.
struct SettingsView: View {
    @ObservedObject var state: AppUIState

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Dev"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MenuBarSettingsSection(state: state)
                languageCard
                DiagnosticsSettingsSection()
                aboutFooter
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 560, height: 640)
        .id(state.appLanguage)
    }

    private var languageCard: some View {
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
                .frame(width: 300)
            }
        }
    }

    private var aboutFooter: some View {
        Text("Apple Menubar Lyrics · " + L("版本 ", "Version ") + version)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Menu Bar

private struct MenuBarSettingsSection: View {
    @ObservedObject var state: AppUIState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: L("宽度", "Width")) {
                VStack(spacing: 12) {
                    SettingsToggleRow(
                        title: L("根据屏幕自动选择", "Automatic"),
                        isOn: Binding(
                            get: { state.menuBarAutoWidth },
                            set: { state.setMenuBarAutoWidth($0) }
                        )
                    )
                    HStack(spacing: 12) {
                        Slider(
                            value: Binding(
                                get: { state.menuBarWidth },
                                set: { state.setMenuBarWidth($0) }
                            ),
                            in: AppPreferences.menuBarLyricsWidthRange,
                            step: 10
                        )
                        Text("\(Int(state.menuBarWidth)) pt")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .disabled(state.menuBarAutoWidth)
                }
            }

            SettingsCard(title: L("换句", "Line Change")) {
                VStack(spacing: 12) {
                    HStack {
                        Text(L("效果", "Effect"))
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { state.menuBarTransition },
                                set: { state.setMenuBarTransition($0) }
                            )
                        ) {
                            ForEach(MenuBarLineTransition.allCases) { transition in
                                Text(transition.title).tag(transition)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 280)
                    }
                    HStack(spacing: 12) {
                        Text(L("提前", "Lead Time"))
                        Slider(
                            value: Binding(
                                get: { state.menuBarLeadTime },
                                set: { state.setMenuBarLeadTime($0) }
                            ),
                            in: AppPreferences.menuBarLyricsLeadTimeRange,
                            step: 0.05
                        )
                        Text(String(format: "%.2f s", state.menuBarLeadTime))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    Text(L(
                        "下一句会在开唱前这么多秒切换上来。",
                        "The next line appears this many seconds before it is sung."
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            SettingsCard(title: L("发音", "Pronunciation")) {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsToggleRow(
                        title: L("显示发音", "Show Pronunciation"),
                        isOn: Binding(
                            get: { state.menuBarShowPronunciation },
                            set: { state.setMenuBarShowPronunciation($0) }
                        )
                    )
                    HStack {
                        Text(L("位置", "Position"))
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { state.menuBarPronunciationPosition },
                                set: { state.setMenuBarPronunciationPosition($0) }
                            )
                        ) {
                            ForEach(PronunciationPosition.allCases) { position in
                                Text(position.title).tag(position)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    .disabled(!state.menuBarShowPronunciation)
                    SettingsToggleRow(
                        title: L("与歌词逐字对齐", "Align with Each Character"),
                        isOn: Binding(
                            get: { state.menuBarAlignPronunciation },
                            set: { state.setMenuBarAlignPronunciation($0) }
                        )
                    )
                    .disabled(!state.menuBarShowPronunciation)
                    Text(L(
                        "仅在歌曲提供发音（音译）时生效，菜单栏改为两行小字显示。逐字对齐时每个音节排在对应的字上（下），字距会随之拉开；不对齐时发音和歌词各自排版、各自滚动。翻译不会显示在菜单栏。",
                        "Only for songs that come with pronunciation; the menu bar then shows two smaller rows. When aligned, each syllable sits over (or under) its character, spreading the characters apart; otherwise the pronunciation and the lyric are laid out and scrolled on their own. Translations are not shown in the menu bar."
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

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
                VStack(spacing: 12) {
                    SettingsToggleRow(
                        title: L("唱到的字轻轻浮起", "Float Words as They Are Sung"),
                        isOn: Binding(
                            get: { state.menuBarWordFloat },
                            set: { state.setMenuBarWordFloat($0) }
                        )
                    )
                    SettingsToggleRow(
                        title: L("长音发光", "Glow on Held Notes"),
                        isOn: Binding(
                            get: { state.menuBarWordGlow },
                            set: { state.setMenuBarWordGlow($0) }
                        )
                    )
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
}

// MARK: - Diagnostics

private struct DiagnosticsSettingsSection: View {
    @State private var isExpanded = false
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
            SettingsCard(title: L("诊断", "Diagnostics")) {
                DisclosureGroup(L("诊断日志", "Diagnostic Log"), isExpanded: $isExpanded) {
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
                    .padding(.top, 8)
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
