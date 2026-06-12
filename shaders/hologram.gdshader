// Holographic planet globe for the cockpit. Samples a baked lat-long map
// by OBJECT-SPACE direction (the globe node is kept world-aligned, and the
// planet never rotates, so object space == planet space): the ship blip and
// beacon blip line up with the terrain under them by construction.
shader_type spatial;
render_mode unshaded, blend_add, cull_back, depth_draw_never;

uniform sampler2D map_tex : filter_linear, repeat_enable;
uniform vec3 ship_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 beacon_dir = vec3(0.0, -1.0, 0.0);

varying vec3 v_dir;

void vertex() {
	v_dir = normalize(VERTEX);
}

void fragment() {
	vec3 d = normalize(v_dir);
	vec2 uv = vec2(atan(d.z, d.x) / (2.0 * PI) + 0.5,
		acos(clamp(d.y, -1.0, 1.0)) / PI);
	vec3 base = texture(map_tex, uv).rgb;
	// Hologram look: cyan cast, scanlines, breathing glow, fresnel shell.
	float scan = 0.82 + 0.18 * sin(uv.y * 220.0 + TIME * 2.5);
	float breathe = 0.92 + 0.08 * sin(TIME * 1.7);
	vec3 col = base * vec3(0.45, 0.95, 1.15) * scan * breathe;
	float rim = pow(1.0 - clamp(dot(VIEW, NORMAL), 0.0, 1.0), 2.5);
	col += vec3(0.18, 0.65, 1.0) * rim * 0.9;
	// Blips: you (red, pulsing) and the objective beacon (green).
	float blip = smoothstep(0.9988, 0.9996, dot(d, ship_dir));
	col = mix(col, vec3(2.2, 0.35, 0.2) * (0.7 + 0.3 * sin(TIME * 6.0)), blip);
	float bblip = smoothstep(0.9988, 0.9996, dot(d, beacon_dir));
	col = mix(col, vec3(0.3, 2.0, 0.7), bblip);
	ALBEDO = col * 0.85;
}
