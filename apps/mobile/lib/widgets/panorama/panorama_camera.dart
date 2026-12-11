import 'dart:math' as math;

/// Viewing direction for an equirectangular panorama.
///
/// Angles are in degrees and follow `ffmpeg -vf v360=e:flat`: yaw 0 / pitch 0
/// looks at the image centre, positive yaw turns right and positive pitch looks
/// up. [vFov] is the vertical field of view of the viewport; the horizontal one
/// depends on the viewport aspect ratio ([hFovFor]).
class PanoramaCamera {
  const PanoramaCamera({this.yaw = 0, this.pitch = 0, this.vFov = defaultVFov});

  static const defaultVFov = 90.0;
  static const minVFov = 20.0;
  static const maxVFov = 120.0;
  static const maxPitch = 90.0;

  final double yaw;
  final double pitch;
  final double vFov;

  /// Turns the camera as if the image were dragged by [dx], [dy] logical pixels
  /// in a viewport [viewportHeight] pixels tall.
  PanoramaCamera dragBy(double dx, double dy, double viewportHeight) {
    if (viewportHeight <= 0) return this;
    final degreesPerPixel = vFov / viewportHeight;
    return copyWith(
      yaw: yaw - dx * degreesPerPixel,
      pitch: pitch + dy * degreesPerPixel,
    );
  }

  /// Pinch zoom: a scale above 1 narrows the field of view.
  PanoramaCamera zoomFrom(double startVFov, double scale) {
    if (scale <= 0) return this;
    return copyWith(vFov: startVFov / scale);
  }

  PanoramaCamera copyWith({double? yaw, double? pitch, double? vFov}) {
    return PanoramaCamera(
      yaw: normalizeYaw(yaw ?? this.yaw),
      pitch: (pitch ?? this.pitch).clamp(-maxPitch, maxPitch).toDouble(),
      vFov: (vFov ?? this.vFov).clamp(minVFov, maxVFov).toDouble(),
    );
  }

  /// Horizontal field of view for a viewport of the given aspect ratio
  /// (width / height).
  double hFovFor(double aspectRatio) =>
      _degrees(2 * math.atan(_tanHalf(vFov) * aspectRatio));

  /// Wraps [degrees] into `(-180, 180]`.
  static double normalizeYaw(double degrees) {
    final wrapped = (degrees + 180) % 360;
    return wrapped == 0 ? 180 : wrapped - 180;
  }

  static double _tanHalf(double fovDegrees) =>
      math.tan(fovDegrees * math.pi / 360);

  static double _degrees(double radians) => radians * 180 / math.pi;

  @override
  bool operator ==(Object other) =>
      other is PanoramaCamera &&
      other.yaw == yaw &&
      other.pitch == pitch &&
      other.vFov == vFov;

  @override
  int get hashCode => Object.hash(yaw, pitch, vFov);
}

/// Whether an image of this size looks like a standard 2:1 equirectangular
/// panorama. Other ratios (e.g. 16:9 panoramas) are switched on manually.
bool looksLikeEquirectangular(int width, int height) {
  if (width <= 0 || height <= 0) return false;
  return (width / height - 2).abs() <= 0.02;
}
