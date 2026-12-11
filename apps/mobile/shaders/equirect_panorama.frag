#version 460 core

// Renders a perspective view of an equirectangular (360x180 degree) image.
//
// The whole image is treated as 360 degrees of longitude and 180 degrees of
// latitude regardless of its aspect ratio, which matches how
// `ffmpeg -vf v360=e:flat` interprets its input. Yaw 0 / pitch 0 looks at the
// image centre; positive yaw turns right and positive pitch looks up.
//
// Filtering is done manually (4 nearest taps) so the horizontal edges wrap
// around and the +/-180 degree seam does not show a line.

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uYaw;
uniform float uPitch;
uniform float uTanHalfVFov;
uniform vec2 uTexSize;
uniform sampler2D uTex;

out vec4 fragColor;

const float PI = 3.14159265358979;

vec4 texel(float x, float y) {
  float wx = mod(x, uTexSize.x);
  float cy = clamp(y, 0.0, uTexSize.y - 1.0);
  return texture(uTex, vec2((wx + 0.5) / uTexSize.x, (cy + 0.5) / uTexSize.y));
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  float aspect = uSize.x / uSize.y;
  vec3 dir = normalize(vec3(
    (2.0 * p.x / uSize.x - 1.0) * aspect * uTanHalfVFov,
    (1.0 - 2.0 * p.y / uSize.y) * uTanHalfVFov,
    1.0
  ));

  float cp = cos(uPitch);
  float sp = sin(uPitch);
  vec3 d1 = vec3(dir.x, dir.y * cp + dir.z * sp, -dir.y * sp + dir.z * cp);

  float cy = cos(uYaw);
  float sy = sin(uYaw);
  vec3 d2 = vec3(d1.x * cy + d1.z * sy, d1.y, -d1.x * sy + d1.z * cy);

  float lon = atan(d2.x, d2.z);
  float lat = asin(clamp(d2.y, -1.0, 1.0));
  vec2 uv = vec2(lon / (2.0 * PI) + 0.5, 0.5 - lat / PI);

  vec2 t = uv * uTexSize - 0.5;
  vec2 i0 = floor(t);
  vec2 f = t - i0;
  vec4 c00 = texel(i0.x, i0.y);
  vec4 c10 = texel(i0.x + 1.0, i0.y);
  vec4 c01 = texel(i0.x, i0.y + 1.0);
  vec4 c11 = texel(i0.x + 1.0, i0.y + 1.0);
  fragColor = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}
