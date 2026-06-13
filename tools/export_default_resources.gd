extends SceneTree
## One-shot: write the default editable assets from the proven CODE defaults,
## so the shipped .tres reproduce the current game exactly. Run once; commit
## the results; re-run only if the code defaults change.
##   godot --headless --path . --script tools/export_default_resources.gd

func _init() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://data/clouds"))
	var cfg := PlanetConfig.new()

	# Terrain noise set (separate asset, referenced by the planet config).
	var ns := TerrainNoiseSet.make_default(cfg.terrain_seed)
	_save(ns, "res://data/default_terrain_noise.tres")

	# Cloud layer library — all genera as .tres for composing skies.
	var cloud_assets := {}
	for genus in CloudPresets.ORDER:
		var cl := CloudPresets.to_resource(genus)
		var path := "res://data/clouds/%s.tres" % genus
		_save(cl, path)
		cloud_assets[genus] = cl

	# Surface scatter defaults (grass/rock/boulder).
	_save(ScatterSettings.make_default(), "res://data/default_scatter.tres")

	# Default planet config: reference the noise set + the shipped two-deck
	# sky (overcast low + thin cirrus high, matching the runtime fallback).
	cfg.noise = ResourceLoader.load("res://data/default_terrain_noise.tres")
	cfg.scatter = ResourceLoader.load("res://data/default_scatter.tres")
	var overcast: CloudLayer = ResourceLoader.load("res://data/clouds/overcast.tres")
	var cirrus := CloudPresets.to_resource("cirrus", {"coverage": 0.42})
	cfg.cloud_layers = [overcast, cirrus] as Array[CloudLayer]
	_save(cfg, "res://data/default_planet.tres")

	print("[export] done")
	quit(0)


func _save(res: Resource, path: String) -> void:
	res.take_over_path(path)
	var err := ResourceSaver.save(res, path)
	print("[export] %s (err=%d)" % [path, err])
