// Relativistic space-drive overlay (HUD-safe: this CanvasLayer sits UNDER the
// HUD layer). It is a transparent blend-mix overlay — it does NOT sample the
// screen texture (which is unreliable for a CanvasLayer over a 3D viewport).
// The geometric aberration + per-star Doppler/beaming live in starfield.gdshader
// (real 3D pipeline); this pass adds the framewide cue: a blue-white forward
// glow toward the heading (beaming + blue Doppler) and a darkened rim (the
// "tunnel" vignette). Everything scales with rel_beta and the rect is hidden
// entirely when not warping, so normal flight is untouched.
shader_type canvas_item;
render_mode blend_mix;

global uniform float rel_beta;     // 0..~0.85 apparent β
global uniform vec2 rel_screen;    // heading direction projected to screen UV

void fragment() {
	float b = clamp(rel_beta, 0.0, 0.95);
	float r = length(SCREEN_UV - rel_screen);
	float ahead = smoothstep(0.75, 0.0, r);          // 1 at heading -> 0 at rim
	float rim = smoothstep(0.45, 1.05, r);           // 0 inside -> 1 at corners

	// Blend toward blue-white at the heading (beaming + blue Doppler), toward a
	// dark navy at the rim (vignette / warm-side falloff).
	vec3 c = mix(vec3(0.02, 0.03, 0.07), vec3(0.62, 0.76, 1.0), ahead);
	float a = b * (0.40 * ahead * ahead + 0.34 * rim);
	COLOR = vec4(c, clamp(a, 0.0, 0.85));
}
