#[compute]
#version 450

// Screen-space crepuscular rays ("god rays").
//
// The only idea borrowed from the ARez / pink-arcana lens-effects addon is the
// radial blur of the depth buffer toward the sun's screen position. Everything
// else here is a self-contained rewrite: no base class, no scene-data UBO, no
// includes — just one storage image, one depth sampler, and a push constant.
//
// For every pixel we march a straight line toward the sun on screen. At each
// step we ask the depth buffer "is this sky (no opaque geometry)?" and sum that
// visibility with a decaying weight. A pixel whose path to the sun runs through
// clear sky ends up bright; a pixel sitting in the screen-shadow of an asteroid,
// mountain, moon or the capital ship ends up dark — so light appears to stream
// AROUND those silhouettes. The result is added on top of the HDR frame (this
// runs post-transparent, pre-tonemap) so AGX + glow roll it off naturally.
//
// Clouds and the flat ring disc use depth_draw_never, so they are treated as
// sky here — by design: the volumetric cloud shader already raymarches its own
// in-scattered shafts, and this pass fills in the hard-surface occluders it
// cannot see.

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform restrict image2D color_image;
layout(set = 0, binding = 1) uniform sampler2D depth_sampler;

layout(push_constant, std430) uniform Params {
	vec4 tint;        // rgb = ray colour, a = overall strength
	vec2 sun_uv;      // sun position in [0,1] screen space
	vec2 resolution;  // viewport size in pixels
	float cone_gate;  // 0..1 angular window (0 = sun off-cone/behind → rays off)
	float density;    // sample spread along the ray toward the sun
	float decay;      // per-step falloff of the accumulated weight
	float weight;     // scales the accumulated visibility
	float exposure;   // final brightness multiplier
	float sample_count;
	float time;       // for per-frame jitter
	float _pad;
} pc;

// Cheap 2x1 hash to jitter the ray start and hide banding between samples.
float hash(vec2 p) {
	return fract(sin(dot(p, vec2(41.0, 289.0))) * 45758.5453);
}

void main() {
	ivec2 coord = ivec2(gl_GlobalInvocationID.xy);
	ivec2 res = ivec2(pc.resolution);
	if (coord.x >= res.x || coord.y >= res.y) {
		return;
	}

	vec4 prev = imageLoad(color_image, coord);

	// Sun off-cone/behind or effect disabled: leave the frame untouched.
	if (pc.cone_gate <= 0.0 || pc.tint.a <= 0.0) {
		imageStore(color_image, coord, prev);
		return;
	}

	vec2 uv = (vec2(coord) + 0.5) / pc.resolution;

	int n = int(pc.sample_count);
	// One step marches a fraction of the way from this pixel toward the sun.
	vec2 step = (uv - pc.sun_uv) * (pc.density / float(n));

	// Jitter the starting point by up to one step so the discrete samples
	// dissolve into smooth shafts instead of visible rings.
	vec2 s = uv - step * hash(uv + fract(pc.time));

	float illum = 0.0;
	float w = 1.0;
	for (int i = 0; i < n; i++) {
		s -= step;
		ivec2 sc = clamp(ivec2(s * pc.resolution), ivec2(0), res - 1);
		// Godot Forward+ uses reverse-Z: background/sky depth is 0.0, so any
		// opaque geometry reads > 0.0 and blocks the ray here.
		float raw = texelFetch(depth_sampler, sc, 0).r;
		illum += float(raw <= 0.0) * w;
		w *= pc.decay;
	}
	illum *= pc.weight / float(n);

	// Concentrate the effect tightly around the sun and its occluder edges so the
	// open sky is left untouched (a wide falloff just washes the whole frame grey).
	float d = distance(uv, pc.sun_uv);
	float falloff = exp(-d * d * 12.0);

	vec3 rays = pc.tint.rgb * (pc.tint.a * pc.exposure * pc.cone_gate * falloff * illum);

	imageStore(color_image, coord, vec4(prev.rgb + rays, prev.a));
}
