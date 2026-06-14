// Deep-space backdrop: procedural stars, a faint galactic band and the sun
// disc. The blue daytime sky is NOT here — it comes from the atmosphere
// shell blending over this, which is what makes the space transition free.
shader_type sky;

// Relativistic visuals for the space drive (apparent β from the ship's speed).
global uniform float rel_beta;     // 0 = at rest; ~0.85 at full cruise
global uniform vec3 rel_dir;       // world-space heading (unit)

vec3 hash33(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yxx) * p.zyx);
}

void sky() {
	vec3 d = EYEDIR;

	// Relativistic aberration: map the apparent (observed) view direction back
	// to the direction the light was emitted from, then sample the sky there.
	// cos' = (cos - β)/(1 - β cos), angle measured from the heading. The net
	// effect is the star field compressing/streaming toward where you're going.
	float cdot = dot(d, rel_dir);
	if (rel_beta > 0.001) {
		float cp = (cdot - rel_beta) / (1.0 - rel_beta * cdot);
		vec3 perp = d - cdot * rel_dir;
		float pl = length(perp);
		if (pl > 1e-5) {
			d = normalize(cp * rel_dir + sqrt(max(0.0, 1.0 - cp * cp)) * (perp / pl));
		}
	}

	vec3 col = vec3(0.002, 0.003, 0.006);

	// Streak axis: the on-screen tangent at d pointing toward the heading. At
	// speed each star's footprint is stretched along it (∝ β), so the field
	// reads as motion-streaks toward where you're going — the warp rush.
	vec3 toh = rel_dir - dot(rel_dir, d) * d;
	float thl = length(toh);
	toh = (thl > 1e-5) ? toh / thl : vec3(0.0);
	float stretch = 1.0 + rel_beta * 8.0;

	// Two layers of point stars on cube-grid cells. Only a small fraction of
	// cells host a visible star (steep pow), and brightness stays modest so
	// daytime atmosphere inscatter washes them out, as in reality.
	for (int layer = 0; layer < 2; layer++) {
		float scale = 90.0 + 110.0 * float(layer);
		vec3 cell = floor(d * scale);
		vec3 h = hash33(cell + float(layer) * 17.17);
		vec3 star_dir = normalize((cell + 0.5 + (h - 0.5) * 0.8) / scale);
		vec3 off = d - star_dir;                       // small tangent offset
		float al = dot(off, toh);                      // along the streak axis
		float dist = length(vec2(al / stretch, length(off - al * toh)));
		float bright = pow(h.z, 42.0) * 1.5 / sqrt(stretch);
		float s = smoothstep(0.0010, 0.00012, dist) * bright;
		vec3 tint = mix(vec3(0.70, 0.80, 1.00), vec3(1.00, 0.86, 0.70), h.y);
		col += s * tint;
	}

	// Galactic band: low-contrast, small-cell modulation (large hard cells
	// read as blocky curtains against the night side).
	float band = pow(1.0 - abs(dot(d, normalize(vec3(0.22, 0.78, 0.34)))), 3.5);
	float wisp = mix(0.75, 1.0, hash33(floor(d * 28.0)).x);
	col += vec3(0.016, 0.018, 0.030) * band * wisp;

	// Sun disc + halo (HDR; atmosphere extinction dims it near the horizon).
	if (LIGHT0_ENABLED) {
		float c = dot(d, LIGHT0_DIRECTION);
		float disc = smoothstep(0.99962, 0.99985, c);
		float halo = pow(clamp(c, 0.0, 1.0), 850.0);
		col += (disc * 26.0 + halo * 2.4) * vec3(1.0, 0.93, 0.82);
	}

	// Doppler shift + relativistic beaming, by angle to the heading (cdot).
	if (rel_beta > 0.001) {
		float beam = 1.0 / (1.0 - rel_beta * cdot);          // forward brighter
		col *= mix(1.0, beam, 0.6);
		vec3 dop = mix(vec3(1.15, 0.95, 0.80),               // red behind
				vec3(0.82, 0.92, 1.18), 0.5 + 0.5 * cdot);   // blue ahead
		col *= mix(vec3(1.0), dop, rel_beta);
	}

	COLOR = col;
}
