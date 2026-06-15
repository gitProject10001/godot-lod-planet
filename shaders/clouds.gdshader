// Volumetric "fluffy" clouds: raymarched spherical shell between
// shell_inner and shell_outer. Density = seamless 3D fBm base shape,
// coverage-eroded, edge-eroded by inverted Worley detail, with a vertical
// profile (flat bottoms, billowy tops). Lighting = Beer's law march toward
// the sun + Henyey-Greenstein phase (forward silver lining + soft backscatter).
// Drawn before the atmosphere shell, which then applies aerial perspective.
shader_type spatial;
render_mode unshaded, blend_mix, cull_front, depth_draw_never, depth_test_disabled;

global uniform vec3 sun_dir;
global uniform float sun_energy;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler3D noise_base : repeat_enable, filter_linear_mipmap;
uniform sampler3D noise_detail : repeat_enable, filter_linear_mipmap;
uniform float planet_radius = 6000.0;
uniform float shell_inner = 6650.0;
uniform float shell_outer = 7080.0;
uniform float coverage = 0.52;
uniform float density_scale = 0.020;
uniform float shape_freq = 0.00115;
uniform float detail_freq = 0.0072;
uniform float cell_freq = 0.00052;     // cumulus cell clustering scale
uniform vec3 wind = vec3(7.0, 0.0, 5.0);
uniform float light_absorb = 1.0;
uniform float max_march = 12000.0;
// ---- cloud-TYPE recipe knobs (see CloudPresets; defaults = cumulus) ----
uniform float weather_strength = 1.0;  // planetary bands/fronts gating
uniform bool gas_giant = false;        // deep banded opaque gas (no distance fade)
uniform float cell_strength = 1.0;     // cumulus cell clustering amount
uniform float detail_strength = 1.0;   // edge erosion (wispiness)
uniform float streak = 1.0;            // along-wind anisotropy (cirrus >> 1)
uniform vec4 profile = vec4(0.012, 0.075, 0.34, 0.96); // vertical shape

const int STEPS = 54;
const int LSTEPS = 5;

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

float ign(vec2 px) {
	return fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
}

float hg(float mu, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(1.0 + g2 - 2.0 * g * mu, 1.5));
}

float remap01(float v, float lo, float hi) {
	return clamp((v - lo) / max(hi - lo, 1e-4), 0.0, 1.0);
}

