extends SceneTree

## Vectorizes every built-in sticker once and saves the result for the
## in-game paint plotter (resources/plotter/sticker_vectors.bin), so the game
## never has to trace a sticker while it plays. Run it through
## tools/plotter/bake_sticker_vectors.sh (bare project, no game autoloads)
## whenever a sticker or resources/plotter/sticker_vector_settings.json changes.
##
## File: var_to_bytes of {sticker id: {size: Vector2, layers: [{color, polygons}]}},
## zstd-compressed (FileAccess.open_compressed).

const STICKER_DIR := "sprites/painting layers/"


func _initialize() -> void:
	var repo := OS.get_environment("STICKER_REPO")
	var out_path: String = OS.get_cmdline_user_args()[0]
	var settings := StickerVectorizer.load_settings_file(repo.path_join("resources/plotter/sticker_vector_settings.json"))
	var names: Array = []
	for f in DirAccess.get_files_at(repo.path_join(STICKER_DIR)):
		if f.ends_with(".png"):
			names.append(f.get_basename())
	names.sort_custom(func(a, b): return a.to_int() < b.to_int())
	var all := {}
	var t0 := Time.get_ticks_msec()
	for id in names:
		var v := StickerVectorizer.new()
		v.apply_settings(StickerVectorizer.settings_for(id, settings))
		var r := v.vectorize(Image.load_from_file(repo.path_join(STICKER_DIR + id + ".png")))
		var layers := []
		for L in r.layers:
			layers.append({"color": L.color, "polygons": L.polygons})
		all[id] = {"size": r.size, "layers": layers}
	var f := FileAccess.open_compressed(out_path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	f.store_var(all)
	f.close()
	print("baked %d stickers in %d s -> %s" % [all.size(), (Time.get_ticks_msec() - t0) / 1000, out_path])
	quit()
