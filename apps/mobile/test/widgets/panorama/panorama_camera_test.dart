import 'package:ccpocket/widgets/panorama/panorama_camera.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PanoramaCamera', () {
    test('wraps yaw into (-180, 180]', () {
      expect(PanoramaCamera.normalizeYaw(0), 0);
      expect(PanoramaCamera.normalizeYaw(190), -170);
      expect(PanoramaCamera.normalizeYaw(-190), 170);
      expect(PanoramaCamera.normalizeYaw(-180), 180);
      expect(PanoramaCamera.normalizeYaw(540), 180);
    });

    test('dragging right turns the view left, dragging down looks up', () {
      const camera = PanoramaCamera(vFov: 90);
      final dragged = camera.dragBy(100, 50, 900);
      expect(dragged.yaw, closeTo(-10, 1e-9));
      expect(dragged.pitch, closeTo(5, 1e-9));
    });

    test('clamps pitch and field of view', () {
      const camera = PanoramaCamera();
      expect(camera.copyWith(pitch: 120).pitch, PanoramaCamera.maxPitch);
      expect(camera.copyWith(pitch: -120).pitch, -PanoramaCamera.maxPitch);
      expect(camera.zoomFrom(90, 100).vFov, PanoramaCamera.minVFov);
      expect(camera.zoomFrom(90, 0.1).vFov, PanoramaCamera.maxVFov);
      expect(camera.zoomFrom(90, 2).vFov, 45);
    });

    test('horizontal FOV follows the viewport aspect ratio', () {
      const camera = PanoramaCamera(vFov: 90);
      expect(camera.hFovFor(1), closeTo(90, 1e-9));
      expect(camera.hFovFor(9 / 16), lessThan(90));
      expect(camera.hFovFor(16 / 9), greaterThan(90));
    });
  });

  test('only 2:1 images are detected as equirectangular', () {
    expect(looksLikeEquirectangular(4096, 2048), isTrue);
    expect(looksLikeEquirectangular(4000, 1990), isTrue);
    expect(looksLikeEquirectangular(5440, 3060), isFalse);
    expect(looksLikeEquirectangular(0, 0), isFalse);
  });
}
