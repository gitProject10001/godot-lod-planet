// Planet terrain: biome colouring by height/slope/latitude, hand-rolled
// hemispheric ambient, and a custom light() that masks the directional sun
// past the terminator (the engine light has no concept of the planet's own
// shadow) and warms it near the horizon for sunrise/sunset.
shader_type spatial;
render_mode ambient_light_disabled;

global uniform vec3 sun_dir;

// Cloud shadows on the ground: the SAME low-frequency cloud field the
// volumetric clouds use, sampled toward the sun, so the shadows fall where the
// clouds are. Wired from the primary cloud deck in Planet._make_clouds; stays
// off for moons / the gas-giant nucleus / the terrain lab.
#include "res://shaders/cloud_field.gdshaderinc"
uniform bool cloud_shadows_on = false;
uniform sampler3D cloud_noise : repeat_enable, filter_linear_mipmap;
uniform float cloud_shell_mid = 6800.0;
uniform float cloud_cov = 0.52;
uniform float cloud_shape_freq = 0.00115;
uniform float cloud_weather_strength = 1.0;
uniform vec3 cloud_wind = vec3(7.0, 0.0, 5.0);
uniform float cloud_shadow_strength = 0.5;

uniform float planet_radius = 6000.0;
uniform float snow_base = 240.0;
uniform bool rock_world = false;   // airless grey moon: no grass/snow/sand
uniform sampler3D macro_noise : repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_normal : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_normal2 : hint_normal, repeat_enable, filter_linear_mipmap;
// Albedo/AO grain from the SAME noise as the normals (raw height): correlated
// surface texture so the ground reads as material, not flat colour.
uniform sampler2D detail_albedo : repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_albedo2 : repeat_enable, filter_linear_mipmap;

// Baked droplet-erosion data (R=flow, G=deposit, B=erosion, A=edge mask),
// mapped with the same exponential map the baker and height function use.
uniform bool erosion_on = false;
uniform bool patch_tint = false;   // debug: magenta over the erosion patch (P key)
uniform sampler2D erosion_tex : filter_linear, repeat_disable;
uniform vec3 e_center = vec3(0.0, 1.0, 0.0);
uniform vec3 e_t1 = vec3(1.0, 0.0, 0.0);
uniform vec3 e_t2 = vec3(0.0, 0.0, 1.0);
uniform float e_extent = 3000.0;
// Second patch slot (non-overlapping; first hit wins).
uniform bool erosion_on2 = false;
uniform sampler2D erosion_tex2 : filter_linear, repeat_disable;
uniform vec3 e_center2 = vec3(0.0, -1.0, 0.0);
uniform vec3 e_t1_2 = vec3(1.0, 0.0, 0.0);
uniform vec3 e_t2_2 = vec3(0.0, 0.0, 1.0);
uniform float e_extent2 = 3000.0;

// Exponential-map patch UV (matches baker and height function exactly).
vec2 patch_uv(vec3 d, vec3 c, vec3 t1v, vec3 t2v, float ext) {
	float ct = dot(d, c);
	float th = acos(clamp(ct, -1.0, 1.0));
	float kk = th > 1e-5 ? th / sin(th) : 1.0;
	vec2 uvm = vec2(dot(d, t1v), dot(d, t2v)) * kk * planet_radius;
	return uvm / (2.0 * ext) + 0.5;
}

// Triplanar blend weights from a normal (sharpened so faces don't smear).
vec3 tri_w(vec3 wn) {
	vec3 a = pow(abs(wn), vec3(4.0));
	return a / (a.x + a.y + a.z);
}
// Triplanar scalar (R) and normal-perturbation (RG) samples.
float tri_r(sampler2D t, vec3 p, vec3 w) {
	return texture(t, p.zy).r * w.x + texture(t, p.xz).r * w.y + texture(t, p.xy).r * w.z;
}
vec2 tri_n(sampler2D t, vec3 p, vec3 w) {
	return (texture(t, p.zy).rg * 2.0 - 1.0) * w.x
		+ (texture(t, p.xz).rg * 2.0 - 1.0) * w.y
		+ (texture(t, p.xy).rg * 2.0 - 1.0) * w.z;
}

uniform vec3 col_grass : source_color = vec3(0.207, 0.366, 0.166);
uniform vec3 col_forest : source_color = vec3(0.105, 0.235, 0.112);
uniform vec3 col_rock : source_color = vec3(0.412, 0.357, 0.302);
uniform vec3 col_snow : source_color = vec3(0.924, 0.945, 0.980);
uniform vec3 col_sand : source_color = vec3(0.690, 0.655, 0.470);
uniform vec3 col_seabed : source_color = vec3(0.214, 0.236, 0.178);

varying vec3 v_lpos;     // planet-local position (chunk node sits at planet origin)
varying vec3 v_lnormal;  // planet-local normal

