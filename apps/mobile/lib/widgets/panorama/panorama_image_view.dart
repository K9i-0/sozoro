import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../zoomable_image_viewer.dart';
import 'panorama_camera.dart';

/// Image preview that can switch between the regular zoomable view and a
/// 360° look-around view of an equirectangular panorama.
///
/// 2:1 images open in panorama mode automatically; any other ratio (e.g. the
/// 16:9 panoramas some image models produce) can be switched on with the 360°
/// button. [flatChild] is the regular image widget, shown in flat mode and
/// while the image is still loading.
class PanoramaImageView extends StatefulWidget {
  const PanoramaImageView({
    super.key,
    required this.image,
    required this.flatChild,
    this.onTap,
    this.onSwipePrevious,
    this.onSwipeNext,
    this.toggleAlignment = Alignment.topLeft,
  });

  final ImageProvider image;
  final Widget flatChild;
  final VoidCallback? onTap;
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;
  final AlignmentGeometry toggleAlignment;

  /// Largest texture edge we hand to the shader; larger images are decoded
  /// smaller so they fit GPU texture limits on every platform.
  static const maxTextureSize = 8192;

  @override
  State<PanoramaImageView> createState() => _PanoramaImageViewState();
}

class _PanoramaImageViewState extends State<PanoramaImageView> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageInfo? _info;
  bool? _override;
  PanoramaCamera _camera = const PanoramaCamera();

  bool get _autoPanorama {
    final image = _info?.image;
    return image != null && looksLikeEquirectangular(image.width, image.height);
  }

  bool get _panorama => _override ?? _autoPanorama;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve(widget.image);
  }

  @override
  void didUpdateWidget(PanoramaImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) {
      _override = null;
      _camera = const PanoramaCamera();
      _resolve(widget.image);
    }
  }

  void _resolve(ImageProvider provider) {
    final stream = provider.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stopListening();
    final listener = ImageStreamListener(
      (info, _) => _handleImage(info, provider),
      onError: (_, _) {},
    );
    _stream = stream..addListener(listener);
    _listener = listener;
  }

  void _handleImage(ImageInfo info, ImageProvider provider) {
    final image = info.image;
    const maxSize = PanoramaImageView.maxTextureSize;
    if ((image.width > maxSize || image.height > maxSize) &&
        provider is! ResizeImage) {
      info.dispose();
      _resolve(
        ResizeImage(
          provider,
          width: maxSize,
          height: maxSize,
          policy: ResizeImagePolicy.fit,
        ),
      );
      return;
    }
    if (!mounted) {
      info.dispose();
      return;
    }
    setState(() {
      _info?.dispose();
      _info = info;
    });
  }

  void _stopListening() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stopListening();
    _info?.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() => _override = !_panorama);
  }

  @override
  Widget build(BuildContext context) {
    final image = _info?.image;
    final showPanorama = _panorama && image != null;
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        fit: StackFit.expand,
        children: [
          if (showPanorama)
            _PanoramaViewport(
              key: const ValueKey('panorama_viewport'),
              image: image,
              camera: _camera,
              onCameraChanged: (camera) => setState(() => _camera = camera),
              onTap: widget.onTap,
            )
          else
            ZoomableImageViewer(
              onTap: widget.onTap,
              onSwipePrevious: widget.onSwipePrevious,
              onSwipeNext: widget.onSwipeNext,
              child: widget.flatChild,
            ),
          if (image != null)
            SafeArea(
              child: Align(
                alignment: widget.toggleAlignment,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _PanoramaToolbar(
                    enabled: showPanorama,
                    camera: _camera,
                    aspectRatio: constraints.maxHeight > 0
                        ? constraints.maxWidth / constraints.maxHeight
                        : 1,
                    onToggle: _toggle,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PanoramaToolbar extends StatelessWidget {
  const _PanoramaToolbar({
    required this.enabled,
    required this.camera,
    required this.aspectRatio,
    required this.onToggle,
  });

  final bool enabled;
  final PanoramaCamera camera;
  final double aspectRatio;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: enabled ? l10n.panoramaShowFlat : l10n.panoramaShow360,
            child: InkWell(
              key: const ValueKey('panorama_toggle_button'),
              borderRadius: BorderRadius.circular(18),
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Text(
                  '360°',
                  style: TextStyle(
                    color: enabled ? colorScheme.primary : Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ),
          if (enabled)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                formatPanoramaCamera(camera, aspectRatio),
                key: const ValueKey('panorama_camera_readout'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// `yaw 12° · pitch -3° · FOV 90°×58°` (horizontal × vertical).
String formatPanoramaCamera(PanoramaCamera camera, double aspectRatio) {
  String deg(double value) => '${value.round()}°';
  return 'yaw ${deg(camera.yaw)} · pitch ${deg(camera.pitch)} · '
      'FOV ${deg(camera.hFovFor(aspectRatio))}×${deg(camera.vFov)}';
}

class _PanoramaViewport extends StatefulWidget {
  const _PanoramaViewport({
    super.key,
    required this.image,
    required this.camera,
    required this.onCameraChanged,
    this.onTap,
  });

  final ui.Image image;
  final PanoramaCamera camera;
  final ValueChanged<PanoramaCamera> onCameraChanged;
  final VoidCallback? onTap;

  @override
  State<_PanoramaViewport> createState() => _PanoramaViewportState();
}

class _PanoramaViewportState extends State<_PanoramaViewport> {
  static Future<ui.FragmentProgram>? _program;

  ui.FragmentShader? _shader;
  double _startVFov = PanoramaCamera.defaultVFov;
  double _height = 1;

  @override
  void initState() {
    super.initState();
    unawaited(_loadShader());
  }

  Future<void> _loadShader() async {
    final program = await (_program ??= ui.FragmentProgram.fromAsset(
      'shaders/equirect_panorama.frag',
    ));
    if (!mounted) return;
    setState(() => _shader = program.fragmentShader());
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _startVFov = widget.camera.vFov;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    // A two-finger pinch only zooms: its focal point drifts while pinching,
    // and turning the view with it makes the direction slip.
    final camera = details.pointerCount >= 2
        ? widget.camera.zoomFrom(_startVFov, details.scale)
        : widget.camera
              .dragBy(
                details.focalPointDelta.dx,
                details.focalPointDelta.dy,
                _height,
              )
              .zoomFrom(_startVFov, details.scale);
    widget.onCameraChanged(camera);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        widget.onCameraChanged(
          widget.camera.copyWith(
            vFov: widget.camera.vFov + event.scrollDelta.dy * 0.05,
          ),
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    return LayoutBuilder(
      builder: (context, constraints) {
        _height = constraints.maxHeight;
        return Listener(
          onPointerSignal: _handlePointerSignal,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onDoubleTap: () => widget.onCameraChanged(const PanoramaCamera()),
            onScaleStart: _handleScaleStart,
            onScaleUpdate: _handleScaleUpdate,
            child: ColoredBox(
              color: Colors.black,
              child: shader == null
                  ? const SizedBox.expand()
                  : CustomPaint(
                      size: Size.infinite,
                      painter: _PanoramaPainter(
                        shader: shader,
                        image: widget.image,
                        camera: widget.camera,
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _PanoramaPainter extends CustomPainter {
  _PanoramaPainter({
    required this.shader,
    required this.image,
    required this.camera,
  });

  final ui.FragmentShader shader;
  final ui.Image image;
  final PanoramaCamera camera;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, camera.yaw * _radiansPerDegree)
      ..setFloat(3, camera.pitch * _radiansPerDegree)
      ..setFloat(4, _tanHalf(camera.vFov))
      ..setFloat(5, image.width.toDouble())
      ..setFloat(6, image.height.toDouble())
      ..setImageSampler(0, image);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  static const _radiansPerDegree = math.pi / 180;

  static double _tanHalf(double degrees) =>
      math.tan(degrees * _radiansPerDegree / 2);

  @override
  bool shouldRepaint(_PanoramaPainter oldDelegate) =>
      oldDelegate.camera != camera ||
      oldDelegate.image != image ||
      oldDelegate.shader != shader;
}
