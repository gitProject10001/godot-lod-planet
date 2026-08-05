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
// Metres of relief that span the full dark-mare -> bright-highland tone ramp.
// 0 = off (tone comes purely from procedural noise). Set it on a body whose
// relief is REALISTICALLY shallow: on a real moon the dominant visual signal is
// that tone tracks ELEVATION (low basins dark, high ground bright), and without
// that coupling the macro noise out-shouts the subtle relief and the surface
// reads as random blotches instead of craters and maria.
uniform float regolith_height_tone = 0.0;
// Equirect map of the body's LOW-frequency (basin) relief, sampled by direction
// for regolith tone. Once crater relief is exaggerated, vertex height is
// dominated by craters and no longer distinguishes basin from highland, so the
// maria have to come from this separate band. Takes precedence over the
// height-driven path above when bound.
uniform bool mare_map_on = false;
uniform sampler2D mare_map : filter_linear, repeat_enable;
// Scales regolith albedo. 1.0 = the original bright grey. The real Moon is very
// DARK (highlands ~0.13, maria ~0.07 — darker than asphalt); at 1.0 a sunlit
// airless body clips to pure white, which flattens relief and washes the maria
// out no matter how good the height data is.
uniform float regolith_albedo = 1.0;
uniform sampler3D macro_noise : repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_normal : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_normal2 : hint_normal, repeat_enable, filter_linear_mipmap;
// Albedo/AO grain from the SAME noise as the normals (raw height): correlated
// surface texture so the ground reads as material, not flat colour.
uniform sampler2D detail_albedo : repeat_enable, filter_linear_mipmap;
uniform sampler2D detail_albedo2 : repeat_enable, filter_linear_mipmap;

// Parallax-occlusion mapping of the coarse detail (detail_albedo = height field):
// gives the metre-scale relief real self-occluding depth up close. Near-gated +
// step-limited for perf; tunable from Planet/the terrain lab.
uniform bool pom_on = true;
uniform float pom_depth = 0.07;     // relief depth, in coarse-triplanar units (~6.5 m)
uniform float pom_dist = 75.0;      // POM only within this many metres
uniform int pom_steps = 12;
uniform float spec_strength = 0.6;  // sun specular on wet rock / streams / snow (Lambert before)

// Global relief normal map (baked from the height function -> terrain_normal.res,
// equirectangular, sampled by DIRECTION) so the coarse DISTANT LOD mesh shades with
// real ridges/relief instead of flat. Off until Planet.build_terrain_material loads
// the bake. Plain data texture (NOT source_color / hint_normal — unpacked manually).
uniform bool global_normal_on = false;
uniform sampler2D global_normal : filter_linear_mipmap, repeat_enable;
uniform float gnorm_near = 800.0;   // start blending mesh->baked normal at this distance
uniform float gnorm_far = 3000.0;   // fully baked beyond this (mesh ~28 m here, bake 9 m)
uniform float gnorm_strength = 1.6; // exaggerate GENTLE distant relief (aerial haze flattens
                                    // shading contrast); tapered to 1.0 on steep slopes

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

// ---- Anti-tiling reads (for PHOTO detail textures).
// Procedural noise tiles invisibly, but a photographic texture repeats in an
// obvious grid. Two defences, both driven by low-frequency noise so nothing
// lines up: (1) DOMAIN WARP smears the lattice so tile seams stop being
// straight, (2) a second read at an INCOMMENSURATE scale + offset is blended in
// by that same noise, so the visible pattern period becomes the (very long)
// beat of the two scales rather than one tile.
uniform bool detail_notile = false;
uniform float notile_scale2 = 1.87;   // second read's scale (non-integer ratio)
uniform float notile_warp = 0.35;     // domain-warp strength, in units of p

