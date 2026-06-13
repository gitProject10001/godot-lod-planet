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

	var grass := ScatterType.new()
	grass.kind = ScatterType.Kind.GRASS
	grass.density = 150.0
	grass.min_depth = 9
	grass.size = Vector2(0.55, 1.25)
	grass.color = Color(0.27, 0.43, 0.16)
	grass.color_jitter = 0.16

	# "Rock" covers pebbles → small rocks via a wide size range.
	var rock := ScatterType.new()
	rock.kind = ScatterType.Kind.ROCK
	rock.density = 34.0
	rock.min_depth = 9
	rock.size = Vector2(0.14, 0.72)
	rock.color = Color(0.40, 0.36, 0.31)
	rock.color_jitter = 0.14

	var boulder := ScatterType.new()
	boulder.kind = ScatterType.Kind.BOULDER
	boulder.density = 6.0
	boulder.min_depth = 8
	boulder.size = Vector2(1.3, 3.4)
	boulder.color = Color(0.38, 0.34, 0.30)
	boulder.color_jitter = 0.12

	s.types = [grass, rock, boulder]
	return s
