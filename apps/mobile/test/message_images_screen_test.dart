import 'dart:async';

import 'package:ccpocket/features/message_images/message_images_screen.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/widgets/zoomable_image_viewer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _ImageBridge extends BridgeService {
  final responses = StreamController<ServerMessage>.broadcast();
  @override
  Stream<ServerMessage> get messages => responses.stream;

  @override
  void send(ClientMessage message) {}

  @override
  void dispose() {
    responses.close();
    super.dispose();
  }
}

void main() {
  for (final count in [1, 2]) {
    testWidgets(
      'landscape attachment viewport respects insets ($count images)',
      (tester) async {
        final bridge = _ImageBridge();
        addTearDown(bridge.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(844, 390);
        tester.view.padding = const FakeViewPadding(
          left: 59,
          right: 59,
          bottom: 21,
        );
        tester.view.viewPadding = tester.view.padding;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MessageImagesScreen(
              bridge: bridge,
              httpBaseUrl: 'http://localhost',
              claudeSessionId: 'session',
              messageUuid: 'msg',
              imageCount: count,
            ),
          ),
        );
        bridge.responses.add(
          MessageImagesResultMessage(
            messageUuid: 'msg',
            images: List.generate(
              count,
              (i) => ImageRef(id: '$i', url: '/$i.png', mimeType: 'image/png'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        final viewport = count == 1
            ? find.byType(ZoomableImageViewer)
            : find.byType(ListView);
        expect(
          tester.getRect(viewport),
          const Rect.fromLTRB(59, kToolbarHeight, 785, 369),
        );
      },
    );
  }
}
