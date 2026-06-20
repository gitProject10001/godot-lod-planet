// Subtle always-on cinematic vignette: a black overlay whose alpha rises toward
// the corners, framing the image. Kept gentle (max ~0.22) so it reads as polish,
// not a dark tunnel. On a CanvasLayer under the HUD.
shader_type canvas_item;

void fragment() {
	float d = length(SCREEN_UV - 0.5);          // 0 centre -> ~0.7 corner
	float a = smoothstep(0.34, 0.72, d) * 0.22; // clear centre -> dark corners
	COLOR = vec4(0.0, 0.0, 0.0, a);
}
