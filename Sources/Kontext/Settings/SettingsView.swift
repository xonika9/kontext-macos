import KontextCore
import SwiftUI

struct SettingsView: View {
    let model: SettingsViewModel
    var onQuit: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.section) {
                    if let message = model.ipcTokenErrorMessage {
                        ipcTokenWarningBanner(message: message)
                    }
                    actionsSection
                    extensionSection
                    generalSection
                }
                .popoverScrollContent()
                .padding(.top, PopoverLayout.contentTopInset)
                .padding(.bottom, AppSpacing.gutter)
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
                HeaderIconButton(
                    systemImage: "arrow.clockwise",
                    help: text("settings.extension.refresh", "Refresh Status"),
                    accessibilityLabel: text("settings.extension.refresh", "Refresh Status")
                ) {
                    model.refresh()
                }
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
                .font(AppFont.row)
                .foregroundStyle(AppTheme.danger)

                Text(message)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(text("settings.startup.retry", "Retry")) {
                model.retryIPCTokenPreparation()
            }
            .buttonStyle(AppButtonStyle(.secondary))
        }
        .settingsRowPadding()
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: AppRadius.card))
    }

    // MARK: - Finder Menu Actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(text("settings.actions.section", "Finder Menu Actions"))

            SettingsCard {
                ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        CardDivider()
                    }
                    actionRow(entry)
                }

                CardDivider()
                templatesRow
            }

            Text(text(
                "settings.actions.footer",
                "Turn actions on or off and arrange their order. Changes apply in Finder immediately."
            ))
            .font(AppFont.helper)
            .foregroundStyle(AppTheme.textFaint)
            .fixedSize(horizontal: false, vertical: true)

            if let message = model.configErrorMessage {
                errorText(message)
            }

            if let message = model.actionErrorMessage {
                errorText(message)
            }
        }
    }

    private func actionRow(_ entry: ActionEntry) -> some View {
        let descriptor = KontextAction.descriptor(for: entry.id)
        let title = model.actionTitle(for: entry.id)
        let isVSCodeRow = entry.id == .openInVSCode

        return HStack(spacing: 8) {
            Image(systemName: descriptor?.symbolName ?? "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)
                if isVSCodeRow {
                    vsCodeStatusBadge
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 2) {
                reorderButton(for: entry.id, direction: .up)
                reorderButton(for: entry.id, direction: .down)
            }

            Toggle(isOn: Binding(
                get: { model.isEnabled(entry.id) },
                set: { model.setEnabled($0, for: entry.id) }
            )) {
                EmptyView()
            }
            .appSwitch()
            .accessibilityLabel(Text(title))
        }
        .settingsRowPadding()
    }

    private func reorderButton(
        for id: ActionID,
        direction: SettingsViewModel.ReorderDirection
    ) -> some View {
        let isUp = direction == .up
        return Button {
            if isUp {
                model.moveActionUp(id)
            } else {
                model.moveActionDown(id)
            }
        } label: {
            Image(systemName: isUp ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietIconButtonStyle())
        .disabled(isUp ? !model.canMoveUp(id) : !model.canMoveDown(id))
        .help(isUp
            ? text("settings.actions.moveUp", "Move Up")
            : text("settings.actions.moveDown", "Move Down"))
        .accessibilityLabel(Text(model.reorderAccessibilityLabel(for: id, direction: direction)))
        .accessibilityValue(Text(model.actionPositionAccessibilityValue(for: id)))
    }

    private var vsCodeStatusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.isVSCodeInstalled ? AppTheme.accent : AppTheme.textFaint)
                .frame(width: 5, height: 5)
            Text(model.isVSCodeInstalled
                ? text("settings.vscode.detected", "VS Code detected")
                : text("settings.vscode.notInstalled", "VS Code not installed"))
                .font(AppFont.helper)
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
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)

                Spacer(minLength: 8)

                Button(text("settings.templates.open", "Open Folder")) {
                    model.openTemplatesFolder()
                }
                .buttonStyle(AppButtonStyle(.secondary))
            }

            if let message = model.templatesErrorMessage {
                errorText(message)
            }
        }
        .settingsRowPadding()
    }

    // MARK: - General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(text("settings.general.section", "System"))

            SettingsCard {
                loginItemRow
                CardDivider()
                updateRow
            }
        }
    }

    private var loginItemRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SettingsRowText(
                    title: text("settings.general.launchAtLogin", "Launch at Login"),
                    detail: loginItemDescription
                )

                Spacer(minLength: 6)

                Toggle(
                    text("settings.general.launchAtLogin", "Launch at Login"),
                    isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                .appSwitch()
                .disabled(model.loginItemStatus == .unavailable)
            }

            if model.loginItemRequiresApproval {
                linkButton(text("settings.general.openLoginItems", "Approve in System Settings")) {
                    model.openLoginItemSettings()
                }
            }

            if let message = model.loginItemErrorMessage {
                errorText(message)
            }
        }
        .settingsRowPadding()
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

    private var extensionSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(text("settings.extension.section", "Finder Extension"))

            SettingsCard {
                extensionRow
            }
        }
    }

    private var extensionRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                SettingsRowText(
                    title: model.extensionStatusText,
                    detail: extensionDetail,
                    titleColor: extensionTitleColor
                )

                Spacer(minLength: 6)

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
                .buttonStyle(AppButtonStyle(.secondary))
                .disabled(model.isReloadingExtension)
            }

            linkButton(text("settings.extension.openSystemSettings", "Open System Settings")) {
                model.openExtensionSettings()
            }

            if let message = model.extensionErrorMessage {
                errorText(message)
            }
        }
        .settingsRowPadding()
    }

    private var extensionDetail: String {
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

    private var updateRow: some View {
        HStack(spacing: 10) {
            SettingsRowText(title: updateTitle, detail: updateDetail, titleColor: updateTitleColor)

            Spacer(minLength: 6)

            Button(
                model.updates.state == .checking
                    ? text("settings.updates.checkingButton", "Checking…")
                    : text("settings.updates.checkNow", "Check for Updates")
            ) {
                model.checkForUpdates()
            }
            .buttonStyle(AppButtonStyle(.secondary))
            .disabled(!model.canCheckForUpdates)
        }
        .settingsRowPadding()
    }

    private var updateTitle: String {
        switch model.updates.state {
        case .preparing:
            text("settings.updates.preparingTitle", "Preparing updates…")
        case .idle:
            model.updates.isAvailable
                ? text("settings.updates.section", "Updates")
                : text("settings.updates.unavailableTitle", "Updates unavailable")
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
                "Checking becomes available once setup finishes."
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
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)

            Spacer()

            Button(text("menu.quit", "Quit")) {
                onQuit()
            }
            .buttonStyle(QuietQuitButtonStyle())
        }
        .padding(.leading, AppSpacing.gutter)
        .padding(.trailing, AppSpacing.gutter - 8)
        .frame(height: AppSpacing.footerHeight)
        .overlay(alignment: .top) {
            Hairline()
        }
    }

    // MARK: - Helpers

    private func errorText(_ message: String) -> some View {
        Text(message)
            .font(AppFont.helper)
            .foregroundStyle(AppTheme.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(AppLinkButtonStyle())
    }

    private func text(_ key: String, _ fallback: String) -> String {
        appLocalized(key, fallback: fallback)
    }
}