void vertex() {
	v_lpos = VERTEX;
	v_lnormal = NORMAL;
}

void fragment() {
	vec3 dir = normalize(v_lpos);
	float h = length(v_lpos) - planet_radius;
	vec3 n = normalize(v_lnormal);
	float slope = 1.0 - clamp(dot(n, dir), 0.0, 1.0);
	float lat = abs(dir.y);
	float macro = texture(macro_noise, dir * 2.6).r;
	float m2 = texture(macro_noise, v_lpos * 0.0045).r;

	// Base vegetation, with darker forest patches in the lowlands.
	vec3 col = mix(col_grass, col_forest,
		smoothstep(0.38, 0.62, m2) * smoothstep(150.0, 30.0, h));
	// Beach: a narrow ribbon hugging the waterline, not the whole lowland.
	col = mix(col_sand, col, smoothstep(1.0, 4.0 + 2.5 * macro, h));
	vec3 under = mix(col_sand * 0.85, col_seabed, smoothstep(-6.0, -45.0, h));
	col = mix(under, col, smoothstep(-1.5, 1.5, h));
	// Exposed rock on steep slopes and high ground.
	float rockiness = max(smoothstep(0.24, 0.50, slope),
		0.7 * smoothstep(170.0, 330.0, h));
	col = mix(col, col_rock * (0.8 + 0.4 * macro), clamp(rockiness, 0.0, 1.0));
	// Snow: by altitude, much lower near the poles, never on sheer cliffs.
	float snow_line = snow_base + 90.0 * macro - 270.0 * smoothstep(0.55, 0.95, lat);
	float snow = smoothstep(snow_line, snow_line + 55.0, h + 400.0 * smoothstep(0.86, 0.98, lat));
	snow *= 1.0 - smoothstep(0.32, 0.55, slope);
	col = mix(col, col_snow, clamp(snow, 0.0, 1.0));

	float rough = mix(0.95, 0.6, snow);

	// ---- baked hydraulic-erosion shading: the albedo follows the water's
	// history, which is most of what makes eroded terrain read as real.
	// Select whichever patch covers this point (first hit wins), then run
	// one shared shading body.
	{
		vec4 e = vec4(0.0);
		bool e_ok = false;
		if (erosion_on) {
			vec2 euv = patch_uv(dir, e_center, e_t1, e_t2, e_extent);
			if (euv.x > 0.0 && euv.y > 0.0 && euv.x < 1.0 && euv.y < 1.0) {
				e = texture(erosion_tex, euv);
				e_ok = e.a > 0.003;
			}
		}
		if (!e_ok && erosion_on2) {
			vec2 euv2 = patch_uv(dir, e_center2, e_t1_2, e_t2_2, e_extent2);
			if (euv2.x > 0.0 && euv2.y > 0.0 && euv2.x < 1.0 && euv2.y < 1.0) {
				e = texture(erosion_tex2, euv2);
				e_ok = e.a > 0.003;
			}
		}
		if (e_ok && h > 0.5) {
			if (patch_tint) {
				col = mix(col, vec3(0.85, 0.10, 0.75), 0.35 * e.a);
			}
			// Deposits split by slope: on flats they're fertile sediment
			// (lush growth); on inclines they're scree/talus fans — loose
			// grey gravel below the cliff bands that shed them.
			float scree = clamp(e.g * 1.6, 0.0, 1.0) * smoothstep(0.08, 0.20, slope);
			col = mix(col, col_grass * vec3(0.80, 1.18, 0.62),
				clamp(e.g * 1.3, 0.0, 1.0) * (1.0 - rockiness) * (1.0 - snow)
				* (1.0 - scree));
			col = mix(col, vec3(0.47, 0.44, 0.40) * (0.75 + 0.5 * macro),
				scree * (1.0 - snow));
			// Heavily eroded faces: stripped to rock and scree.
			col = mix(col, col_rock * (0.62 + 0.55 * macro),
				smoothstep(0.40, 0.95, e.b) * 0.75 * (1.0 - snow));
			// Wet darkening around water lines.
			float wet = smoothstep(0.14, 0.36, e.r);
			col *= 1.0 - 0.30 * wet;
			rough = mix(rough, 0.55, wet);
			// Streams in the flow lines. Water only POOLS on near-flat
			// ground — painting it on slopes leaves disconnected turquoise
			// "holes" on hillsides; there the flow just darkens the rock
			// (the wet term above already does that).
			float stream = smoothstep(0.38, 0.55, e.r)
				* (1.0 - smoothstep(0.14, 0.26, slope));
			col = mix(col, vec3(0.13, 0.46, 0.45), stream * 0.9);
			rough = mix(rough, 0.15, stream);
			// Waterfalls & rapids: a strong channel crossing steep ground
			// turns to whitewater instead of disappearing.
			float falls = smoothstep(0.50, 0.70, e.r) * smoothstep(0.16, 0.30, slope);
			col = mix(col, vec3(0.84, 0.89, 0.91), falls * 0.8);
			rough = mix(rough, 0.30, falls);
		}
	}

	// Airless moon: grey cratered regolith — neutral, with a wide tonal range
	// (dark smooth maria → bright highlands), occasional bright fresh-crater
	// ejecta, and slope-shadowed crater walls.
	if (rock_world) {
		float hi = smoothstep(0.26, 0.74, macro);
		col = mix(vec3(0.185, 0.185, 0.195), vec3(0.70, 0.69, 0.68), hi);
		col = mix(col, vec3(0.145, 0.145, 0.155), smoothstep(0.40, 0.64, m2) * 0.65); // dark mare
		col = mix(col, vec3(0.83, 0.82, 0.80), smoothstep(0.82, 0.96, macro) * 0.45); // bright fresh
		col *= 1.0 - 0.42 * smoothstep(0.16, 0.52, slope);                            // wall AO
		rough = 0.96;
	}

	// ---- metre-scale surface detail (triplanar), faded with distance so far
	// terrain stays calm; breaks the smooth "plastic" shading up close. The
	// albedo grain and the normal relief share one projection + the same noise,
	// so colour mottling lines up with the bumps (raised = lighter, pits darker).
	float vdist = length(VERTEX);
	float dstr = 0.55 * exp(-vdist / 1100.0);
	vec3 wn = normalize(v_lnormal);
	vec3 aw = tri_w(wn);
	vec3 pp = v_lpos / 6.5;
	vec3 p2 = v_lpos / 0.9;
	float d2s = exp(-vdist / 120.0);

	if (dstr > 0.004) {
		float fade = clamp(dstr / 0.55, 0.0, 1.0);
		float g = tri_r(detail_albedo, pp, aw) - 0.5;          // coarse grain
		if (d2s > 0.02) {
			g += (tri_r(detail_albedo2, p2, aw) - 0.5) * d2s * 0.7;
		}
		// Strong on bare rock, gentle on vegetation, near-off on snow; the moon's
		// regolith gets a uniform fine speckle everywhere (not just slopes).
		float amt = mix(0.15, 0.45, rockiness) * (1.0 - 0.7 * snow) * fade;
		if (rock_world) {
			amt = max(amt, 0.34 * fade);
		}
		col *= 1.0 + g * amt;
		rough = clamp(rough - g * 0.20 * fade, 0.0, 1.0);
	}

	ALBEDO = col * (0.85 + 0.30 * macro);
	ROUGHNESS = rough;

	if (dstr > 0.004) {
		vec2 pert = tri_n(detail_normal, pp, aw);
		if (d2s > 0.02) {
			pert += tri_n(detail_normal2, p2, aw) * d2s * 0.8;
		}
		vec3 up_ref = abs(wn.y) < 0.92 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
		vec3 tgt = normalize(cross(wn, up_ref));
		vec3 btg = cross(wn, tgt);
		vec3 n2 = normalize(wn + (tgt * pert.x + btg * pert.y) * dstr);
		NORMAL = normalize(mat3(VIEW_MATRIX) * n2);
	}

	// Hemispheric ambient: sky-bounce on the day side, faint starlight at night.
	// Kept low on the day side so shadows (sun + rock + cloud) read with real
	// contrast instead of being filled flat — they were washed out before.
	float day = smoothstep(-0.12, 0.18, dot(dir, sun_dir));
	vec3 amb = mix(vec3(0.004, 0.005, 0.010), vec3(0.036, 0.047, 0.062), day);
	EMISSION = ALBEDO * amb * (0.55 + 0.45 * clamp(dot(n, dir), 0.0, 1.0));
}

void light() {
	vec3 dir = normalize(v_lpos);
	float sun_h = dot(dir, sun_dir);
	float geo = smoothstep(-0.04, 0.10, sun_h);
	vec3 warm = mix(vec3(1.0, 0.42, 0.16), vec3(1.0), smoothstep(-0.02, 0.30, sun_h));
	float ndl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	// Soft cloud shadows drifting over the ground (sampled toward the sun).
	float csh = 1.0;
	if (cloud_shadows_on) {
		csh = cloud_ground_shadow(cloud_noise, v_lpos, sun_dir, cloud_shell_mid,
			cloud_cov, cloud_shape_freq, cloud_weather_strength, cloud_wind,
			TIME, cloud_shadow_strength);
	}
	// No /PI: Godot's punctual lights fold it into energy semantics, and the
	// atmosphere inscatter is balanced against engine-convention brightness.
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * warm * ndl * ATTENUATION * geo * csh;
}
