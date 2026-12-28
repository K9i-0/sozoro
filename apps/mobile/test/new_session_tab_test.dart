import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/session_list/state/session_list_state.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_state.dart';
import 'package:ccpocket/models/new_session_tab.dart';
import 'package:ccpocket/models/provider_descriptor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, bool> get _hideOtherClis => {
  for (final provider in Provider.optional)
    if (provider != Provider.antigravity)
      'settings_show_${provider.value}_tab': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('multiple optional CLIs', () {
    const order = SessionTabOrder(
      defaults: ['codex', 'claude'],
      optional: ['antigravity', 'copilot', 'cursor'],
    );

    test(
      'keeps saved positions, deduplicates and appends in declaration order',
      () {
        const saved = ['cursor', 'claude', 'cursor', 'codex'];
        expect(order.resolve(saved, {'copilot', 'cursor', 'antigravity'}), [
          'cursor',
          'claude',
          'codex',
          'antigravity',
          'copilot',
        ]);
        expect(order.resolve(saved, {'copilot'}), [
          'claude',
          'codex',
          'copilot',
        ]);
        expect(order.resolve(saved, {'cursor'}), ['cursor', 'claude', 'codex']);
        expect(order.resolve([], {'cursor', 'copilot'}), [
          'codex',
          'claude',
          'copilot',
          'cursor',
        ]);
      },
    );

    test('falls back only when no enabled agent is available', () {
      const saved = ['copilot', 'antigravity'];
      expect(order.resolve(saved, {}), order.defaults);
      expect(order.resolve(saved, {'antigravity'}), ['antigravity']);
      expect(order.resolve(saved, {'cursor'}), ['cursor']);
      expect(order.resolve(saved, {'antigravity', 'copilot'}), saved);
      expect(order.resolve(['codex'], {'claude'}), ['codex']);
    });

    test('built-in toggles preserve all optional positions and never save an empty list', () {
      const saved = ['cursor', 'claude', 'copilot', 'codex'];
      final withoutClaude = order.withAgent(saved, 'claude', false);
      expect(withoutClaude, ['cursor', 'copilot', 'codex']);
      expect(order.withAgent(withoutClaude, 'codex', false), [
        'cursor',
        'copilot',
      ]);
      expect(order.withAgent(withoutClaude, 'copilot', false), withoutClaude);
      final onlyOptional = order.withAgent(['codex'], 'codex', false);
      expect(onlyOptional, isNotEmpty);
      expect(order.resolve(onlyOptional, {'cursor', 'copilot'}), [
        'copilot',
        'cursor',
      ]);
      expect(order.resolve(onlyOptional, {}), order.defaults);
    });
  });

  group('provider settings', () {
    test('every provider has a unique, round-trippable tab and filter ID', () {
      expect(selectableNewSessionTabs, unorderedEquals(Provider.values));
      expect(
        tabsFromJson(tabsToJson(selectableNewSessionTabs)),
        selectableNewSessionTabs,
      );
      expect(
        tabsFromJson('["codex","unknown","codex","claude"]'),
        defaultNewSessionTabs,
      );
      expect(tabsFromJson('["unknown"]'), isNull);
      for (final provider in Provider.values) {
        expect(Provider.fromValue(provider.value), provider);
        expect(ProviderFilter(provider).name, provider.value);
      }
      expect(ProviderFilter.all.name, 'all');
      expect(
        providerFiltersForEnabledTabs(
          selectableNewSessionTabs.reversed.toList(),
        ),
        [
          ProviderFilter.all,
          ...selectableNewSessionTabs.map(ProviderFilter.new),
        ],
      );
    });

    test(
      'saved switches and availability gate optional tabs independently',
      () {
        const state = SettingsState(newSessionTabs: [Provider.antigravity]);
        expect(state.enabledSessionTabs, [
          Provider.antigravity,
          ...Provider.optional.where((p) => p != Provider.antigravity),
        ]);
        expect(state.visibleSessionTabs({}), defaultNewSessionTabs);
        expect(state.visibleSessionTabs({Provider.antigravity}), [
          Provider.antigravity,
        ]);
        final hidden = state.copyWith(
          hiddenOptionalProviders: {Provider.antigravity},
        );
        expect(
          hidden.visibleSessionTabs({Provider.antigravity}),
          defaultNewSessionTabs,
        );
        expect(hidden.newSessionTabs, state.newSessionTabs);
      },
    );

    test(
      'reordering visible tabs retains a hidden CLI position on disk',
      () async {
        SharedPreferences.setMockInitialValues({
          ..._hideOtherClis,
          'settings_new_session_tabs': '["codex","antigravity","claude"]',
          'settings_show_antigravity_tab': false,
        });
        final prefs = await SharedPreferences.getInstance();
        final cubit = SettingsCubit(prefs);
        addTearDown(cubit.close);
        cubit.setNewSessionTabs([Provider.claude, Provider.codex]);
        expect(
          prefs.getString('settings_new_session_tabs'),
          '["claude","antigravity","codex"]',
        );
        expect(cubit.state.enabledSessionTabs, [
          Provider.claude,
          Provider.codex,
        ]);
        final restored = SettingsCubit(prefs);
        addTearDown(restored.close);
        restored.setAgentEnabled(Provider.antigravity, true);
        expect(restored.state.enabledSessionTabs, [
          Provider.claude,
          Provider.antigravity,
          Provider.codex,
        ]);
      },
    );

    test('uses legacy keys and sorted JSON without mixing providers', () async {
      SharedPreferences.setMockInitialValues({
        ..._hideOtherClis,
        'settings_new_session_tabs': '["antigravity","claude","codex"]',
        'settings_show_antigravity_tab': false,
        'settings_enabled_antigravity_models': '["gemini-3.8-flash"]',
        'settings_enabled_codex_models': '["gpt-x"]',
        'settings_enabled_claude_models': '["opus"]',
      });
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(prefs);
      addTearDown(cubit.close);
      expect(cubit.state.enabledSessionTabs, [Provider.claude, Provider.codex]);
      expect(cubit.state.enabledModelsForProvider(Provider.antigravity), {
        'gemini-3.8-flash',
      });
      cubit.setAgentEnabled(Provider.antigravity, true);
      expect(prefs.getBool('settings_show_antigravity_tab'), isTrue);
      cubit.setAgentEnabled(Provider.codex, false);
      expect(
        prefs.getString('settings_new_session_tabs'),
        '["antigravity","claude"]',
      );
      final models = {'model-z', 'model-a'};
      cubit.setEnabledModelsForProvider(Provider.antigravity, models);
      models.clear();
      expect(
        prefs.getString('settings_enabled_antigravity_models'),
        '["model-a","model-z"]',
      );
      expect(cubit.state.enabledModelsForProvider(Provider.antigravity), {
        'model-a',
        'model-z',
      });
      cubit.setEnabledModelsForProvider(Provider.claude, {});
      expect(prefs.containsKey('settings_enabled_claude_models'), isFalse);
      final restored = SettingsCubit(prefs);
      addTearDown(restored.close);
      expect(restored.state.enabledSessionTabs, [
        Provider.antigravity,
        Provider.claude,
      ]);
      expect(restored.state.enabledModelsByProvider, {
        Provider.antigravity: {'model-a', 'model-z'},
        Provider.codex: {'gpt-x'},
      });
      expect(
        () => restored.state.enabledModelsForProvider(Provider.codex).clear(),
        throwsUnsupportedError,
      );
    });
  });
}
