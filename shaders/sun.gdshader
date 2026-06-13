// Star surface: unshaded, HDR emission so the WorldEnvironment glow blooms
// it into a corona. Animated granulation (two scrolling 3D-noise octaves),
// low-frequency sunspots with dark umbrae, and a bright chromosphere limb.
shader_type spatial;
render_mode unshaded, cull_back;

uniform sampler3D sun_noise : repeat_enable, filter_linear_mipmap;
uniform float intensity = 5.0;
uniform vec3 col_hot : source_color = vec3(1.0, 0.62, 0.18);
uniform vec3 col_cool : source_color = vec3(0.62, 0.10, 0.02);

varying vec3 v_dir;

void vertex() {
	v_dir = normalize(VERTEX);
}

void fragment() {
	vec3 d = normalize(v_dir);
	vec3 drift = vec3(0.0, TIME * 0.006, 0.0);
	float g1 = texture(sun_noise, d * 7.0 + drift).r;
	float g2 = texture(sun_noise, d * 19.0 - drift * 1.7).r;
	float gran = g1 * 0.65 + g2 * 0.35;
	vec3 col = mix(col_cool, col_hot, smoothstep(0.30, 0.75, gran));

	// Sunspots: low-frequency dark patches with darker umbrae.
	float spots = texture(sun_noise, d * 2.4 + vec3(11.3)).r;
	col *= mix(0.16, 1.0, smoothstep(0.30, 0.44, spots));

	// Chromosphere: brighter, redder at the limb (grazing view).
	float limb = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 1.8);
	col += vec3(1.0, 0.42, 0.12) * limb * 1.3;

	ALBEDO = col * intensity;   // > 1 → glow/bloom turns it into a corona
}
