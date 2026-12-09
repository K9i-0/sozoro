import 'package:ccpocket/widgets/workspace_pane_chrome.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const windowChromeChannel = MethodChannel('ccpocket/window_chrome');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChromeChannel, null);
  });

  test('macOS single-pane chrome adds top inset without adaptive inset', () {
    final chrome = resolveWorkspacePaneChrome(
      platform: TargetPlatform.macOS,
      isAdaptiveWorkspace: false,
      isLeftPaneVisible: true,
      slot: WorkspacePaneSlot.center,
    );

    expect(chrome.useMacOSAdaptiveChrome, isFalse);
    expect(chrome.ownsWindowControls, isFalse);
    expect(chrome.topInset, kWorkspaceMacOSSinglePaneTopInset);
    expect(chrome.leadingInset, 0);
  });

  test('macOS fullscreen removes traffic-light top and leading insets', () {
    final singlePane = resolveWorkspacePaneChrome(
      platform: TargetPlatform.macOS,
      isAdaptiveWorkspace: false,
      isLeftPaneVisible: true,
      slot: WorkspacePaneSlot.center,
      isFullScreen: true,
    );
    final adaptiveLeft = resolveWorkspacePaneChrome(
      platform: TargetPlatform.macOS,
      isAdaptiveWorkspace: true,
      isLeftPaneVisible: true,
      slot: WorkspacePaneSlot.left,
      isFullScreen: true,
    );
    final adaptiveCenter = resolveWorkspacePaneChrome(
      platform: TargetPlatform.macOS,
      isAdaptiveWorkspace: true,
      isLeftPaneVisible: false,
      slot: WorkspacePaneSlot.center,
      isFullScreen: true,
    );

    expect(singlePane.topInset, 0);
    expect(adaptiveLeft.ownsWindowControls, isFalse);
    expect(adaptiveLeft.leadingInset, 0);
    expect(adaptiveCenter.ownsWindowControls, isFalse);
    expect(adaptiveCenter.leadingInset, 0);
  });

  test(
    'adaptive macOS center pane owns controls only when left pane hidden',
    () {
      final withLeftPane = resolveWorkspacePaneChrome(
        platform: TargetPlatform.macOS,
        isAdaptiveWorkspace: true,
        isLeftPaneVisible: true,
        slot: WorkspacePaneSlot.center,
      );
      final withoutLeftPane = resolveWorkspacePaneChrome(
        platform: TargetPlatform.macOS,
        isAdaptiveWorkspace: true,
        isLeftPaneVisible: false,
        slot: WorkspacePaneSlot.center,
      );

      expect(withLeftPane.leadingInset, 0);
      expect(withoutLeftPane.leadingInset, kWorkspaceMacOSLeadingInset);
    },
  );

  testWidgets('standalone chrome uses macOS top inset from theme', (
    tester,
  ) async {
    late WorkspacePaneChrome chrome;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Builder(
          builder: (context) {
            chrome = resolveStandalonePaneChrome(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(chrome.topInset, kWorkspaceMacOSSinglePaneTopInset);
    expect(chrome.toolbarHeight, kToolbarHeight);
    expect(chrome.leadingInset, 0);
  });

  testWidgets('MacOSWindowChromeHost reacts to native fullscreen updates', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChromeChannel, (call) async {
          if (call.method == 'getWindowChromeState') {
            return <String, dynamic>{'isFullScreen': false};
          }
          return null;
        });

    late WorkspacePaneChrome chrome;
    await tester.pumpWidget(
      MacOSWindowChromeHost(
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.macOS),
          home: Builder(
            builder: (context) {
              chrome = resolveStandalonePaneChrome(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(chrome.topInset, kWorkspaceMacOSSinglePaneTopInset);

    Future<void> pushFullScreen(bool value) async {
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall('windowChromeStateChanged', {'isFullScreen': value}),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage('ccpocket/window_chrome', data, (_) {});
      await tester.pump();
    }

    await pushFullScreen(true);
    expect(chrome.topInset, 0);

    await pushFullScreen(false);
    expect(chrome.topInset, kWorkspaceMacOSSinglePaneTopInset);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('standalone chrome keeps default height off macOS', (
    tester,
  ) async {
    late WorkspacePaneChrome chrome;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Builder(
          builder: (context) {
            chrome = resolveStandalonePaneChrome(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(chrome.topInset, 0);
    expect(chrome.toolbarHeight, kToolbarHeight);
    expect(chrome.leadingInset, 0);
  });
}
