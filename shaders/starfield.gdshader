// Deep-space backdrop: procedural stars, a faint galactic band and the sun
// disc. The blue daytime sky is NOT here — it comes from the atmosphere
// shell blending over this, which is what makes the space transition free.
shader_type sky;

vec3 hash33(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yxx) * p.zyx);
}

void sky() {
	vec3 d = EYEDIR;
	vec3 col = vec3(0.002, 0.003, 0.006);

	// Two layers of point stars on cube-grid cells. Only a small fraction of
	// cells host a visible star (steep pow), and brightness stays modest so
	// daytime atmosphere inscatter washes them out, as in reality.
	for (int layer = 0; layer < 2; layer++) {
		float scale = 90.0 + 110.0 * float(layer);
		vec3 cell = floor(d * scale);
		vec3 h = hash33(cell + float(layer) * 17.17);
		vec3 star_dir = normalize((cell + 0.5 + (h - 0.5) * 0.8) / scale);
		float dist = length(d - star_dir);
		float bright = pow(h.z, 42.0) * 1.5;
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

	COLOR = col;
}
