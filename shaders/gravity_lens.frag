#include <flutter/runtime_effect.glsl>

// Required first uniform for ui.ImageFilter.shader: bound texture pixel size.
uniform vec2 u_size;
// Field activation in [0.0, 1.0]; caller skips BackdropFilter when <= 0.01.
uniform float u_activation;
// Off-screen giant singularity center in normalized [0..1+] screen space.
uniform float u_center_x;
uniform float u_center_y;
// Giant horizon radius normalized by screen width.
uniform float u_horizon_norm;
// Monotonic animation phase for subtle Einstein-ring shimmer.
uniform float u_time;
// Active theme accent RGB (Room warm gold or Studio Aerospace accent).
uniform vec3 u_accent_rgb;

uniform sampler2D u_texture_input;

out vec4 frag_color;

void main() {
  vec2 uv = FlutterFragCoord().xy / max(u_size, vec2(1.0));
  float aspect = u_size.y / max(u_size.x, 1.0);

  // Smooth bottom-right quadrant mask so upper/left reading areas stay 100% untouched.
  float qx = smoothstep(0.42, 0.62, uv.x);
  float qy = smoothstep(0.48, 0.66, uv.y);
  float quadMask = qx * qy;

  // Aspect-corrected vector from current pixel toward off-screen singularity C.
  vec2 delta = vec2(u_center_x - uv.x, (u_center_y - uv.y) * aspect);
  float dist = length(delta);
  vec2 dir = delta / max(dist, 0.0001);

  // Radial falloff outside the giant horizon rim.
  float ringDist = max(dist - u_horizon_norm, 0.0);
  float fieldFalloff = exp(-ringDist * 4.2);

  // Subtle radial gravitational lensing deflection (clamped low so text never blurs).
  float warpAmp = 0.015 * u_activation * quadMask * fieldFalloff;
  vec2 deflectedUv = uv - vec2(dir.x, dir.y / max(aspect, 0.001)) * warpAmp;
  deflectedUv = clamp(deflectedUv, vec2(0.001), vec2(0.999));

  vec2 sampleUv = deflectedUv;
#ifdef IMPELLER_TARGET_OPENGLES
  sampleUv.y = 1.0 - sampleUv.y;
#endif

  vec4 baseColor = texture(u_texture_input, sampleUv);

  // Whisper-thin theme-synced photon rim along the grazing giant horizon arc.
  float rimBand = exp(-pow(ringDist / 0.028, 2.0));
  float shimmer = 0.90 + 0.10 * sin(u_time * 3.0 + uv.x * 14.0 - uv.y * 12.0);
  float rimAlpha = rimBand * u_activation * quadMask * 0.24 * shimmer;

  // Gentle gravitational redshift / darkening strictly along the outermost corner rim.
  float abyssMask = smoothstep(u_horizon_norm + 0.025, u_horizon_norm - 0.015, dist) *
      u_activation * quadMask;
  vec3 shaded = mix(baseColor.rgb, vec3(0.015, 0.014, 0.018), abyssMask * 0.65);
  shaded += u_accent_rgb * rimAlpha;

  frag_color = vec4(shaded, baseColor.a);
}
