// Far view of the asteroid ring: a flat banded annulus (ringlets + a Cassini
// gap) in the gas giant's equatorial plane. It FADES OUT near the camera, where
// the streamed real-asteroid field (ring_field.gd) takes over, so you never see
// the flat disc and the rocks at the same place. Translucent, two-sided, emits
// a little so the night side of the ring still reads.
shader_type spatial;
render_mode blend_mix, cull_disabled, unshaded, depth_draw_never, shadows_disabled;

uniform float ring_inner = 35000.0;
uniform float ring_outer = 60000.0;
uniform float near_fade = 9000.0;     // disc gone within this of the camera

varying vec3 v_local;
varying vec3 v_world;

float h11(float n) {
	return fract(sin(n * 12.9898) * 43758.5453);
}

void vertex() {
	v_local = VERTEX;
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float rad = length(v_local.xz);
	float t = (rad - ring_inner) / (ring_outer - ring_inner);
	if (t < 0.0 || t > 1.0) {
		discard;
	}
	// Layered ringlets by radius (broad + fine) plus per-band brightness jitter.
	float med = 0.5 + 0.5 * sin(rad * 0.00040 + 1.3);
	float fine = 0.5 + 0.5 * sin(rad * 0.00160);
	float n = h11(floor(rad * 0.02));
	float dens = clamp(0.30 + 0.55 * fine * med + 0.30 * n, 0.0, 1.0);
	// Cassini-style gap a bit past the middle.
	float cg = (t - 0.55) / 0.04;
	dens *= 1.0 - 0.9 * exp(-cg * cg);
	// Soft inner/outer edges.
	dens *= smoothstep(0.0, 0.03, t) * (1.0 - smoothstep(0.93, 1.0, t));

	// Hand off to the real asteroid instances near the camera.
	float cam_d = distance(CAMERA_POSITION_WORLD, v_world);
	dens *= smoothstep(near_fade * 0.5, near_fade, cam_d);

	// In-plane vs face-on: flying THROUGH the ring you view the flat sheet
	// edge-on, where it collapses to a harsh bright line that clashes with the
	// real 3D asteroids — so dim it near the plane and let the instances carry
	// the look; from high above (orbit) show the full bright Saturn ring.
	vec3 center = MODEL_MATRIX[3].xyz;
	vec3 rnorm = normalize(MODEL_MATRIX[1].xyz);
	float cam_h = abs(dot(CAMERA_POSITION_WORLD - center, rnorm));
	dens *= mix(0.16, 1.0, smoothstep(2500.0, 32000.0, cam_h));

	vec3 col = mix(vec3(0.50, 0.47, 0.43), vec3(0.86, 0.83, 0.77), med);
	ALBEDO = col;
	EMISSION = col * 0.18;
	ALPHA = clamp(dens, 0.0, 1.0) * 0.85;
}
