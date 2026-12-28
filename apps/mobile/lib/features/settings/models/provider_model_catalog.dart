import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../widgets/claude_settings_panel.dart';
import '../../../widgets/codex_effort_slider.dart';

/// A single model choice displayed in the enabled-models selector.
class SelectableModelItem {
  final String id;
  final String label;
  final String? subtitle;

  const SelectableModelItem({
    required this.id,
    required this.label,
    this.subtitle,
  });
}

typedef ModelCatalogResult = ({
  List<SelectableModelItem>? items,
  bool requiresBridgeUpdate,
});

typedef PendingModelCatalog = ({
  Stream<ModelCatalogResult> results,
  void Function() request,
});

/// Adapts the Bridge's different model sources to the settings selector.
class ProviderModelCatalog {
  const ProviderModelCatalog(this._bridge);

  final BridgeService? _bridge;

  /// Resolve live catalogs on each read. A Bridge can replace its fallback
  /// lists with the account's models while the selector is open.
  List<SelectableModelItem> itemsFor(Provider provider) {
    final bridge = _bridge;
    if (provider == Provider.claude) {
      final options = bridge != null && bridge.claudeModelOptions.isNotEmpty
          ? bridge.claudeModelOptions
          : defaultClaudeModelOptions;
      return [
        for (final option in options)
          SelectableModelItem(
            id: option.value,
            label: option.label,
            subtitle: option.description,
          ),
      ];
    }
    if (provider == Provider.codex) {
      final models = bridge != null && bridge.codexModels.isNotEmpty
          ? bridge.codexModels
          : defaultCodexModels;
      return [
        for (final id in models)
          SelectableModelItem(id: id, label: codexModelDisplayName(id)),
      ];
    }
    if (provider.isOptional) {
      final cached = bridge?.providerCatalog(provider);
      if (cached != null) return _acpItems(cached);
    }
    return const [];
  }

  /// Subscribe before requesting an uncached catalog. A null list means a
  /// failed request and must not erase saved IDs.
  PendingModelCatalog? pendingFor(Provider provider) {
    final bridge = _bridge;
    if (provider.isOptional &&
        bridge != null &&
        bridge.providerCatalog(provider) == null &&
        bridge.supportsProviderCatalog(provider)) {
      return (
        results: bridge.providerCatalogResultsFor(provider).map((msg) {
          final catalog = msg.catalog;
          return (
            items: catalog == null ? null : _acpItems(catalog),
            requiresBridgeUpdate: msg.requiresBridgeUpdate,
          );
        }),
        request: () => bridge.requestProviderCatalog(provider),
      );
    }
    return null;
  }

  static List<SelectableModelItem> _acpItems(AcpSettings catalog) => [
    for (final option in catalog.selectableModels)
      SelectableModelItem(id: option.id, label: option.name),
  ];
}
