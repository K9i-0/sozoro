import 'dart:ui' as ui;

import 'package:shared_preferences/shared_preferences.dart';

import '../features/bots/bot_models.dart';
import '../features/bots/state/bot_cubit.dart';
import '../features/bots/state/bot_state.dart';
import '../services/mock_bridge_service.dart';

/// A local snapshot shared by the Home stories and Mugi's conversation.
class ScreenshotBotCubit extends BotCubit {
  ScreenshotBotCubit(
    MockBridgeService bridge,
    SharedPreferences prefs, {
    bool unread = false,
    bool hidden = false,
  }) : super(bridge, prefs, () => null) {
    if (hidden) {
      emit(const BotState(display: BotDisplay.hidden));
      return;
    }
    final thread = _checkoutThread(unread: unread);
    emit(
      BotState(
        display: BotDisplay.stories,
        supported: true,
        loaded: true,
        canCall: true,
        canUseClaudeWorkers: true,
        bots: [
          thread.bot,
          BotProfile({
            'id': 'release',
            'name': 'Release',
            'version': 1,
            'provider': 'codex',
            'busy': true,
            'icon': {'kind': 'image', 'revision': '1'},
          }),
          BotProfile({
            'id': 'ops',
            'name': 'Ops',
            'version': 1,
            'provider': 'antigravity',
            'icon': {'kind': 'image', 'revision': '1'},
          }),
        ],
        threads: {thread.bot.id: thread},
        projects: [
          for (final name in ['web-store', 'api-server'])
            BotProject({
              'id': name,
              'name': name,
              'roots': ['/Users/dev/projects/$name'],
            }),
        ],
      ),
    );
  }

  // BotChatScreen watches the thread on mount. It is already loaded.
  @override
  Future<void> load(String id) async {}

  final _avatars = <String, Future<BotArtwork>>{};
  @override
  Future<BotArtwork> artwork(BotProfile bot) =>
      _avatars.putIfAbsent(bot.id, () => _paintAvatar(bot.id));
}

BotThread _checkoutThread({required bool unread}) {
  // Local wall time matches the preview device's 9:41 status bar.
  int at(int minute) => DateTime(2026, 12, 8, 9, minute).millisecondsSinceEpoch;
  const root = '/Users/dev/projects/web-store';
  final worker = {
    'sessionId': 'b718f4ca',
    'name': 'Checkout QA',
    'provider': 'claude',
    'projectId': 'web-store',
    'projectName': 'web-store',
    'checkedAt': at(41),
    'status': 'idle',
    'owned': true,
  };
  return BotThread({
    'bot': {
      'id': 'mugi',
      'name': 'Mugi',
      'version': 1,
      'provider': 'codex',
      'icon': {'kind': 'image', 'revision': '1'},
      'projectIds': ['web-store', 'api-server'],
      if (unread) 'unread': 'qa-report',
    },
    'messages': [
      {
        'id': 'question',
        'role': 'user',
        'at': at(36),
        'text': 'How is checkout v2 looking? Run regression tests in a worktree too.',
      },
      {
        'id': 'qa-report',
        'role': 'reply',
        'operationId': 'checkout-qa',
        'at': at(41),
        'text':
            '**Checkout** is ready. The **API** still needs a retry limit. '
            'I asked Claude to test the release. **All 48 tests passed.**',
      },
    ],
    'operations': [
      {
        'id': 'checkout-qa',
        'status': 'reply',
        'target': worker,
        'createdAt': at(37),
        'updatedAt': at(41),
        'roots': [root],
        'worktreePath': '$root-worktrees/checkout-qa',
        'action': {
          'kind': 'start',
          'provider': 'claude',
          'projectId': 'web-store',
          'workerName': worker['name'],
          'useWorktree': true,
          'prompt': 'Test saved cards and payment retries.',
        },
        'reply': 'All 48 checkout tests passed. No duplicate charges on retry.',
        'reportId': 'qa-report',
      },
    ],
  });
}

// Original pixel portraits on a 20×20 grid. Each one becomes a local PNG
// consumed by the same BotAvatar that displays an uploaded icon.
const _portraits = {
  'mugi': (
    0xFFFFD58C,
    [
      '...##..........##...',
      '...#o##......##o#...',
      '...#opo######opo#...',
      '...#oppoorrroppo#...',
      '...#ooororororoo#...',
      '..#oooooooooooooo#..',
      '..#ooroooooooooro#..',
      '..#ooo##owwo##ooo#..',
      '..#roo##wwww##oor#..',
      '..#oppwww##wwwppo#..',
      '...#www##ww##www#...',
      '....##wwwwwwww##....',
      '......########......',
      '.....#ottwwttoo#....',
      '....#ooooyywoooo#...',
      '....#ooowwwwwwoo#...',
    ],
  ),
  'release': (
    0xFF96E8D3,
    [
      '........####........',
      '........#oo#........',
      '........####........',
      '.........##.........',
      '....############....',
      '...#wwwwwwwwwwww#...',
      '..#ww##########ww#..',
      '.##w############w##.',
      '.#bw###tt##tt###wb#.',
      '.#bw###tt##tt###wb#.',
      '.##w############w##.',
      '..#ww##########ww#..',
      '...#wwwwwwwwwwww#...',
      '....############....',
      '......#wwttww#......',
      '.....#wwwttwww#.....',
    ],
  ),
  'ops': (
    0xFFB2C6FF,
    [
      '....................',
      '...##..........##...',
      '...#b##########b#...',
      '...#bbbbbbbbbbbb#...',
      '..#bbwwwwwbwwwwbb#..',
      '..#bwwwwwwwwwwwwb#..',
      '..#bw####ww####wb#..',
      '..#bw#w##ww#w##wb#..',
      '..#bw####ww####wb#..',
      '..#bwwwwwoowwwwwb#..',
      '...#bbbbboobbbbb#...',
      '...#bbwwwwwwwwbb#...',
      '...#bbwwbwwbwwbb#...',
      '...#bbwwwwwwwwbb#...',
      '...##bwwbwwbwwb##...',
      '.....#wwwwwwww#.....',
    ],
  ),
};

Future<BotArtwork> _paintAvatar(String id) async {
  const colors = {
    '#': 0xFF252138,
    'w': 0xFFFFF9EB,
    'o': 0xFFFFA043,
    'r': 0xFFB9552D,
    'p': 0xFFFF8581,
    'y': 0xFFFFDB54,
    't': 0xFF27CEBC,
    'b': 0xFF546EBB,
  };
  final (background, rows) = _portraits[id]!;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..scale(10);
  canvas.drawColor(ui.Color(background), ui.BlendMode.src);
  final paint = ui.Paint()..isAntiAlias = false;
  for (var y = 0; y < rows.length; y++) {
    for (var x = 0; x < rows[y].length; x++) {
      final color = colors[rows[y][x]];
      if (color == null) continue;
      canvas.drawRect(
        ui.Rect.fromLTWH(x.toDouble(), y + 3.0, 1, 1),
        paint..color = ui.Color(color),
      );
    }
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(200, 200);
  picture.dispose();
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return BotArtwork(png!.buffer.asUint8List(), animated: false);
}
