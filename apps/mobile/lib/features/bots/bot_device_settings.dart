import 'package:material_ui/material_ui.dart';

import '../settings/state/settings_cubit.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'state/bot_cubit.dart';

/// Only the original composer submission reaches this code. A transcript,
/// worker reply or server event can never grant permission to write settings.
enum BotDeviceCommand {
  dark,
  light,
  system,
  stories,
  tabs,
  hidden;

  static BotDeviceCommand? parse(String text) {
    final input = text.trim().toLowerCase().replaceFirst(
      RegExp(r'[。.!！]$'),
      '',
    );
    final ja = input.replaceAll(RegExp(r'[ 　]'), '');
    const request = r'(?:に(?:変更して|切り替えて|戻して|して|したい)|に設定して)(?:ください|ほしい|くれる)?$';
    final theme = RegExp(
      r'^(?:(?:この端末|アプリ|sozoro)(?:の|を))?(?:(?:テーマ|画面|表示|テーマ設定|外観)を)?'
      '(ダーク|ライト|システム(?:設定)?)(?:モード|テーマ)?$request',
    ).firstMatch(ja);
    final display = RegExp(
      r'^(?:この端末の)?(?:bot|ボット)(?:の表示(?:方法)?)?を(?:画面下の)?'
      '(ボトムタブ|タブ|ストーリー|非表示)(?:型|表示)?$request',
    ).firstMatch(ja);
    final enTheme = RegExp(
      r'^(?:please )?(?:set|switch|change|use) (?:(?:the |my )?(?:theme|appearance) )?(?:to )?(dark|light|system)(?: mode| theme)?$',
    ).firstMatch(input);
    final enDisplay = RegExp(
      r'^(?:please )?(?:set|switch|change|show) (?:the )?(?:bot display|bots) (?:to |as )?(stories|tabs|bottom tabs|hidden)$',
    ).firstMatch(input);
    final value =
        theme?.group(1) ??
        display?.group(1) ??
        enTheme?.group(1) ??
        enDisplay?.group(1);
    if (value == null) {
      return switch (input) {
        '切换到深色模式' || '다크 모드로 변경해줘' => dark,
        '切换到浅色模式' || '라이트 모드로 변경해줘' => light,
        'テーマをシステムに合わせて' || '跟随系统主题' || '시스템 테마로 변경해줘' => system,
        'botを隠して' || 'hide bots' || '隐藏bot' || 'bot 숨겨줘' => hidden,
        '将bot显示为标签页' || 'bot을 탭으로 표시해줘' => tabs,
        '将bot显示为故事' || 'bot을 스토리로 표시해줘' => stories,
        _ => null,
      };
    }
    return switch (value) {
      'ダーク' || 'dark' => dark,
      'ライト' || 'light' => light,
      'システム' || 'システム設定' || 'system' => system,
      'ボトムタブ' || 'タブ' || 'tabs' || 'bottom tabs' => tabs,
      'ストーリー' || 'stories' => stories,
      '非表示' || 'hidden' => hidden,
      _ => null,
    };
  }

  Future<void> apply(
    BotCubit bots,
    SettingsCubit settings,
    BotProfile bot,
  ) async {
    if (!bot.sozoroAssistant) throw const BotException('scope_changed');
    final live = (await bots.send('get', id: bot.id))['bot'];
    if (live?['sozoroAssistant'] != true || settings.isClosed) {
      throw const BotException('scope_changed');
    }
    switch (this) {
      case dark || light || system:
        settings.setThemeMode(ThemeMode.values.byName(name));
      case stories || tabs:
        bots.setDisplay(BotDisplay.values.byName(name));
      case hidden:
        // Hiding clears pending requests. Finish sending the chat first.
        break;
    }
  }
}
