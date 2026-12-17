import KontextCore
import SwiftUI

struct SettingsView: View {
    let model: SettingsViewModel

    var body: some View {
        Form {
            actionsSection
            extensionSection
            generalSection
            updatesSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Actions

    private var actionsSection: some View {
        Section {
            ForEach(model.actions, id: \.id) { entry in
                actionRow(entry)
            }

            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(text("settings.templates.title", "Custom Templates"))
                Spacer(minLength: 8)
                Button(text("settings.templates.open", "Open Templates Folder")) {
                    model.openTemplatesFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 2)
        } header: {
            Text(text("settings.actions.section", "Finder Menu Actions"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(text(
                    "settings.actions.footer",
                    "Turn actions on or off and arrange them in the order you prefer. Changes apply in Finder immediately."
                ))
                if let message = model.configErrorMessage {
                    Text(message)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func actionRow(_ entry: ActionEntry) -> some View {
        let descriptor = KontextAction.descriptor(for: entry.id)
        let title = descriptor.map { text($0.localizationKey, fallbackTitle(for: entry.id)) }
            ?? fallbackTitle(for: entry.id)
        let isVSCodeRow = entry.id == .openInVSCode

        return HStack(spacing: 10) {
            Image(systemName: descriptor?.symbolName ?? "circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if isVSCodeRow {
                    vsCodeStatusBadge
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    model.moveActionUp(entry.id)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(!model.canMoveUp(entry.id))
                .help(text("settings.actions.moveUp", "Move Up"))
                .accessibilityLabel(Text(text("settings.actions.moveUp", "Move Up")))

                Button {
                    model.moveActionDown(entry.id)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(!model.canMoveDown(entry.id))
                .help(text("settings.actions.moveDown", "Move Down"))
                .accessibilityLabel(Text(text("settings.actions.moveDown", "Move Down")))
            }

            Toggle(isOn: Binding(
                get: { model.isEnabled(entry.id) },
                set: { model.setEnabled($0, for: entry.id) }
            )) {
                EmptyView()
            }
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel(Text(title))
        }
        .padding(.vertical, 2)
    }

    private var vsCodeStatusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.isVSCodeInstalled ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(model.isVSCodeInstalled
                ? text("settings.vscode.detected", "VS Code detected")
                : text("settings.vscode.notInstalled", "VS Code not installed"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Finder Extension

    private var extensionSection: some View {
        Section {
            HStack {
                Text(text("settings.extension.status", "Status"))
                Spacer()
                extensionStatusBadge
            }

            VStack(alignment: .leading, spacing: 8) {
                Button(text("settings.extension.reload", "Enable / Reload Extension")) {
                    model.reloadExtension()
                }
                .buttonStyle(.bordered)

                HStack(spacing: 8) {
                    Button(text("settings.extension.openSystemSettings", "Open System Settings")) {
                        model.openExtensionSettings()
                    }
                    .buttonStyle(.bordered)

                    Button(text("settings.extension.refresh", "Refresh Status")) {
                        model.refreshExtensionStatus()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let message = model.extensionErrorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(text("settings.extension.section", "Finder Extension"))
        } footer: {
            Text(text(
                "settings.extension.footer",
                "If Kontext items don't appear in Finder, enable the extension in System Settings under Login Items & Extensions."
            ))
        }
    }

    private var extensionStatusBadge: some View {
        Text(model.extensionStatusText)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(extensionStatusColor.opacity(0.16)))
            .foregroundStyle(extensionStatusColor)
    }

    private var extensionStatusColor: Color {
        switch model.extensionStatus {
        case .enabled:
            return .green
        case .disabled:
            return .orange
        case .notRegistered:
            return .red
        case .unknown:
            return .gray
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            )) {
                Text(text("settings.general.launchAtLogin", "Launch at Login"))
            }

            if let message = model.loginItemErrorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if model.loginItemRequiresApproval {
                HStack {
                    Text(text(
                        "settings.general.loginItemApproval",
                        "Approval is required in System Settings."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(text("settings.general.openLoginItems", "Open System Settings")) {
                        model.openLoginItemSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack {
                Text(text("settings.general.version", "Version"))
                Spacer()
                Text(model.installedVersion)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text(text("settings.general.section", "General"))
        }
    }

    // MARK: - Updates

    private var updatesSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(text("settings.updates.check", "Check for Updates")) {
                    model.checkForUpdates()
                }
                .buttonStyle(.bordered)
                .disabled(!model.canCheckForUpdates)

                Spacer(minLength: 8)

                if let message = model.updateStatusMessage {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(model.updateStatusIsError ? Color.red : Color.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text(text("settings.updates.section", "Updates"))
        }
    }

    // MARK: - Helpers

    private func text(_ key: String, _ fallback: String) -> String {
        KontextLocalization.localized(key, bundle: .main, value: fallback)
    }

    private func fallbackTitle(for id: ActionID) -> String {
        switch id {
        case .copyPath:
            return "Copy Path"
        case .openInVSCode:
            return "Open in VS Code"
        case .createFile:
            return "New File"
        }
    }
}
