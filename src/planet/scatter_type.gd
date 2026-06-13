@tool
class_name ScatterType
extends Resource
## One kind of surface-scatter object (grass / rock / boulder). Placement and
## look are data-driven; the builder (scatter_builder.gd) reads these to seed a
## per-chunk MultiMesh. `mesh` null → Planet supplies a procedural mesh for the
## kind. Editable in the Inspector via ScatterSettings on PlanetConfig.

enum Kind { GRASS, ROCK, BOULDER }

@export var kind: Kind = Kind.GRASS
@export var enabled: bool = true
## Instances on a chunk AT min_depth; deeper chunks get fewer each (area-scaled)
## so total ground density stays constant and nothing pops when a chunk splits.
@export var density: float = 110.0
## Only scatter on chunks at this LOD depth or deeper (so scatter exists only
## near the camera). Grass deepest/closest, boulders a level shallower/further.
@export var min_depth: int = 9
@export var size: Vector2 = Vector2(0.7, 1.3)   # min/max uniform scale
@export var color: Color = Color(0.30, 0.46, 0.18)
@export var color_jitter: float = 0.12          # per-instance hue/brightness spread
@export var mesh: Mesh                           # null → procedural for this kind
