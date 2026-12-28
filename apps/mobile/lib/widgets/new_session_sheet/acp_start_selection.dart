import '../../models/messages.dart';
import '../../utils/model_filter.dart';
import '../acp_model_options_panel.dart';
import 'new_session_params.dart';

/// Local state of one optional provider tab, including choices made before
/// the Bridge returns its catalog. Each tab gets a separate instance.
class AcpStartSelection {
  AcpStartSelection(
    this.provider,
    this.enabledModels,
    NewSessionParams? saved,
  ) {
    if (saved?.provider == provider) {
      _chosenMode = saved!.permissionMode;
      _model = saved.acpModel;
      thoughtLevel = saved.acpThoughtLevel;
    }
  }

  final Provider provider;
  final Set<String> enabledModels;
  bool requiresBridgeUpdate = false;
  AcpSettings? _catalog;
  AcpSettings? get catalog => _catalog;

  PermissionMode? _chosenMode;
  String? _model;
  String? thoughtLevel;

  List<PermissionMode> get permissionModes {
    final modes = (_catalog ?? const AcpSettings()).permissionModesFor(
      provider,
    );
    final chosen = _chosenMode;
    // Preserve a saved Antigravity mode until the account answers.
    if (_catalog == null &&
        provider == Provider.antigravity &&
        chosen != null &&
        !modes.contains(chosen)) {
      return [...modes, chosen];
    }
    return modes;
  }

  PermissionMode get permissionMode {
    final modes = permissionModes;
    final chosen = _chosenMode;
    if (chosen != null && modes.contains(chosen)) return chosen;
    if (chosen == null &&
        provider == Provider.antigravity &&
        modes.contains(PermissionMode.auto)) {
      return PermissionMode.auto;
    }
    return PermissionMode.defaultMode;
  }

  void selectPermissionMode(PermissionMode mode) => _chosenMode = mode;

  List<AcpModelOption> get modelOptions => filterEnabledModels<AcpModelOption>(
    models: _catalog?.selectableModels ?? const [],
    enabledIds: enabledModels,
    idOf: (option) => option.id,
  );

  AcpModelOption? get modelOption {
    final options = modelOptions;
    final defaultId = _catalog?.baseModel ?? _catalog?.model;
    return options.where((option) => option.id == _model).firstOrNull ??
        options.where((option) => option.id == defaultId).firstOrNull ??
        options.firstOrNull;
  }

  String? get model => _catalog?.hasModels == true ? modelOption?.id : _model;

  String? get effectiveThoughtLevel {
    final option = modelOption;
    if (option == null) return thoughtLevel;
    return preferredAcpThoughtLevel(
      option.thoughtLevels,
      current: option.thoughtLevels.contains(thoughtLevel)
          ? thoughtLevel
          : _catalog?.thoughtLevel,
    );
  }

  void selectModel(AcpModelOption option) {
    _model = option.id;
    if (!option.thoughtLevels.contains(thoughtLevel)) thoughtLevel = null;
  }

  void applyCatalog(AcpSettings catalog) {
    requiresBridgeUpdate = false;
    _catalog = catalog;
    if (_chosenMode != null && !permissionModes.contains(_chosenMode)) {
      _chosenMode = PermissionMode.defaultMode;
    }
    if (catalog.hasModels &&
        !modelOptions.any((option) => option.id == _model)) {
      _model = null;
    }
  }
}
