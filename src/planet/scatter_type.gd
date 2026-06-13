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
## Metres between instances. Placement is a world-stable jittered grid of this
## spacing, so the SAME instances appear in the same spots regardless of which
## LOD chunk owns them — subdividing a chunk never reshuffles the scatter.
@export var spacing: float = 1.5
## Only scatter on chunks at this LOD depth or deeper (so scatter exists only
## near the camera). Lower = drawn from further out (more lead time, more cost).
@export var min_depth: int = 8
@export var size: Vector2 = Vector2(0.7, 1.3)   # min/max uniform scale
@export var color: Color = Color(0.30, 0.46, 0.18)
@export var color_jitter: float = 0.12          # per-instance hue/brightness spread
@export var mesh: Mesh                           # null → procedural for this kind
