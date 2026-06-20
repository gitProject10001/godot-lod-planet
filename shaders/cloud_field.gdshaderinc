// Shared cloud-field helpers so the volumetric cloud shader (clouds.gdshader)
// and the terrain's cloud-shadow term (terrain.gdshader) read the SAME
// low-frequency coverage — the shadows on the ground then line up with the
// clouds overhead. Only the big scales live here (planetary zonal weather + the
// broad base shape); the per-cloud cells/detail/profile stay in clouds.gdshader
// (they're vertical/edge detail that a soft ground shadow doesn't need).
//
// NOTE: this include is compiled into BOTH shaders, so no parameter may share a
// name with a uniform/global in either file (Godot treats that as a
// redefinition). Hence the terse param names (ntex, windv, sundir, ...).

float cf_remap01(float v, float lo, float hi) {
	return clamp((v - lo) / max(hi - lo, 1e-4), 0.0, 1.0);
}

// Planetary weather coverage at planet-centred point wp: a deterministic zonal
// climate (cloudy ITCZ, clear subtropics, mid-latitude storm tracks; pole =
// world Y since the planet isn't spun) warped into wavy fronts and gated by
// large drifting weather systems. Returns ~0.12..1.3.
float cloud_weather(sampler3D ntex, vec3 wp, vec3 windv, float t) {
	vec3 dirp = normalize(wp);
	vec3 drift = windv * t;
	vec3 wrp = texture(ntex, dirp * 1.15 + vec3(0.371)).rgb - 0.5;
	float a = abs(asin(clamp(dirp.y, -1.0, 1.0)) + wrp.y * 0.45);
	float e0 = a / 0.22;
	float e1 = (a - 0.48) / 0.16;
	float e2 = (a - 0.92) / 0.25;
	float zonal = clamp(0.42
		+ 0.70 * exp(-e0 * e0)                  // ITCZ band, cloudy
		- 0.50 * exp(-e1 * e1)                  // subtropical clear ("deserts")
		+ 0.55 * exp(-e2 * e2)                  // mid-latitude storm track
		- 0.35 * smoothstep(1.2, 1.45, a), 0.12, 1.3);
	float systems = texture(ntex, dirp * 1.2 + wrp * 0.8 - drift * 3e-5).r;
	return zonal * (0.55 + 0.9 * smoothstep(0.25, 0.75, systems));
}

// Soft cloud shadow on the ground. From a planet-centred surface point, step
// along the sun ray to the cloud mid-shell and sample the low-frequency cloud
// presence there. Returns a sunlight multiplier: 1.0 = full sun, down to
// (1 - strn) under the thickest cloud. A single sample (not a full march) keeps
// it cheap and the shadow naturally soft.
float cloud_ground_shadow(sampler3D ntex, vec3 psurf, vec3 sundir,
		float shellmid, float cov, float sfreq, float wstr,
		vec3 windv, float t, float strn) {
	float b = dot(psurf, sundir);
	float disc = b * b - (dot(psurf, psurf) - shellmid * shellmid);
	if (disc < 0.0) {
		return 1.0;                       // sun ray never reaches the shell
	}
	float tt = -b + sqrt(disc);           // crossing toward the sun
	if (tt < 0.0) {
		return 1.0;
	}
	vec3 cp = psurf + sundir * tt;
	float weather = cloud_weather(ntex, cp, windv, t);
	float cova = cov * mix(1.0, weather, wstr);
	float base = texture(ntex, (cp + windv * t) * sfreq).r;
	float d = cf_remap01(base, 1.0 - cova, 1.0);   // broad cloud footprint 0..1
	return 1.0 - strn * smoothstep(0.05, 0.55, d);
}