vec3 notile_warp_p(vec3 p, float n) {
	return p + vec3(n, n * 1.7 + 0.31, n * 2.3 + 0.77) * notile_warp;
}
float tri_r_nt(sampler2D t, vec3 p, vec3 w, float n, float m) {
	vec3 pw = notile_warp_p(p, n);
	float a = tri_r(t, pw, w);
	float b = tri_r(t, pw * notile_scale2 + vec3(37.1, 11.7, 5.3), w);
	return mix(a, b, m);
}
vec2 tri_n_nt(sampler2D t, vec3 p, vec3 w, float n, float m) {
	vec3 pw = notile_warp_p(p, n);
	vec2 a = tri_n(t, pw, w);
	vec2 b = tri_n(t, pw * notile_scale2 + vec3(37.1, 11.7, 5.3), w);
	return mix(a, b, m);
}

// Dominant-axis parallax-occlusion offset for the coarse detail. Raymarches the
// height field (detail_albedo.r) along the view ray on whichever triplanar plane
// faces most squarely, and returns the coarse position p shifted so crevices
// recede / bumps protrude with self-occlusion. vd = view dir TOWARD the camera in
// the same (planet-local) space as p.
vec3 pom(vec3 p, vec3 wn, vec3 vd, float depth, int steps) {
	vec3 an = abs(wn);
	vec2 uv;
	vec2 vd2;     // in-plane view dir
	float vo;     // out-of-plane component (toward camera)
	int axis;
	if (an.y >= an.x && an.y >= an.z) { uv = p.xz; vd2 = vd.xz; vo = vd.y; axis = 1; }
	else if (an.x >= an.z)            { uv = p.zy; vd2 = vd.zy; vo = vd.x; axis = 0; }
	else                              { uv = p.xy; vd2 = vd.xy; vo = vd.z; axis = 2; }
	// Total UV shift from ray-height 1 -> 0 (offset opposite the in-plane view).
	// Clamp the out-of-plane term firmly so grazing views don't over-shoot into
	// dark crevices (the classic POM smear); also taper depth toward grazing.
	float graze = clamp(abs(vo), 0.0, 1.0);
	vec2 shift = -(vd2 / max(graze, 0.45)) * depth * smoothstep(0.12, 0.5, graze);
	float nstep = 1.0 / float(steps);
	float rh = 1.0;
	vec2 cuv = uv;
	float hmap = texture(detail_albedo, cuv).r;
	for (int i = 0; i < steps; i++) {
		if (rh <= hmap) {
			break;
		}
		cuv += shift * nstep;
		rh -= nstep;
		hmap = texture(detail_albedo, cuv).r;
	}
	// One binary refine between the last two samples.
	vec2 puv = cuv - shift * nstep;
	float ah = hmap - rh;
	float bh = texture(detail_albedo, puv).r - (rh + nstep);
	cuv = mix(cuv, puv, clamp(ah / (ah - bh + 1e-5), 0.0, 1.0));
	vec2 d = cuv - uv;
	if (axis == 1) { return vec3(p.x + d.x, p.y, p.z + d.y); }
	if (axis == 0) { return vec3(p.x, p.y + d.y, p.z + d.x); }
	return vec3(p.x + d.x, p.y + d.y, p.z);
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
		float mare = smoothstep(0.40, 0.64, m2);
		if (mare_map_on || regolith_height_tone > 0.0) {
			// Tone follows elevation (see the uniform notes): low = dark mare,
			// high = bright highland, with the noise demoted to a light mottle.
			float hn;
			if (mare_map_on) {
				vec2 muv = vec2(atan(dir.z, dir.x) / (2.0 * PI) + 0.5,
					asin(clamp(dir.y, -1.0, 1.0)) / PI + 0.5);
				muv.y = clamp(muv.y, 0.001, 0.999);   // don't sample across the pole
				hn = texture(mare_map, muv).r;
			} else {
				hn = clamp(h / regolith_height_tone, -1.0, 1.0) * 0.5 + 0.5;
			}
			hi = mix(hi, smoothstep(0.30, 0.80, hn), 0.85);
			mare = mix(mare, smoothstep(0.55, 0.18, hn), 0.85);
		}
		col = mix(vec3(0.185, 0.185, 0.195), vec3(0.70, 0.69, 0.68), hi);
		col = mix(col, vec3(0.145, 0.145, 0.155), mare * 0.65);                       // dark mare
		col = mix(col, vec3(0.83, 0.82, 0.80), smoothstep(0.82, 0.96, macro) * 0.45); // bright fresh
		col *= 1.0 - 0.42 * smoothstep(0.16, 0.52, slope);                            // wall AO
		col *= regolith_albedo;
		rough = 0.96;
	}

	// ---- metre-scale surface detail (triplanar), faded with distance so far
	// terrain stays calm; breaks the smooth "plastic" shading up close. The
	// albedo grain and the normal relief share one projection + the same noise,
	// so colour mottling lines up with the bumps (raised = lighter, pits darker).
	float vdist = length(VERTEX);
	float dstr = 0.55 * exp(-vdist / 1700.0);   // metre-scale detail persists farther
	vec3 wn = normalize(v_lnormal);
	// Distant relief: blend the (coarse-at-distance) mesh normal toward the baked
	// global relief normal, sampled by direction (equirect uv), so far terrain shows
	// real ridges instead of flat. blend=0 near keeps the fine mesh; ramps in with
	// distance (matched to where the mesh drops below the bake's ~9 m texel).
	if (global_normal_on) {
		vec2 guv = vec2(atan(dir.z, dir.x) / (2.0 * PI) + 0.5,
			asin(clamp(dir.y, -1.0, 1.0)) / PI + 0.5);
		guv.y = clamp(guv.y, 0.001, 0.999);   // don't sample across the pole row
		vec3 bn = normalize(texture(global_normal, guv).rgb * 2.0 - 1.0);
		vec3 btilt = bn - dir * dot(bn, dir);            // relief tilt off local-up
		float ts = mix(gnorm_strength, 1.0, smoothstep(0.30, 0.65, length(btilt)));
		bn = normalize(dir + btilt * ts);                // boost gentle relief, keep steep sane
		wn = normalize(mix(wn, bn, smoothstep(gnorm_near, gnorm_far, vdist)));
	}
	vec3 aw = tri_w(wn);
	vec3 pp = v_lpos / 6.5;
	vec3 p2 = v_lpos / 0.9;
	float d2s = exp(-vdist / 200.0);            // fine sub-metre detail persists farther
	// Low-frequency noise driving the anti-tiling warp + scale blend, so a photo
	// detail texture never shows its lattice. Sampled well below the detail scale.
	float nt_n = 0.0;
	float nt_m = 0.5;
	if (detail_notile) {
		nt_n = texture(macro_noise, v_lpos * 0.011).r - 0.5;
		nt_m = clamp(texture(macro_noise, v_lpos * 0.0032).r * 1.6 - 0.3, 0.0, 1.0);
	}

	// Parallax-occlusion: shift the coarse detail sample so the height field
	// self-occludes up close (real relief, not just a flat normal map). Near-gated
	// + faded with distance so it costs nothing past pom_dist.
	vec3 pp_d = pp;
	if (pom_on && vdist < pom_dist && dstr > 0.004) {
		float pf = clamp(1.0 - vdist / pom_dist, 0.0, 1.0);
		vec3 vd = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		pp_d = pom(pp, wn, vd, pom_depth * pf, pom_steps);
	}

	float cavity = 1.0;   // crevice ambient-occlusion from the detail height
	if (dstr > 0.004) {
		float fade = clamp(dstr / 0.55, 0.0, 1.0);
		float g = (detail_notile ? tri_r_nt(detail_albedo, pp_d, aw, nt_n, nt_m)
			: tri_r(detail_albedo, pp_d, aw)) - 0.5;           // coarse grain (parallaxed)
		if (d2s > 0.02) {
			g += ((detail_notile ? tri_r_nt(detail_albedo2, p2, aw, nt_n, nt_m)
				: tri_r(detail_albedo2, p2, aw)) - 0.5) * d2s * 0.7;
		}
		// Strong on bare rock, gentle on vegetation, near-off on snow; the moon's
		// regolith gets a uniform fine speckle everywhere (not just slopes).
		float amt = mix(0.15, 0.45, rockiness) * (1.0 - 0.7 * snow) * fade;
		if (rock_world) {
			amt = max(amt, 0.34 * fade);
		}
		col *= 1.0 + g * amt;
		rough = clamp(rough - g * 0.20 * fade, 0.0, 1.0);
		// Cavity AO: pits read as occluded (less ambient), raised areas full.
		cavity = clamp(0.72 + g * 1.1 * fade, 0.45, 1.0);
	}

	ALBEDO = col * (0.85 + 0.30 * macro);
	ROUGHNESS = rough;

	// Always set NORMAL from wn (which carries the baked relief at distance); add the
	// metre-scale detail perturbation only near (dstr). Before, NORMAL was set ONLY
	// near, so distant terrain fell back to the flat coarse mesh normal.
	vec3 n_final = wn;
	if (dstr > 0.004) {
		vec2 pert = detail_notile ? tri_n_nt(detail_normal, pp_d, aw, nt_n, nt_m)
			: tri_n(detail_normal, pp_d, aw);
		if (d2s > 0.02) {
			pert += (detail_notile ? tri_n_nt(detail_normal2, p2, aw, nt_n, nt_m)
				: tri_n(detail_normal2, p2, aw)) * d2s * 0.8;
		}
		vec3 up_ref = abs(wn.y) < 0.92 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
		vec3 tgt = normalize(cross(wn, up_ref));
		vec3 btg = cross(wn, tgt);
		n_final = normalize(wn + (tgt * pert.x + btg * pert.y) * dstr);
	}
	NORMAL = normalize(mat3(VIEW_MATRIX) * n_final);

	// Ambient as cheap "fake GI" (engine GI can't reach this ambient_light_disabled
	// surface): a sky-dome term, faintly sun-tinted toward the sun; a warm ground
	// bounce filling shaded slopes; and the cavity AO darkening crevices. Kept low
	// on the day side so the sun + rock + cloud shadows still read with contrast.
	float day = smoothstep(-0.12, 0.18, dot(dir, sun_dir));
	float upf = clamp(dot(n, dir), 0.0, 1.0);                  // 1 = faces sky, 0 = vertical
	float sunward = clamp(dot(dir, sun_dir), 0.0, 1.0);
	vec3 sky_amb = mix(vec3(0.030, 0.040, 0.058), vec3(0.058, 0.052, 0.044), sunward * 0.6);
	vec3 amb = mix(vec3(0.004, 0.005, 0.010), sky_amb, day);
	vec3 bounce = vec3(0.020, 0.016, 0.010) * day * (1.0 - upf);  // warm up-from-ground fill
	EMISSION = ALBEDO * (amb * (0.45 + 0.55 * upf) + bounce) * cavity;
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
	// Roughness-driven specular + Fresnel so wet rock / streams / snow catch the
	// sun (terrain was pure Lambert). Near-zero on dry rough ground (ROUGHNESS
	// ~0.9), strongest where ROUGHNESS is low (wet/ice/water lines).
	float ndv = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	vec3 hv = normalize(LIGHT + VIEW);
	float ndh = clamp(dot(NORMAL, hv), 0.0, 1.0);
	float shin = mix(8.0, 220.0, (1.0 - ROUGHNESS) * (1.0 - ROUGHNESS));
	float fres = 0.04 + 0.96 * pow(1.0 - ndv, 5.0);
	float spec = pow(ndh, shin) * fres * (1.0 - ROUGHNESS) * ndl * ATTENUATION * geo * csh;
	SPECULAR_LIGHT += LIGHT_COLOR * warm * spec * spec_strength;
}