// Real cloud fields have structure at three scales: planetary weather
// (zonal bands + swirling frontal systems), mesoscale cumulus clusters
// (cellular, from convection), and per-cloud shape (flat condensation base,
// billowy eroded top). Each level gates the next.
float cloud_density(vec3 p, float lod) {
	float r = length(p);
	float h01 = (r - shell_inner) / (shell_outer - shell_inner);
	if (h01 <= 0.0 || h01 >= 1.0) {
		return 0.0;
	}
	vec3 drift = wind * TIME;
	vec3 dirp = p / r;

	// Gas giant: clean horizontal latitude bands (Saturn stripes) with mild
	// turbulence + one great-spot vortex — NOT the cumulus weather/cell path,
	// whose blob turbulence shreds the bands.
	if (gas_giant) {
		vec3 w = texture(noise_base, dirp * 1.1 + vec3(0.37)).rgb - 0.5;
		float la = asin(clamp(dirp.y, -1.0, 1.0)) + w.x * 0.12;   // wavy bands
		float bands = 0.5 + 0.5 * sin(la * 9.0);                  // broad zones
		bands *= 0.62 + 0.38 * (0.5 + 0.5 * sin(la * 33.0));      // fine sub-bands
		float turb = texture(noise_base, (p + drift * 0.3) * shape_freq * 2.0).r;
		float gas = clamp(bands * 1.18 - 0.12 + (turb - 0.5) * 0.55, 0.0, 1.0);
		float ang = dot(dirp, normalize(vec3(0.62, -0.42, 0.66)));
		gas = max(gas, smoothstep(0.92, 0.99, ang) * 0.9);        // great spot
		float prof = smoothstep(0.0, 0.04, h01) * (1.0 - smoothstep(0.96, 1.0, h01));
		return gas * prof * density_scale * 3.5;
	}

	// --- planetary weather: a deterministic ZONAL CLIMATE (latitude bands)
	// warped into wavy fronts, gated by large weather systems. Pole = world Y
	// (the planet isn't spun, so dirp is world-aligned). |latitude| drives the
	// bands: cloudy equator (ITCZ), clear subtropics (~28°), mid-latitude storm
	// tracks (~55°), thinning to the poles — like a real planet, not flat noise.
	vec3 wrp = texture(noise_base, dirp * 1.15 + vec3(0.371)).rgb - 0.5;
	float a = abs(asin(clamp(dirp.y, -1.0, 1.0)) + wrp.y * 0.45);
	float e0 = a / 0.22;
	float e1 = (a - 0.48) / 0.16;
	float e2 = (a - 0.92) / 0.25;
	float zonal = clamp(0.42
		+ 0.70 * exp(-e0 * e0)                     // ITCZ band, cloudy
		- 0.50 * exp(-e1 * e1)                      // subtropical clear ("deserts")
		+ 0.55 * exp(-e2 * e2)                      // mid-latitude storm track
		- 0.35 * smoothstep(1.2, 1.45, a), 0.12, 1.3);
	// Large weather systems: big clear vs overcast regions drifting through.
	float systems = texture(noise_base, dirp * 1.2 + wrp * 0.8 - drift * 3e-5).r;
	float weather = zonal * (0.55 + 0.9 * smoothstep(0.25, 0.75, systems));
	float cov = coverage * mix(1.0, weather, weather_strength);

	// --- mesoscale: cluster into cumulus cells with clear gaps between.
	// NOTE: drift must be added in METRES before the frequency multiply —
	// adding it in UV space made the cell pattern race ~800x too fast and
	// clouds visibly formed/dissolved within seconds.
	if (cell_strength > 0.001) {
		float cells = texture(noise_detail, (p + drift * 0.4) * cell_freq).r;
		cov *= mix(1.0, 0.45 + 0.75 * smoothstep(0.22, 0.80, cells), cell_strength);
	}
	if (cov <= 0.01) {
		return 0.0;
	}

	// --- per-cloud: vertical profile from the type recipe (flat cumulus
	// bases, thin stratus veils, top-heavy cirrus...)
	float prof = smoothstep(profile.x, profile.y, h01)
		* (1.0 - smoothstep(profile.z, profile.w, h01));
	// Wind-aligned anisotropy: streak >> 1 combs the shape into cirrus
	// filaments by compressing its frequency along the wind direction.
	vec3 ps = p + drift;
	if (streak > 1.001) {
		vec3 wd = normalize(wind + vec3(1e-3));
		ps -= wd * dot(ps, wd) * (1.0 - 1.0 / streak);
	}
	float base = texture(noise_base, ps * shape_freq).r;
	float d = remap01(base * prof, 1.0 - cov, 1.0);
	if (d <= 0.0) {
		return 0.0;
	}
	if (lod < 0.5 && detail_strength > 0.001) {
		// Edge erosion, stronger with height: solid bases, wispy tops.
		float det = texture(noise_detail, (p + drift * 1.6) * detail_freq).r;
		d = remap01(d, (1.0 - det) * mix(0.12, 0.48, h01) * detail_strength, 1.0);
	}
	return d * density_scale * (0.65 + 0.55 * h01);
}

float light_march(vec3 p) {
	float total = max(shell_outer - length(p), 60.0) + 140.0;
	float seg = total / float(LSTEPS);
	float od = 0.0;
	vec3 q = p;
	for (int i = 0; i < LSTEPS; i++) {
		q += sun_dir * seg;
		od += cloud_density(q, 1.0) * seg;
	}
	float beer = exp(-od * light_absorb);
	float powder = 1.0 - exp(-od * light_absorb * 2.2);
	return beer * (0.45 + 0.55 * powder);
}

