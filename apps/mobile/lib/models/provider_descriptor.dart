/// Which screen hosts a chat, both on the navigation stack and in a pane.
enum ProviderSessionScreen { generic, codex }

/// What the Bridge can do with an optional CLI only from a later version on.
enum ProviderFeature {
  /// Work in directories outside the project.
  extraDirectories,

  /// Use the Bridge's own tools, such as the one that messages other sessions.
  sozoroTools,

  /// Write a commit message.
  commitMessages,

  /// Rename a session that is not running.
  renameStoredSessions,
}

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
  ),
  copilot(
    'copilot',
    'Copilot',
    requiredBridgeCapability: 'copilot_v1',
    supportsPermissionMode: true,
    resumeArgument: '--resume',
    optIn: true,
    featureCapabilities: {
      ProviderFeature.extraDirectories: 'copilot_folders_v1',
      ProviderFeature.sozoroTools: 'copilot_sozoro_tools_v1',
      ProviderFeature.commitMessages: 'copilot_commit_messages_v1',
      ProviderFeature.renameStoredSessions: 'copilot_rename_v1',
    },
    clearsNames: false,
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

  /// Off until the user turns it on in settings, where it is listed only
  /// while the connected Bridge detects the CLI. For experimental CLIs.
  final bool optIn;

  /// The capabilities a Bridge advertises for features it did not have when
  /// it started to support this CLI. A feature that is not listed needs none.
  final Map<ProviderFeature, String> featureCapabilities;

  /// Whether a session can lose its name again, not only get another one.
  final bool clearsNames;

  const Provider(
    this.value,
    this.label, {
    this.requiredBridgeCapability,
    this.sessionScreen = ProviderSessionScreen.generic,
    this.supportsPermissionMode = false,
    String? executable,
    this.resumeArgument,
    this.optIn = false,
    this.featureCapabilities = const {},
    this.clearsNames = true,
  }) : executable = executable ?? value;

  bool get isOptional => requiredBridgeCapability != null;

  String get cliLabel => executable == value ? label : '$label ($executable)';

  bool supportedBy(Set<String> capabilities) =>
      !isOptional || capabilities.contains(requiredBridgeCapability);

  bool supportsFeature(ProviderFeature feature, Set<String> capabilities) {
    final required = featureCapabilities[feature];
    return required == null || capabilities.contains(required);
  }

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
