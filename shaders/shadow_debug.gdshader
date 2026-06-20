// Shadow-visualisation receiver for the shadow lab: renders ONLY the sun's
// shadow attenuation — white where the surface is lit, black where it is in
// shadow (no albedo, no ambient, no N·L). Lets you see, in isolation, exactly
// where cast shadows land on the ground, independent of how a "real" material
// then hides them under albedo/ambient.
shader_type spatial;
render_mode ambient_light_disabled;

void fragment() {
	ALBEDO = vec3(1.0);
	EMISSION = vec3(0.0);
}

void light() {
	// ATTENUATION carries the directional light's shadow term in Godot's
	// custom light(); show it raw.
	DIFFUSE_LIGHT = vec3(ATTENUATION);
}