void fragment() {
	vec3 center = NODE_POSITION_WORLD;
	vec3 ro = CAMERA_POSITION_WORLD - center;
	vec3 rd = normalize(v_world - CAMERA_POSITION_WORLD);

	vec2 to = ray_sphere(ro, rd, shell_outer);
	if (to.y < 0.0) {
		discard;
	}
	float end_g = to.y;
	// Never march through the solid planet (ocean writes no depth).
	vec2 t_pl = ray_sphere(ro, rd, planet_radius);
	if (t_pl.x > 0.0) {
		end_g = min(end_g, t_pl.x);
	}
	// Stop at scene geometry.
	float draw = texture(depth_texture, SCREEN_UV).x;
	if (draw > 1e-6) {
		vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, draw);
		vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		vp.xyz /= vp.w;
		end_g = min(end_g, length(vp.xyz));
	}

	// Shell traversal is up to TWO segments: a grazing ray can dip below
	// the cloud base (clear air), re-enter the band beyond, and cross more
	// clouds before leaving the outer sphere. Dropping that second segment
	// makes distant decks past the cloud horizon vanish ("the ray exits
	// the rendering space and is not counted").
	float a_start = max(to.x, 0.0);
	float a_end = end_g;
	float b_start = 0.0;
	float b_len = 0.0;
	vec2 ti = ray_sphere(ro, rd, shell_inner);
	if (ti.x <= 0.0 && ti.y > 0.0) {
		a_start = max(a_start, ti.y);  // below the base, looking up
	} else if (ti.x > a_start && ti.x < a_end) {
		if (ti.y < end_g) {
			b_start = ti.y;            // band beyond the dip
			b_len = end_g - ti.y;
		}
		a_end = ti.x;                  // band before the dip
	}
	float a_len = max(a_end - a_start, 0.0);
	if (a_len <= 0.0 && b_len <= 0.0) {
		discard;
	}
	float start = a_start;             // for the distance haze fade below
	float len = min(a_len + b_len, max_march);

	float mu = dot(rd, sun_dir);
	float phase = hg(mu, 0.42) * 0.9 + hg(mu, -0.18) * 0.45 + 0.18;
	vec3 sun_col = vec3(1.0, 0.965, 0.90) * (sun_energy * 14.0);

	// Sample distribution keyed on whether the camera is INSIDE the cloud
	// band: inside -> quadratic spacing (fine near the nose; kills the
	// in-layer stipple and clamp seam). Outside -> uniform across the slab.
	// Keying on entry distance instead breaks the "just above the tops"
	// case: the entry is near (-> quadratic) but the clouds are far along
	// the grazing ray, and sparse far samples skip them entirely — distant
	// decks vanish ("the rays don't reach me").
	float rc = length(ro);
	float kq = (1.0 - smoothstep(0.0, 250.0, rc - shell_outer))
		* smoothstep(-250.0, 0.0, rc - shell_inner);
	float jit = ign(FRAGCOORD.xy);
	float trans = 1.0;
	vec3 acc = vec3(0.0);
	float d_prev = 0.0;
	for (int i = 0; i < STEPS; i++) {
		// Full-step jitter: anything less leaves the sampling shells
		// spatially coherent -> visible banding/laminations at grazing
		// angles where steps are widest.
		float f = (float(i) + jit) / float(STEPS);
		float d = len * mix(f, f * f, kq);
		float seg = max(d - d_prev, 1e-3);
		float dm = d - seg * 0.5;      // midpoint in cloud-path space
		d_prev = d;
		// Map combined cloud-path distance onto segment A then segment B
		// (the gap below the base holds no cloud: zero path is exact).
		float t = (dm <= a_len) ? (a_start + dm) : (b_start + (dm - a_len));
		vec3 p = ro + rd * t;
		float den = cloud_density(p, 0.0);
		if (den > 1e-5) {
			vec3 dirp = p / length(p);
			float day = smoothstep(-0.10, 0.16, dot(dirp, sun_dir));
			vec3 warm = mix(vec3(1.0, 0.55, 0.30), vec3(1.0), smoothstep(0.0, 0.28, dot(dirp, sun_dir)));
			vec3 tint = vec3(1.0);
			vec3 amb = mix(vec3(0.002, 0.003, 0.007), vec3(0.10, 0.13, 0.19), day);
			if (gas_giant) {
				// Saturn palette: warm cream / tan / ochre bands by latitude.
				float lat = asin(clamp(dirp.y, -1.0, 1.0));
				tint = mix(vec3(0.74, 0.60, 0.40), vec3(0.95, 0.86, 0.66), 0.5 + 0.5 * sin(lat * 7.0));
				tint = mix(tint, vec3(0.58, 0.41, 0.25), 0.30 * (0.5 + 0.5 * sin(lat * 26.0)));
				amb = mix(vec3(0.02, 0.012, 0.006), vec3(0.16, 0.13, 0.09), day) * tint;
			}
			vec3 li;
			if (gas_giant) {
				// Light the gas as a banded colored SURFACE, not a glowing cloud:
				// the cloud path's ×14 sun blows opaque gas to white and hides the
				// palette. Here a modest sun term keeps the warm bands visible.
				li = tint * (vec3(1.0, 0.95, 0.87) * sun_energy * 1.25 * (light_march(p) * day) + amb);
			} else {
				li = sun_col * warm * light_march(p) * phase * day + amb;
			}
			float step_t = exp(-den * seg * light_absorb);
			acc += li * trans * (1.0 - step_t);
			trans *= step_t;
			if (trans < 0.015) {
				break;
			}
		}
	}

	float alpha = 1.0 - trans;
	// Fade distant cloud decks into the atmosphere haze — but NOT a gas giant,
	// which must stay solid-looking from orbit.
	if (!gas_giant) {
		alpha *= exp(-max(start - 3000.0, 0.0) * 4.5e-5);
	}
	ALBEDO = acc / max(alpha, 1e-4);
	ALPHA = clamp(alpha, 0.0, 1.0);
}
