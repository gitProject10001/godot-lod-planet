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
## Shallowest LOD depth that carries this scatter — the FAR edge, drawn with the
## low-poly mesh. Lower = present from further out (built well before the camera
## arrives → no pop-in at speed) but more instances on screen. The fade band is
## derived from this so far instances stay invisibly small until you approach.
@export var far_depth: int = 8
## At this depth or deeper the instance swaps to the high-poly mesh — the NEAR
## detail tier. Between far_depth and detail_depth it uses the low-poly mesh.
## The same world-stable instance refines low→high as the terrain subdivides
## under it (set == far_depth for a single detail level).
@export var detail_depth: int = 8
@export var size: Vector2 = Vector2(0.7, 1.3)   # min/max uniform scale
@export var color: Color = Color(0.30, 0.46, 0.18)
@export var color_jitter: float = 0.12          # per-instance hue/brightness spread
@export var mesh: Mesh                           # near/high-poly; null → procedural
@export var mesh_far: Mesh                       # far/low-poly; null → procedural
