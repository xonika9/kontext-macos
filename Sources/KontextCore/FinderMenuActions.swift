public enum FinderMenuActions {
    /// Returns the actions to show in a Finder menu, in the order configured by the user.
    public static func visibleActions(
        config: KontextConfig,
        menuKind: MenuKind,
        isVSCodeAvailable: Bool,
        templates: [FileTemplate]
    ) -> [ActionDescriptor] {
        config.actions.compactMap { entry in
            guard entry.isEnabled,
                  let descriptor = KontextAction.descriptor(for: entry.id),
                  descriptor.supportedContexts.contains(menuKind) else {
                return nil
            }
            switch entry.id {
            case .copyPath:
                return descriptor
            case .openInVSCode:
                return isVSCodeAvailable ? descriptor : nil
            case .createFile:
                return templates.isEmpty ? nil : descriptor
            }
        }
    }
}
