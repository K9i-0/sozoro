import 'package:ccpocket/features/file_peek/widgets/file_peek_model_preview.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() {
  fs.PerspectiveCamera camera(double yaw, double pitch) =>
      fs.PerspectiveCamera(position: glbPreviewOrbitDirection(yaw, pitch) * 5);

  test('the initial view faces the glTF front with +X on the right', () {
    final view = camera(-0.5, 0.3);
    expect(view.position.z, isPositive);
    expect(view.right.x, isPositive);
    expect(view.position.length, closeTo(5, 1e-5));
  });

  test('decreasing yaw moves the front of the model to the right', () {
    const size = fs.Size2D(400, 300);
    final front = vm.Vector3(0, 0, 1);
    final before = camera(0, 0).worldToScreen(front, size)!;
    final after = camera(-0.3, 0).worldToScreen(front, size)!;
    expect(before.x, closeTo(size.width / 2, 1e-5));
    expect(after.x, greaterThan(before.x));
  });
}
