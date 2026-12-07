import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/logo_style.dart';

/// The Sozoro mark (three double rings, "stepping stones") drawn in code so
/// it follows the theme. Geometry matches `scripts/app-icon/make_svg.py`.
class SozoroLogo extends StatelessWidget {
  const SozoroLogo({
    super.key,
    this.size = 28,
    this.style = LogoStyle.standard,
  });

  final double size;
  final LogoStyle style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final look = switch (style) {
      LogoStyle.standard =>
        dark ? SozoroLogoLook.glow : SozoroLogoLook.themeColor,
      LogoStyle.themeColor => SozoroLogoLook.themeColor,
      LogoStyle.mono => SozoroLogoLook.mono,
    };
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return Semantics(
      label: AppLocalizations.of(context).appTitle,
      image: true,
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(size),
          painter: SozoroLogoPainter(
            look: look,
            dark: dark,
            monoColor: theme.colorScheme.onSurface,
            devicePixelRatio: dpr,
          ),
        ),
      ),
    );
  }
}

/// The resolved drawing of the logo once the theme is known.
enum SozoroLogoLook { glow, themeColor, mono }

typedef _GlowLogoCacheKey = ({
  int widthHalfPx,
  int heightHalfPx,
  int dprCentis,
});

class _CachedGlowImage {
  _CachedGlowImage(this.image);

  final ui.Image image;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  void disposeOnce() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

class SozoroLogoPainter extends CustomPainter {
  const SozoroLogoPainter({
    required this.look,
    required this.dark,
    required this.monoColor,
    this.devicePixelRatio = 1.0,
  });

  final SozoroLogoLook look;
  final bool dark;
  final Color monoColor;
  final double devicePixelRatio;

  // Brand colors of the icon, and the darker pair that reads on a light
  // background (the light theme's Ember and Teal).
  static const _ember = Color(0xFFFF7A45);
  static const _green = Color(0xFF2EE496);
  static const _emberCore = Color(0xFFFFC4A0);
  static const _greenCore = Color(0xFFB0FFD8);
  static const _emberOnLight = Color(0xFFD4450A);
  static const _tealOnLight = Color(0xFF0D9488);

  // Geometry in the 1024 unit space of the icon source.
  static const _centers = [
    Offset(292, 738),
    Offset(512, 512),
    Offset(732, 286),
  ];
  static const _radii = [128.0, 84.0];
  static const _gradientFrom = Offset(384, 640);
  static const _gradientTo = Offset(640, 384);
  // The square that tightly holds the rings.
  static const _boxOrigin = 146.0;
  static const _boxSize = 732.0;

  // Extra padding around the cached glow image so the sigma=22 outer halo
  // never clips against the image bounds.
  static const _glowBleedFraction = 0.18;
  static const _maxGlowCacheEntries = 8;
  static const _maxCachedImageDimensionPx = 2048;

  static final LinkedHashMap<_GlowLogoCacheKey, _CachedGlowImage> _glowCache =
      LinkedHashMap<_GlowLogoCacheKey, _CachedGlowImage>();
  static int _glowRenderCount = 0;

  @visibleForTesting
  static int get glowCacheLength => _glowCache.length;

  @visibleForTesting
  static int get glowRenderCount => _glowRenderCount;

  @visibleForTesting
  static void clearGlowCache() {
    for (final entry in _glowCache.values) {
      entry.disposeOnce();
    }
    _glowCache.clear();
    _glowRenderCount = 0;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    if (look == SozoroLogoLook.glow) {
      if (_paintCachedGlow(canvas, size)) {
        return;
      }
      _paintGlowVector(canvas, size);
      return;
    }

    _withLogoTransform(canvas, size, () {
      switch (look) {
        case SozoroLogoLook.glow:
          break;
        case SozoroLogoLook.themeColor:
          _drawRings(
            canvas,
            dark ? _ember : _emberOnLight,
            dark ? _green : _tealOnLight,
            width: 30,
          );
        case SozoroLogoLook.mono:
          _drawRings(canvas, monoColor, monoColor, width: 30);
      }
    });
  }

