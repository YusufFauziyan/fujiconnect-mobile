// Photo adjustments in one GPU pass; the live preview and the saved copy both use it.
#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uOrigin;   // where the photo is drawn, local pixels
uniform vec2 uSize;
uniform vec2 uTexel;    // sharpening offset, as a fraction of the photo (same for preview and export)
uniform float uExposure;
uniform float uContrast;
uniform float uHighlights;
uniform float uShadows;
uniform float uSaturation;
uniform float uWarmth;
uniform float uTint;
uniform float uSharpness;
uniform float uFade;
uniform float uVignette;
uniform float uFace;        // brighten (+) or darken (-) faces
uniform float uBackground;  // brighten (+) or darken (-) everything but the person
uniform sampler2D uImage;
uniform sampler2D uCurve; // 256×1 lookup table for the tone curve
uniform sampler2D uMask;  // red = faces, green = person (on-device detection); 1×1 green when none

out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

float curve(float v) {
  return texture(uCurve, vec2((clamp(v, 0.0, 1.0) * 255.0 + 0.5) / 256.0, 0.5)).r;
}

void main() {
  vec2 uv = (FlutterFragCoord().xy - uOrigin) / uSize;
  vec3 c = texture(uImage, uv).rgb;

  if (uSharpness > 0.0) {
    vec3 n = texture(uImage, uv + vec2(uTexel.x, 0.0)).rgb + texture(uImage, uv - vec2(uTexel.x, 0.0)).rgb +
             texture(uImage, uv + vec2(0.0, uTexel.y)).rgb + texture(uImage, uv - vec2(0.0, uTexel.y)).rgb;
    c = c + (c - n * 0.25) * uSharpness * 2.0;
  }

  c *= exp2(uExposure * 1.5);

  float l = clamp(dot(c, kLuma), 0.0, 1.0);
  c += uShadows * 0.35 * (1.0 - l) * (1.0 - l);
  c += uHighlights * 0.35 * l * l;

  c = (c - 0.5) * (1.0 + uContrast) + 0.5;

  c.r += uWarmth * 0.08;
  c.b -= uWarmth * 0.08;
  c.g -= uTint * 0.06;

  l = dot(c, kLuma);
  c = mix(vec3(l), c, 1.0 + uSaturation);
  c = clamp(c, 0.0, 1.0);

  c = vec3(curve(c.r), curve(c.g), curve(c.b));

  c = mix(c, c * 0.82 + 0.1, uFade);

  vec4 m = texture(uMask, uv);
  // Faces: screen-style lift that keeps highlights from clipping; darkening scales down.
  c = uFace >= 0.0 ? c + uFace * 0.4 * m.r * (1.0 - c) : c * (1.0 + uFace * 0.4 * m.r);
  c *= 1.0 + uBackground * 0.6 * (1.0 - m.g);

  float d = distance(uv, vec2(0.5));
  c *= 1.0 - uVignette * smoothstep(0.3, 0.85, d);

  fragColor = vec4(clamp(c, 0.0, 1.0), 1.0);
}
