// Scatter rocks/boulders: a normal engine-lit surface tinted per-instance by
// the MultiMesh colour. Triplanar procedural detail (normal + roughness + cavity
// AO) gives the faces real surface relief instead of a smooth jittered blob, and
// the same distance fade as grass so they swell in instead of blinking at the
// LOD edge.
shader_type spatial;

uniform float fade_near = 95.0;
uniform float fade_far = 160.0;
// Procedural rock-surface detail (object-space triplanar so it's stable per rock).
uniform sampler2D rock_detail : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D rock_height : repeat_enable, filter_linear_mipmap;
uniform float rock_detail_scale = 3.5;
uniform float rock_detail_strength = 0.7;
// Real camera position (NOT CAMERA_POSITION_WORLD — that's the light's camera in
// the shadow pass, which would collapse a faded rock and drop its shadow).
global uniform vec3 cam_world;

varying vec3 v_obj;
varying vec3 v_onrm;

void vertex() {
	vec3 wp = MODEL_MATRIX[3].xyz;
	float fade = smoothstep(fade_far, fade_near, distance(cam_world, wp));
	v_obj = VERTEX;          // object-local pos (pre-fade; fade is a uniform scale)
	v_onrm = NORMAL;
	VERTEX *= fade;          // shrink toward the rock's centre when far
}

vec3 t_w(vec3 n) {
	vec3 a = pow(abs(n), vec3(4.0));
	return a / (a.x + a.y + a.z);
}
vec2 t_n(sampler2D t, vec3 p, vec3 w) {
	return (texture(t, p.zy).rg * 2.0 - 1.0) * w.x
		+ (texture(t, p.xz).rg * 2.0 - 1.0) * w.y
		+ (texture(t, p.xy).rg * 2.0 - 1.0) * w.z;
}
float t_r(sampler2D t, vec3 p, vec3 w) {
	return texture(t, p.zy).r * w.x + texture(t, p.xz).r * w.y + texture(t, p.xy).r * w.z;
}

void fragment() {
	ALBEDO = COLOR.rgb;          // per-instance biome tint
	vec3 wn = normalize(v_onrm);
	vec3 p = v_obj * rock_detail_scale;
	vec3 w = t_w(wn);

	// Detail normal relief (triplanar).
	vec2 pert = t_n(rock_detail, p, w);
	vec3 up_ref = abs(wn.y) < 0.92 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
	vec3 tgt = normalize(cross(wn, up_ref));
	vec3 btg = cross(wn, tgt);
	vec3 n2 = normalize(wn + (tgt * pert.x + btg * pert.y) * rock_detail_strength);
	NORMAL = normalize((VIEW_MATRIX * MODEL_MATRIX * vec4(n2, 0.0)).xyz);

	// Roughness varies with the detail height; crevices darken (cavity AO).
	float hgt = t_r(rock_height, p, w);
	ROUGHNESS = clamp(0.80 + (hgt - 0.5) * 0.34, 0.55, 0.98);
	ALBEDO *= clamp(0.72 + (hgt - 0.5) * 0.9, 0.45, 1.05);
	SPECULAR = 0.4;              // stone isn't pure matte; modest sun catch
}
