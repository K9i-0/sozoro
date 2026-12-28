/// Which screen hosts a chat, both on the navigation stack and in a pane.
enum ProviderSessionScreen { generic, codex }

/// The provider ID is shared by the protocol, saved settings and session tabs.
/// Register an optional CLI here with the capability advertised on detection.
/// Built-in providers also work with Bridges that predate capabilities.
enum Provider {
  claude('claude', 'Claude', supportsPermissionMode: true),
  codex('codex', 'Codex', sessionScreen: ProviderSessionScreen.codex),
  antigravity(
    'antigravity',
    'Antigravity',
    requiredBridgeCapability: 'antigravity_v1',
    supportsPermissionMode: true,
    executable: 'agy',
    resumeArgument: '--conversation',
  );

  final String value;
  final String label;
  final String? requiredBridgeCapability;
  final ProviderSessionScreen sessionScreen;

  /// Whether the CLI accepts the shared set_permission_mode action. Codex
  /// uses its own permissions UI and commands.
  final bool supportsPermissionMode;

  /// Only needed if the installed command differs from the provider ID.
  final String executable;

  /// For CLIs resumed with one argument followed by a quoted session ID.
  final String? resumeArgument;

  const Provider(
    this.value,
    this.label, {
    this.requiredBridgeCapability,
    this.sessionScreen = ProviderSessionScreen.generic,
    this.supportsPermissionMode = false,
    String? executable,
    this.resumeArgument,
  }) : executable = executable ?? value;

  bool get isOptional => requiredBridgeCapability != null;

  String get cliLabel => executable == value ? label : '$label ($executable)';

  bool supportedBy(Set<String> capabilities) =>
      !isOptional || capabilities.contains(requiredBridgeCapability);

  /// Declaration order breaks ties for CLIs with no saved tab position.
  static final optional = List<Provider>.unmodifiable(
    values.where((provider) => provider.isOptional),
  );

  /// Look up a provider by its wire-format value.
  static Provider? fromValue(String? value) {
    for (final provider in values) {
      if (provider.value == value) return provider;
    }
    return null;
  }
}
