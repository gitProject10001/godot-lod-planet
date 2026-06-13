// Scatter grass: opaque tapered blades (no alpha -> cheap), double-sided,
// with a wind sway that grows toward the tip and a root→tip brightness
// gradient. Per-tuft biome tint arrives as the MultiMesh instance COLOR.
shader_type spatial;
render_mode cull_disabled;

uniform float wind_strength = 0.14;
uniform float blade_height = 1.0;

varying float v_h;       // 0 at root, 1 at tip
varying vec3 v_tint;     // per-instance biome colour

void vertex() {
	v_h = clamp(VERTEX.y / blade_height, 0.0, 1.0);
	v_tint = COLOR.rgb;
	// Phase the sway by the tuft's world position so the field ripples
	// rather than swaying in unison; amplitude ~ height² (stiff at the root).
	vec3 wp = MODEL_MATRIX[3].xyz;
	float phase = wp.x * 0.65 + wp.z * 0.55;
	float sway = sin(TIME * 1.6 + phase) * wind_strength * v_h * v_h;
	VERTEX.x += sway;
	VERTEX.z += sway * 0.6;
}

void fragment() {
	ALBEDO = v_tint * mix(0.45, 1.0, v_h);   // dark base, lighter tip
	ROUGHNESS = 0.92;
	SPECULAR = 0.1;
	// Faint ambient so shaded blades never go pure black.
	EMISSION = v_tint * 0.04;
}
