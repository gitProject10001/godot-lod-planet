// Planet ocean: one sphere at sea level. Depth-texture based shore blending,
// absorption tinting, animated normal-mapped waves, foam bands at the
// waterline and a custom light() for sun glint with terminator masking.
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, ambient_light_disabled, specular_schlick_ggx;

global uniform vec3 sun_dir;

uniform sampler2D wave_normals : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform float planet_radius = 6000.0;
uniform vec3 col_shallow : source_color = vec3(0.10, 0.42, 0.45);
uniform vec3 col_deep : source_color = vec3(0.012, 0.066, 0.139);
uniform float murk = 0.045;

varying vec3 v_lpos;
varying vec2 v_uv;

void vertex() {
	v_lpos = VERTEX;
	v_uv = UV;
}

void fragment() {
	// How much water does this view ray cross before hitting the seabed?
	float draw = texture(depth_texture, SCREEN_UV).x;
	float water_len = 1e4;
	if (draw > 1e-6) {  // reversed-Z: 0.0 means sky / no geometry
		vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, draw);
		vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		vp.xyz /= vp.w;
		water_len = max(length(vp.xyz) - length(VERTEX), 0.0);
	}

	vec3 dir = normalize(v_lpos);
	float frag_dist = length(VERTEX);

	// Two scrolling detail normal layers; detail fades out with distance so
	// the ocean stays calm and aliasing-free from orbit.
	vec2 uv1 = v_uv * vec2(220.0, 110.0) + TIME * vec2(0.021, 0.013);
	vec2 uv2 = v_uv * vec2(151.0, 76.0) - TIME * vec2(0.017, 0.008);
	vec3 nm = normalize(mix(texture(wave_normals, uv1).rgb,
		texture(wave_normals, uv2).rgb, 0.5) * 2.0 - 1.0);
	NORMAL_MAP = nm * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 0.55 * exp(-frag_dist / 2600.0);

	float absorb = exp(-water_len * murk);
	vec3 water_col = mix(col_deep, col_shallow, absorb);

	// Foam: animated bands hugging the shoreline plus a crisp waterline edge.
	float shore = smoothstep(4.0, 0.4, water_len);
	float foam_band = smoothstep(0.25, 0.85,
		0.5 + 0.5 * sin(water_len * 2.6 - TIME * 1.7 + nm.x * 4.0));
	float foam = clamp(shore * foam_band * 0.8 + smoothstep(0.8, 0.15, water_len), 0.0, 1.0);

	ALBEDO = mix(water_col, vec3(0.86, 0.90, 0.91), foam);
	float fresnel = pow(1.0 - clamp(dot(VIEW, NORMAL), 0.0, 1.0), 4.0);
	ALPHA = clamp(mix(0.35, 0.97, 1.0 - absorb) + foam * 0.6 + fresnel * 0.5, 0.0, 0.985);
	ROUGHNESS = 0.10 + foam * 0.75;
	SPECULAR = 0.45;

	float day = smoothstep(-0.12, 0.18, dot(dir, sun_dir));
	EMISSION = water_col * mix(vec3(0.004, 0.005, 0.010), vec3(0.085, 0.118, 0.165), day);
}

void light() {
	vec3 dir = normalize(v_lpos);
	float sun_h = dot(dir, sun_dir);
	float geo = smoothstep(-0.04, 0.10, sun_h);
	vec3 warm = mix(vec3(1.0, 0.45, 0.18), vec3(1.0), smoothstep(-0.02, 0.30, sun_h));
	float ndl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * warm * ndl * ATTENUATION * geo * 0.4;
	vec3 hv = normalize(LIGHT + VIEW);
	float spec = pow(clamp(dot(NORMAL, hv), 0.0, 1.0), 260.0);
	SPECULAR_LIGHT += LIGHT_COLOR * warm * spec * 1.4 * ATTENUATION * geo;
}
