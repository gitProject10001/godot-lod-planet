// Scatter rocks/boulders: a normal engine-lit surface tinted per-instance by
// the MultiMesh colour, with the same distance fade as grass so they swell in
// instead of blinking at the LOD edge.
shader_type spatial;

uniform float fade_near = 95.0;
uniform float fade_far = 160.0;

void vertex() {
	vec3 wp = MODEL_MATRIX[3].xyz;
	float fade = smoothstep(fade_far, fade_near, distance(CAMERA_POSITION_WORLD, wp));
	VERTEX *= fade;          // shrink toward the rock's centre when far
}

void fragment() {
	ALBEDO = COLOR.rgb;      // per-instance biome tint
	ROUGHNESS = 0.92;
}
