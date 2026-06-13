@tool
class_name TerrainNoiseSet
extends Resource
## All the noise fields that shape the terrain, exposed as editable
## FastNoiseLite resources (each has a live preview thumbnail in the
## Inspector). Assign a saved .tres to PlanetConfig.noise to author terrain
## visually; leave it null and the generator builds make_default() instead.
##
## ⚠ DANGER KNOBS — the terrain went through a long spike-bug hunt. Two
## relationships are fragile; break them and the needle-spikes return:
##  • continent / belts DOMAIN WARP: keep amplitude * frequency * 2π well
##    under 1 (continent product ≈ 0.77 at the shipped values) and leave
##    domain_warp_fractal_type = NONE. A folding warp makes caustic creases
##    at every scale — the original "spikes everywhere" bug.
##  • rock layer must stay FRACTAL_FBM, never RIDGED (ridged = V-crease teeth).
## After any edit, verify in the terrain lab (scenes/lab.tscn) stage by stage.

@export var continent: FastNoiseLite
@export var mountain: FastNoiseLite
@export var belts: FastNoiseLite
@export var hills: FastNoiseLite
@export var rivers: FastNoiseLite
@export var lakes: FastNoiseLite
@export var drain_major: FastNoiseLite
@export var drain_minor: FastNoiseLite
@export var micro: FastNoiseLite
@export var rock: FastNoiseLite
@export var boulder: FastNoiseLite
@export var crag: FastNoiseLite
@export var litho: FastNoiseLite


## Build the proven default noise stack (seeds derived from `s`). This is the
## exact configuration the terrain shipped with — the generated default .tres
## reproduces it, and it is the runtime fallback when PlanetConfig.noise is
## unassigned.
static func make_default(s: int) -> TerrainNoiseSet:
	var ns := TerrainNoiseSet.new()

	# Continent: domain-warped fBm (warp product ~0.77 — near the fold limit).
	ns.continent = FastNoiseLite.new()
	ns.continent.seed = s
	ns.continent.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.continent.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.continent.fractal_octaves = 5
	ns.continent.frequency = 1.0 / 5200.0
	ns.continent.domain_warp_enabled = true
	ns.continent.domain_warp_type = FastNoiseLite.DOMAIN_WARP_SIMPLEX
	ns.continent.domain_warp_amplitude = 430.0
	ns.continent.domain_warp_frequency = 1.0 / 3600.0
	ns.continent.domain_warp_fractal_type = FastNoiseLite.DOMAIN_WARP_FRACTAL_NONE

	# Mountains: ridged, restored crag (4 octaves, gain 0.5, weighted 0.35).
	ns.mountain = FastNoiseLite.new()
	ns.mountain.seed = s + 101
	ns.mountain.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.mountain.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	ns.mountain.fractal_octaves = 4
	ns.mountain.fractal_gain = 0.50
	ns.mountain.fractal_weighted_strength = 0.35
	ns.mountain.frequency = 1.0 / 1500.0

	# Orogenic belts (warped ridged arcs; warp kept well under the fold limit).
	ns.belts = FastNoiseLite.new()
	ns.belts.seed = s + 111
	ns.belts.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.belts.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	ns.belts.fractal_octaves = 2
	ns.belts.frequency = 1.0 / 4200.0
	ns.belts.domain_warp_enabled = true
	ns.belts.domain_warp_type = FastNoiseLite.DOMAIN_WARP_SIMPLEX
	ns.belts.domain_warp_amplitude = 300.0
	ns.belts.domain_warp_frequency = 1.0 / 5000.0
	ns.belts.domain_warp_fractal_type = FastNoiseLite.DOMAIN_WARP_FRACTAL_NONE

	ns.hills = FastNoiseLite.new()
	ns.hills.seed = s + 202
	ns.hills.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.hills.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.hills.fractal_octaves = 4
	ns.hills.frequency = 1.0 / 290.0

	ns.rivers = FastNoiseLite.new()
	ns.rivers.seed = s + 303
	ns.rivers.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.rivers.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.rivers.fractal_octaves = 2
	ns.rivers.frequency = 1.0 / 2600.0

	ns.lakes = FastNoiseLite.new()
	ns.lakes.seed = s + 404
	ns.lakes.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.lakes.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.lakes.fractal_octaves = 2
	ns.lakes.frequency = 1.0 / 3300.0

	ns.drain_major = FastNoiseLite.new()
	ns.drain_major.seed = s + 505
	ns.drain_major.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.drain_major.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.drain_major.fractal_octaves = 3
	ns.drain_major.frequency = 1.0 / 760.0

	ns.drain_minor = FastNoiseLite.new()
	ns.drain_minor.seed = s + 606
	ns.drain_minor.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ns.drain_minor.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.drain_minor.fractal_octaves = 3
	ns.drain_minor.frequency = 1.0 / 270.0

	ns.micro = FastNoiseLite.new()
	ns.micro.seed = s + 707
	ns.micro.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.micro.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.micro.fractal_octaves = 3
	ns.micro.frequency = 1.0 / 55.0

	# Rock: MUST stay FBM (ridged makes V-crease teeth).
	ns.rock = FastNoiseLite.new()
	ns.rock.seed = s + 808
	ns.rock.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.rock.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.rock.fractal_octaves = 3
	ns.rock.frequency = 1.0 / 13.0

	ns.boulder = FastNoiseLite.new()
	ns.boulder.seed = s + 909
	ns.boulder.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.boulder.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.boulder.fractal_octaves = 2
	ns.boulder.frequency = 1.0 / 4.2

	# Localized crag: ridged pinnacles, gated by the lithology mask.
	ns.crag = FastNoiseLite.new()
	ns.crag.seed = s + 1010
	ns.crag.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.crag.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	ns.crag.fractal_octaves = 3
	ns.crag.fractal_gain = 0.45
	ns.crag.frequency = 1.0 / 48.0

	ns.litho = FastNoiseLite.new()
	ns.litho.seed = s + 1111
	ns.litho.noise_type = FastNoiseLite.TYPE_SIMPLEX
	ns.litho.fractal_type = FastNoiseLite.FRACTAL_FBM
	ns.litho.fractal_octaves = 2
	ns.litho.frequency = 1.0 / 1100.0

	return ns