  bool _paintCachedGlow(Canvas canvas, Size size) {
    final dpr = devicePixelRatio.clamp(1.0, 4.0);
    final bleed = size.shortestSide * _glowBleedFraction;
    final totalW = size.width + bleed * 2;
    final totalH = size.height + bleed * 2;
    final pixelW = (totalW * dpr).ceil();
    final pixelH = (totalH * dpr).ceil();
    if (pixelW <= 0 ||
        pixelH <= 0 ||
        pixelW > _maxCachedImageDimensionPx ||
        pixelH > _maxCachedImageDimensionPx) {
      return false;
    }

    final key = (
      widthHalfPx: (size.width * 2).round(),
      heightHalfPx: (size.height * 2).round(),
      dprCentis: (dpr * 100).round(),
    );
    var entry = _glowCache.remove(key);
    if (entry != null && entry.isDisposed) {
      entry = null;
    }
    if (entry == null) {
      final rendered = _renderGlowImage(
        size: size,
        bleed: bleed,
        dpr: dpr,
        pixelW: pixelW,
        pixelH: pixelH,
      );
      if (rendered == null) return false;
      entry = _CachedGlowImage(rendered);
      _glowRenderCount++;
      while (_glowCache.length >= _maxGlowCacheEntries) {
        final oldestKey = _glowCache.keys.first;
        final evicted = _glowCache.remove(oldestKey);
        if (evicted != null) {
          _disposeEvictedImage(evicted);
        }
      }
    }
    _glowCache[key] = entry;

    final image = entry.image;
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    final dst = Rect.fromLTWH(
      -bleed,
      -bleed,
      image.width / dpr,
      image.height / dpr,
    );
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
    return true;
  }

  static void _disposeEvictedImage(_CachedGlowImage entry) {
    SchedulerBinding? binding;
    try {
      binding = SchedulerBinding.instance;
    } on Object {
      binding = null;
    }
    if (binding == null) {
      entry.disposeOnce();
      return;
    }
    // Defer disposal until after the current frame finishes submitting so no
    // in-flight DisplayList references a disposed handle.
    binding.addPostFrameCallback((_) {
      entry.disposeOnce();
    });
  }

  ui.Image? _renderGlowImage({
    required Size size,
    required double bleed,
    required double dpr,
    required int pixelW,
    required int pixelH,
  }) {
    final recorder = ui.PictureRecorder();
    final recordCanvas = Canvas(recorder);
    recordCanvas.scale(dpr, dpr);
    recordCanvas.translate(bleed, bleed);
    _paintGlowVector(recordCanvas, size);
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(pixelW, pixelH);
    } on Object {
      return null;
    } finally {
      picture.dispose();
    }
  }

  void _paintGlowVector(Canvas canvas, Size size) {
    _withLogoTransform(canvas, size, () {
      _drawRings(canvas, _ember, _green, width: 44, opacity: 0.7, blur: 22);
      _drawRings(canvas, _ember, _green, width: 24, opacity: 0.95, blur: 6);
      _drawRings(canvas, _ember, _green, width: 18);
      _drawRings(canvas, _emberCore, _greenCore, width: 7);
    });
  }

  void _withLogoTransform(Canvas canvas, Size size, VoidCallback draw) {
    final scale = size.shortestSide / _boxSize;
    canvas.save();
    canvas.translate(
      (size.width - size.shortestSide) / 2,
      (size.height - size.shortestSide) / 2,
    );
    canvas.scale(scale);
    canvas.translate(-_boxOrigin, -_boxOrigin);
    draw();
    canvas.restore();
  }

  void _drawRings(
    Canvas canvas,
    Color first,
    Color last, {
    required double width,
    double opacity = 1,
    double blur = 0,
  }) {
    final a = first.withValues(alpha: first.a * opacity);
    final b = last.withValues(alpha: last.a * opacity);
    Paint paint() => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..isAntiAlias = true
      ..maskFilter = blur > 0 ? MaskFilter.blur(BlurStyle.normal, blur) : null;
    final paints = [
      paint()..color = a,
      paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: [a, b],
          stops: const [0.38, 0.62],
        ).createShader(Rect.fromPoints(_gradientFrom, _gradientTo)),
      paint()..color = b,
    ];
    for (var i = 0; i < _centers.length; i++) {
      for (final radius in _radii) {
        canvas.drawCircle(_centers[i], radius, paints[i]);
      }
    }
  }

  @override
  bool shouldRepaint(SozoroLogoPainter oldDelegate) =>
      oldDelegate.look != look ||
      oldDelegate.dark != dark ||
      oldDelegate.monoColor != monoColor ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}
