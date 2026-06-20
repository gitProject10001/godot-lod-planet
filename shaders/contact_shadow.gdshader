// Baked contact shadow ("AO blob") for scatter rocks: a flat, ground-hugging
// dark disc placed under each rock/boulder so it reads as grounded from ANY
// sun angle or weather — the engine's cast shadow alone is too low-contrast on
// dark grass and vanishes under the rock at a high sun. One unlit, soft-edged,
// alpha-blended quad per instance (MultiMesh); writes no depth (a decal).
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, shadows_disabled;

uniform float darkness = 0.5;

void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;            // 0 centre -> 1 at the corner
	float a = (1.0 - smoothstep(0.1, 0.95, d)) * darkness;  // dark middle, soft fade out
	ALBEDO = vec3(0.0);
	ALPHA = a;
}
