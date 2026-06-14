@tool
class_name ScatterSettings
extends Resource
## Surface scatter config: a list of ScatterType entries (grass, rock,
## boulder) plus a global density multiplier. Assign on PlanetConfig.scatter;
## null → ScatterSettings.make_default(). The VR preset lowers density_scale.

@export var density_scale: float = 1.0
@export var types: Array[ScatterType] = []


static func make_default() -> ScatterSettings:
	var s := ScatterSettings.new()

	# Grass: near-field only (tiny, invisible far) — one detail level.
	var grass := ScatterType.new()
	grass.kind = ScatterType.Kind.GRASS
	grass.spacing = 1.4
	grass.far_depth = 8
	grass.detail_depth = 8
	grass.size = Vector2(0.55, 1.25)
	grass.color = Color(0.27, 0.43, 0.16)
	grass.color_jitter = 0.16

	# "Rock" covers pebbles → small rocks via a wide size range. Carried one LOD
	# level out (far_depth 7) as low-poly so it's built well before the camera
	# arrives; swaps to high-poly only up close (detail_depth 9).
	var rock := ScatterType.new()
	rock.kind = ScatterType.Kind.ROCK
	rock.spacing = 3.0
	rock.far_depth = 7
	rock.detail_depth = 9
	rock.size = Vector2(0.14, 0.72)
	rock.color = Color(0.40, 0.36, 0.31)
	rock.color_jitter = 0.14

	# Boulders are the hero of the far LOD: sparse, big, carried far out
	# (far_depth 6 ≈ 700 m) so they never pop at speed; high-poly within ~190 m.
	var boulder := ScatterType.new()
	boulder.kind = ScatterType.Kind.BOULDER
	boulder.spacing = 11.0
	boulder.far_depth = 6
	boulder.detail_depth = 8
	boulder.size = Vector2(1.3, 3.4)
	boulder.color = Color(0.38, 0.34, 0.30)
	boulder.color_jitter = 0.12

	s.types = [grass, rock, boulder]
	return s
