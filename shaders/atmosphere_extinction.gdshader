// Atmosphere pass 1/2: per-channel EXTINCTION (blend_mul).
// Multiplies the framebuffer by exp(-tau) along each pixel's air path, so
// distant terrain, ocean and clouds dim and redden physically (Rayleigh +
// Mie + ozone Chappuis-band absorption). The companion additive shell
// (atmosphere.gdshader) then adds the in-scattered light. Two passes give a
// correct per-wavelength composite that a single alpha blend cannot.
shader_type spatial;
render_mode unshaded, blend_mul, cull_front, depth_draw_never, depth_test_disabled;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform float planet_radius = 6000.0;
uniform float atmo_radius = 7600.0;
uniform float h_rayleigh = 320.0;
uniform float h_mie = 160.0;
uniform vec3 beta_ray = vec3(0.000023, 0.000054, 0.000132);
uniform float beta_mie = 0.00005;
uniform vec3 beta_ozone = vec3(0.000030, 0.000085, 0.000004);

const int STEPS = 16;

varying vec3 v_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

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

void fragment() {
	vec3 center = NODE_POSITION_WORLD;
	vec3 ro = CAMERA_POSITION_WORLD - center;
	vec3 rd = normalize(v_world - CAMERA_POSITION_WORLD);

	vec2 t_atm = ray_sphere(ro, rd, atmo_radius);
	float t0 = max(t_atm.x, 0.0);
	float t1 = t_atm.y;

	float draw = texture(depth_texture, SCREEN_UV).x;
	if (draw > 1e-6) {
		vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, draw);
		vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		vp.xyz /= vp.w;
		t1 = min(t1, length(vp.xyz));
	}
	vec2 t_pl = ray_sphere(ro, rd, planet_radius);
	if (t_pl.x > 0.0) {
		t1 = min(t1, t_pl.x);
	}
	if (t1 <= t0) {
		discard; // multiply by 1
	}

	float seg = (t1 - t0) / float(STEPS);
	float t = t0 + seg * 0.5;
	float od_r = 0.0;
	float od_m = 0.0;
	float od_o = 0.0;
	float atmo_h = atmo_radius - planet_radius;
	for (int i = 0; i < STEPS; i++) {
		vec3 p = ro + rd * t;
		float h = max(length(p) - planet_radius, 0.0);
		od_r += exp(-h / h_rayleigh) * seg;
		od_m += exp(-h / h_mie) * seg;
		// Ozone lives in an elevated band (stratosphere), NOT at ground level
		// — otherwise horizontal ground paths strip green and tint the world
		// magenta. Tent profile peaking at ~35% of the atmosphere height.
		od_o += max(1.0 - abs(h - atmo_h * 0.35) / (atmo_h * 0.30), 0.0) * seg;
		t += seg;
	}
	vec3 tau = beta_ray * od_r + vec3(beta_mie * 1.1 * od_m) + beta_ozone * od_o;
	ALBEDO = exp(-tau);
	ALPHA = 1.0;
}
