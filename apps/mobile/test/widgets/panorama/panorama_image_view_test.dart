import 'dart:ui' as ui;

import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/widgets/panorama/panorama_image_view.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TestImageProvider extends ImageProvider<_TestImageProvider> {
  const _TestImageProvider(this.id, this.image);

  final int id;
  final ui.Image image;

  @override
  Future<_TestImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_TestImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _TestImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _TestImageProvider && other.id == id && other.image == image;

  @override
  int get hashCode => Object.hash(id, image);
}

Widget _wrap(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('2:1 image opens in flat view by default', (tester) async {
    final image = (await tester.runAsync(
      () => createTestImage(width: 400, height: 200),
    ))!;
    addTearDown(image.dispose);

    await tester.pumpWidget(
      _wrap(
        PanoramaImageView(
          image: _TestImageProvider(1, image),
          flatChild: const Text('flat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('flat'), findsOneWidget);
    expect(find.byKey(const ValueKey('panorama_viewport')), findsNothing);
    expect(
      find.byKey(const ValueKey('panorama_toggle_button')),
      findsOneWidget,
    );
  });

  testWidgets('tapping 360° button toggles panorama view on and off', (
    tester,
  ) async {
    final image = (await tester.runAsync(
      () => createTestImage(width: 400, height: 200),
    ))!;
    addTearDown(image.dispose);

    await tester.pumpWidget(
      _wrap(
        PanoramaImageView(
          image: _TestImageProvider(1, image),
          flatChild: const Text('flat'),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('panorama_toggle_button')));
    await tester.pump();

    expect(find.byKey(const ValueKey('panorama_viewport')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('panorama_camera_readout')),
      findsOneWidget,
    );
    expect(find.text('flat'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('panorama_toggle_button')));
    await tester.pump();

    expect(find.byKey(const ValueKey('panorama_viewport')), findsNothing);
    expect(find.text('flat'), findsOneWidget);
  });

  testWidgets('switching to another 2:1 image resets to flat view', (
    tester,
  ) async {
    final first = (await tester.runAsync(
      () => createTestImage(width: 400, height: 200),
    ))!;
    final second = (await tester.runAsync(
      () => createTestImage(width: 400, height: 200),
    ))!;
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(
      _wrap(
        PanoramaImageView(
          image: _TestImageProvider(1, first),
          flatChild: const Text('flat'),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('panorama_toggle_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('panorama_viewport')), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        PanoramaImageView(
          image: _TestImageProvider(2, second),
          flatChild: const Text('flat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('panorama_viewport')), findsNothing);
    expect(find.text('flat'), findsOneWidget);
  });
}
