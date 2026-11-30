import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var state: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab(state: state)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            ReplacementsSettingsTab(state: state)
                .tabItem {
                    Label("Replacements", systemImage: "text.badge.checkmark")
                }
        }
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow

    private var hasDisconnectedSelection: Bool {
        !state.inputDeviceUID.isEmpty
            && !state.availableInputDevices.contains(where: { $0.id == state.inputDeviceUID })
    }

    var body: some View {
        Form {
            Picker("Shortcut:", selection: $state.hotkeyPreset) {
                ForEach(HotkeyPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .frame(maxWidth: 340, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Double-tap for hands-free dictation", isOn: $state.doubleTapEnabled)
                Text("Hold \(state.hotkeyPreset.shortName) to talk, or double-tap to keep listening until you tap again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 6)

            LabeledContent("Microphone:") {
                HStack(spacing: 6) {
                    Picker("Microphone", selection: $state.inputDeviceUID) {
                        Text("System Default").tag("")
                        if !state.availableInputDevices.isEmpty {
                            Divider()
                            ForEach(state.availableInputDevices) { device in
                                Text(device.name).tag(device.id)
                            }
                        }
                        if hasDisconnectedSelection {
                            Divider()
                            Text("Disconnected Device").tag(state.inputDeviceUID)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)

                    Button {
                        state.refreshInputDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh audio input devices")
                }
            }

            Divider()
                .padding(.vertical, 6)

            Toggle("Open Bark at login", isOn: $state.openAtLogin)

            LabeledContent("Setup:") {
                Button("Open Setup Assistant…") {
                    openWindow(id: "setup")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
        .formStyle(.columns)
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(width: 480)
        .onAppear {
            state.refreshInputDevices()
        }
    }
}

// MARK: - Replacements

private struct ReplacementsSettingsTab: View {
    @Bindable var state: AppState
    @State private var selectedID: UUID?
    @FocusState private var focusedFindID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Replace misheard names, acronyms, or jargon after dictation. Saved as plain text in replacements.txt.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Text("Replace")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("")
                        .frame(width: 24)
                    Text("With")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.45))

                Divider()

                // Rows
                if state.replacements.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "text.badge.checkmark")
                            .font(.system(size: 24))
                            .foregroundStyle(.tertiary)
                        Text("No replacements yet")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Click + below to add a word or phrase.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array($state.replacements.enumerated()), id: \.element.id) { index, $rule in
                                let isSelected = selectedID == rule.id
                                HStack(spacing: 0) {
                                    TextField("e.g. fluid audio", text: $rule.find)
                                        .textFieldStyle(.plain)
                                        .focused($focusedFindID, equals: rule.id)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 24)

                                    TextField("e.g. FluidAudio", text: $rule.replace)
                                        .textFieldStyle(.plain)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(rowBackground(index: index, selected: isSelected))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedID = rule.id
                                }
                            }
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }

                Divider()

                // Footer toolbar
                HStack(spacing: 2) {
                    Button {
                        addRule()
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help("Add replacement")

                    Divider()
                        .frame(height: 14)
                        .padding(.horizontal, 2)

                    Button {
                        removeSelectedRule()
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedID == nil)
                    .help("Remove selected replacement")

                    Spacer()

                    Button("Open File…") {
                        ReplacementStore.ensureFileExists()
                        NSWorkspace.shared.open(ReplacementStore.fileURL)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 2)

                    Button("Reveal in Finder") {
                        ReplacementStore.ensureFileExists()
                        NSWorkspace.shared.activateFileViewerSelecting([ReplacementStore.fileURL])
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.35))
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(width: 480)
        .onAppear {
            state.reloadReplacements()
        }
        .onChange(of: state.replacements) {
            state.saveReplacements()
        }
    }

    private func rowBackground(index: Int, selected: Bool) -> Color {
        if selected { return Color.accentColor.opacity(0.16) }
        return index.isMultiple(of: 2) ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.03)
    }

    private func addRule() {
        let rule = ReplacementRule()
        state.replacements.append(rule)
        selectedID = rule.id
        focusedFindID = rule.id
    }

    private func removeSelectedRule() {
        guard let id = selectedID else { return }
        state.replacements.removeAll { $0.id == id }
        selectedID = state.replacements.last?.id
    }
}
