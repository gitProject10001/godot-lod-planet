// Atmosphere pass 2/2: additive single-scattering IN-SCATTER (Rayleigh +
// Mie), raymarched on an inverted shell mesh so it works identically from
// the ground, during ascent and from deep space — the altitude "transition"
// is just the camera moving through the medium, no blending states.
// Pass 1 (atmosphere_extinction.gdshader, blend_mul) has already applied
// per-channel transmittance to everything behind this shell; render_priority
// orders ocean < clouds < extinction < inscatter.
shader_type spatial;
render_mode unshaded, blend_add, cull_front, depth_draw_never, depth_test_disabled;

global uniform vec3 sun_dir;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform float planet_radius = 6000.0;
uniform float atmo_radius = 7600.0;
uniform float h_rayleigh = 320.0;
uniform float h_mie = 110.0;
// Note: NOT straight Earth values rescaled to the compressed scale height —
// that gives brutal ground-level haze on a small planet. Reduced extinction,
// compensated by a brighter sun, keeps the sky blue while letting you see
// mountains a few km away.
uniform vec3 beta_ray = vec3(0.000023, 0.000054, 0.000132);
uniform float beta_mie = 0.00005;
uniform vec3 beta_ozone = vec3(0.000030, 0.000085, 0.000004);
uniform float mie_g = 0.76;
uniform float sun_intensity = 50.0;

const int STEPS = 24;
const int LIGHT_STEPS = 6;

varying vec3 v_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

// Returns entry/exit distances along the ray; (1e12, -1e12) on miss.
vec2 ray_sphere(vec3 ro, vec3 rd, float r) {
	float b = dot(ro, rd);
	float c = dot(ro, ro) - r * r;
	float disc = b * b - c;
	if (disc < 0.0) {
		return vec2(1e12, -1e12);
	}
	float s = sqrt(disc);
	return vec2(-b - s, -b + s);
}

float ozone_band(float h) {
	float atmo_h = atmo_radius - planet_radius;
	return max(1.0 - abs(h - atmo_h * 0.35) / (atmo_h * 0.30), 0.0);
}

bool light_optical(vec3 p, out float lr, out float lm, out float lo) {
	lr = 0.0;
	lm = 0.0;
	lo = 0.0;
	vec2 tp = ray_sphere(p, sun_dir, planet_radius * 0.999);
	if (tp.y > tp.x && tp.y > 0.0 && tp.x > 0.0) {
		return false; // sun below the local horizon: sample is shadowed
	}
	vec2 ta = ray_sphere(p, sun_dir, atmo_radius);
	float seg = max(ta.y, 0.0) / float(LIGHT_STEPS);
	float t = seg * 0.5;
	for (int i = 0; i < LIGHT_STEPS; i++) {
		vec3 q = p + sun_dir * t;
		float h = max(length(q) - planet_radius, 0.0);
		lr += exp(-h / h_rayleigh) * seg;
		lm += exp(-h / h_mie) * seg;
		lo += ozone_band(h) * seg;
		t += seg;
	}
	return true;
}

float ign(vec2 px) {
	return fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
}

void fragment() {
	vec3 center = NODE_POSITION_WORLD;
	vec3 ro = CAMERA_POSITION_WORLD - center;
	vec3 rd = normalize(v_world - CAMERA_POSITION_WORLD);

	vec2 t_atm = ray_sphere(ro, rd, atmo_radius);
	float t0 = max(t_atm.x, 0.0);
	float t1 = t_atm.y;

	// Stop at scene geometry (terrain, ship...).
	float draw = texture(depth_texture, SCREEN_UV).x;
	if (draw > 1e-6) {
		vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, draw);
		vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		vp.xyz /= vp.w;
		t1 = min(t1, length(vp.xyz));
	}
	// Safety: never march into the solid planet (covers ocean pixels, which
	// don't write depth, and momentary chunk-load gaps).
	vec2 t_pl = ray_sphere(ro, rd, planet_radius);
	if (t_pl.x > 0.0) {
		t1 = min(t1, t_pl.x);
	}
	if (t1 <= t0) {
		discard;
	}

	float seg = (t1 - t0) / float(STEPS);
	float t = t0 + seg * (0.3 + 0.4 * ign(FRAGCOORD.xy));
	float od_r = 0.0;
	float od_m = 0.0;
	float od_o = 0.0;
	vec3 sum_r = vec3(0.0);
	vec3 sum_m = vec3(0.0);
	float bme = beta_mie * 1.1;

	for (int i = 0; i < STEPS; i++) {
		vec3 p = ro + rd * t;
		float h = max(length(p) - planet_radius, 0.0);
		float dr = exp(-h / h_rayleigh) * seg;
		float dm = exp(-h / h_mie) * seg;
		od_r += dr;
		od_m += dm;
		od_o += ozone_band(h) * seg;
		float lr;
		float lm;
		float lo;
		if (light_optical(p, lr, lm, lo)) {
			vec3 tau = beta_ray * (od_r + lr) + vec3(bme * (od_m + lm))
				+ beta_ozone * (od_o + lo);
			vec3 tr = exp(-tau);
			sum_r += tr * dr;
			sum_m += tr * dm;
		}
		t += seg;
	}

	float mu = dot(rd, sun_dir);
	float pr = 3.0 / (16.0 * PI) * (1.0 + mu * mu);
	float g2 = mie_g * mie_g;
	float pm = 3.0 / (8.0 * PI) * ((1.0 - g2) * (1.0 + mu * mu))
		/ ((2.0 + g2) * pow(1.0 + g2 - 2.0 * mie_g * mu, 1.5));

	vec3 inscatter = (sum_r * beta_ray * pr + vec3(beta_mie) * sum_m * pm) * sun_intensity;
	ALBEDO = min(inscatter, vec3(40.0));
	ALPHA = 1.0;
}
