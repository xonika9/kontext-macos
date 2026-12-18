import KontextCore
import SwiftUI

struct SettingsView: View {
    let model: SettingsViewModel
    var onQuit: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let message = model.ipcTokenErrorMessage {
                        ipcTokenWarningBanner(message: message)
                    }
                    actionsSection
                    loginItemRow
                    extensionPanel
                    updatePanel
                }
                .padding(.top, PopoverLayout.contentTopInset)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }

            footer
        }
        .frame(
            width: PopoverLayout.width,
            height: PopoverLayout.height,
            alignment: .top
        )
        .background(AppTheme.window)
    }

    // MARK: - Header

    private var header: some View {
        ScreenHeader(
            title: "Kontext",
            subtitle: text("popover.subtitle", "Finder context menu"),
            trailing: {
                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .help(text("settings.extension.refresh", "Refresh Status"))
                .accessibilityLabel(Text(text("settings.extension.refresh", "Refresh Status")))
            }
        )
    }

    // MARK: - Startup Warnings

    private func ipcTokenWarningBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text(
                    "settings.startup.ipcTokenErrorTitle",
                    "Some Finder actions are unavailable"
                ))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.danger)

                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(text("settings.startup.retry", "Retry")) {
                model.retryIPCTokenPreparation()
            }
            .buttonStyle(PopoverSecondaryButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 12)
    }

    // MARK: - Finder Menu Actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text("settings.actions.section", "Finder Menu Actions"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.textSoft)
                .padding(.bottom, 5)

            VStack(spacing: 0) {
                ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        cardDivider
                    }
                    actionRow(entry)
                }

                cardDivider
                templatesRow
            }
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))

            Text(text(
                "settings.actions.footer",
                "Turn actions on or off and arrange their order. Changes apply in Finder immediately."
            ))
            .font(.system(size: 10))
            .foregroundStyle(AppTheme.textFaint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 5)

            if let message = model.configErrorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }

            if let message = model.actionErrorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        .padding(.bottom, 12)
    }

    private func actionRow(_ entry: ActionEntry) -> some View {
        let descriptor = KontextAction.descriptor(for: entry.id)
        let title = model.actionTitle(for: entry.id)
        let positionValue = model.actionPositionAccessibilityValue(for: entry.id)
        let isVSCodeRow = entry.id == .openInVSCode

        return HStack(spacing: 8) {
            Image(systemName: descriptor?.symbolName ?? "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                if isVSCodeRow {
                    vsCodeStatusBadge
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 2) {
                Button {
                    model.moveActionUp(entry.id)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .disabled(!model.canMoveUp(entry.id))
                .help(text("settings.actions.moveUp", "Move Up"))
                .accessibilityLabel(Text(model.reorderAccessibilityLabel(for: entry.id, direction: .up)))
                .accessibilityValue(Text(positionValue))

                Button {
                    model.moveActionDown(entry.id)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .disabled(!model.canMoveDown(entry.id))
                .help(text("settings.actions.moveDown", "Move Down"))
                .accessibilityLabel(Text(model.reorderAccessibilityLabel(for: entry.id, direction: .down)))
                .accessibilityValue(Text(positionValue))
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
            .tint(AppTheme.accent)
            .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var vsCodeStatusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.isVSCodeInstalled ? AppTheme.accent : AppTheme.textFaint)
                .frame(width: 5, height: 5)
            Text(model.isVSCodeInstalled
                ? text("settings.vscode.detected", "VS Code detected")
                : text("settings.vscode.notInstalled", "VS Code not installed"))
                .font(.system(size: 10))
                .foregroundStyle(model.isVSCodeInstalled ? AppTheme.textSoft : AppTheme.textFaint)
        }
    }

    private var templatesRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .frame(width: 18)

                Text(text("settings.templates.title", "Custom Templates"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.text)

                Spacer(minLength: 8)

                Button(text("settings.templates.open", "Open Folder")) {
                    model.openTemplatesFolder()
                }
                .buttonStyle(PopoverSecondaryButtonStyle())
            }

            if let message = model.templatesErrorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(AppTheme.text.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, 10)
    }

    // MARK: - Launch at Login

    private var loginItemRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("settings.general.launchAtLogin", "Launch at Login"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.text)

                    Text(loginItemDescription)
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.textFaint)
                }

                Spacer()

                Toggle(
                    text("settings.general.launchAtLogin", "Launch at Login"),
                    isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(AppTheme.accent)
                .disabled(model.loginItemStatus == .unavailable)
            }
            .frame(minHeight: 42)

            if model.loginItemRequiresApproval {
                Button(text("settings.general.openLoginItems", "Approve in System Settings")) {
                    model.openLoginItemSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .pointerStyle(.link)
                .padding(.bottom, 6)
            }

            if let message = model.loginItemErrorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
        }
        .padding(.vertical, 2)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.text.opacity(0.08))
                .frame(height: 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.text.opacity(0.08))
                .frame(height: 1)
        }
        .padding(.bottom, 12)
    }

    private var loginItemDescription: String {
        switch model.loginItemStatus {
        case .disabled:
            text("settings.general.loginItem.disabled", "Launch at login is off")
        case .enabled:
            text("settings.general.loginItem.enabled", "Icon will appear in the menu bar")
        case .requiresApproval:
            text("settings.general.loginItem.requiresApproval", "macOS is waiting for approval")
        case .unavailable:
            text("settings.general.loginItem.unavailable", "Available after moving to Applications")
        }
    }

    // MARK: - Finder Extension

    private var extensionPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(extensionPanelTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(extensionTitleColor)

                    Text(extensionPanelDetail)
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button {
                    model.reloadExtension()
                } label: {
                    if model.isReloadingExtension {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(text("settings.extension.reloading", "Reloading…"))
                        }
                    } else {
                        Text(text("settings.extension.reload", "Reload"))
                    }
                }
                .buttonStyle(PopoverSecondaryButtonStyle())
                .disabled(model.isReloadingExtension)
            }

            Button(text("settings.extension.openSystemSettings", "Open System Settings")) {
                model.openExtensionSettings()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(AppTheme.accent)
            .pointerStyle(.link)

            if let message = model.extensionErrorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private var extensionPanelTitle: String {
        String(
            format: text("settings.extension.titleFormat", "Finder Extension: %@"),
            model.extensionStatusText.lowercased()
        )
    }

    private var extensionPanelDetail: String {
        if model.extensionStatus == .enabled {
            return text(
                "settings.extension.activeDetail",
                "Kontext actions are active in the Finder context menu."
            )
        }
        return text(
            "settings.extension.footer",
            "If Kontext items don't appear in Finder, enable the extension in System Settings under Login Items & Extensions."
        )
    }

    private var extensionTitleColor: Color {
        switch model.extensionStatus {
        case .enabled:
            AppTheme.accent
        case .notRegistered:
            AppTheme.danger
        case .disabled, .unknown:
            AppTheme.text
        }
    }

    // MARK: - Updates

    private var updatePanel: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(updateTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(updateTitleColor)

                Text(updateDetail)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button(
                model.updates.state == .checking
                    ? text("settings.updates.checkingButton", "Checking…")
                    : text("settings.updates.check", "Check")
            ) {
                model.checkForUpdates()
            }
            .buttonStyle(PopoverSecondaryButtonStyle())
            .disabled(!model.canCheckForUpdates)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(minHeight: 48)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 10)
    }

    private var updateTitle: String {
        switch model.updates.state {
        case .preparing:
            text("settings.updates.preparingTitle", "Preparing updates…")
        case .idle:
            model.updates.isAvailable
                ? text("settings.updates.section", "Updates")
                : text("settings.updates.unavailableTitle", "Updates Unavailable")
        case .checking, .upToDate, .available:
            model.updateStatusMessage ?? ""
        case .failed:
            text("settings.updates.failedTitle", "Couldn't check for updates")
        }
    }

    private var updateTitleColor: Color {
        switch model.updates.state {
        case .available, .upToDate:
            AppTheme.accent
        case .failed:
            AppTheme.danger
        case .preparing, .idle, .checking:
            AppTheme.text
        }
    }

    private var updateDetail: String {
        if model.updates.state == .preparing {
            return text(
                "settings.updates.preparingDetail",
                "Checking will become available once ready."
            )
        }
        if case let .failed(message) = model.updates.state {
            return message
        }
        if !model.updates.isAvailable {
            return text("update.error.unavailable", "Updates aren't available in this build.")
        }
        if case .available = model.updates.state {
            return text(
                "settings.updates.availableDetail",
                "Confirm installation in the update window."
            )
        }
        return model.updates.installedVersionDescription
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(AppMetadata.menuHeader)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)

            Spacer()

            Button(text("menu.quit", "Quit")) {
                onQuit()
            }
            .buttonStyle(QuietQuitButtonStyle())
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.text.opacity(0.08))
                .frame(height: 1)
        }
    }

    // MARK: - Helpers

    private func text(_ key: String, _ fallback: String) -> String {
        appLocalized(key, fallback: fallback)
    }
}
