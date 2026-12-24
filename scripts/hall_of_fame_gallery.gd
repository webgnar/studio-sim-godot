extends Node3D
class_name HallOfFameGallery
## Spawns the "Hall of Fame" paintings synced from the studio-sim-gallery website.
##
## Build-time only: no runtime network calls. Run the website's
## `scripts/download-hall-of-fame.mjs`, copy the resulting `hall-of-fame/` folder into this
## project as `res://hall_of_fame/` (only `manifest.json` + `.png` files matter now - see
## _load_painting_instance), then attach this script to an empty Node3D wherever the gallery
## should live.
##
## LAYOUT: paintings are auto-flowed along "rails" instead of one marker per painting (the
## manifest can have dozens of mixed square/landscape paintings and keeps growing every re-sync,
## so a 1:1 marker count would mean constant manual upkeep). A rail is a pair of Node3D markers
## in `rail_group`, named "<name>_Start" and "<name>_End", both placed along one wall at hanging
## height. The Start marker's rotation defines which way paintings on that rail face: its local Z
## axis (blue arrow in the editor gizmo) should point INTO the wall the paintings hang on (the
## canvas front is the side facing away from it, the stretcher bars sit on the wall side) — only
## rotate it around the vertical axis, don't tilt it. Rails are visited in name order (natural
## sort, so "Wall2" comes before "Wall10"); each painting's real width is a fixed constant per
## format (square vs landscape is detected from its own PNG's pixel dimensions).
##
## With `spread_evenly` on (default), the collection is shared out across every rail in
## proportion to its length and spaced evenly along each one, so the whole hall is hung
## uniformly and just gets denser as the manifest grows. With it off - or once the collection
## outgrows the walls at `rail_margin` spacing - paintings are packed along the current rail with
## `rail_margin` between them, wrapping to a higher row (up to `max_rows_per_rail`) when a rail
## fills, then moving to the next rail. Anything left over after every rail/row combo is full
## falls back to a flat grid so nothing is silently dropped.
##
## With `shuffle_on_load` on (default), the hanging order is shuffled every time the scene loads,
## so the paintings swap spots between play sessions. Nothing is saved: the hall is rebuilt from
## the manifest on every load, and the paintings are dynamic (not part of the lightmap bake), so
## moving them needs no re-bake.

const HALL_OF_FAME_DIR := "res://hall_of_fame/"
const MANIFEST_PATH := HALL_OF_FAME_DIR + "manifest.json"
const GROUP_SPAWNED := "hall_of_fame_painting"

## Shared display meshes - every painting is always one of exactly two sizes (PaintingExporter.gd
## only ever exports 3x3 or 5x3 canvases), so one scene per format is reused for every painting
## instead of importing a unique .glb per painting. Texture is applied at runtime (see
## _load_painting_instance) instead of being baked in.
const _SQUARE_SCENE: PackedScene = preload("res://scenes/HallOfFameDisplayPainting.tscn")
const _LANDSCAPE_SCENE: PackedScene = preload("res://scenes/HallOfFameDisplayPainting5x3.tscn")
const SQUARE_CANVAS_SIZE := Vector2(3, 3)
const LANDSCAPE_CANVAS_SIZE := Vector2(5, 3)

## Shuffle which spot each painting hangs in every time the scene loads.
@export var shuffle_on_load: bool = true
## How many shuffles to try before giving up and keeping the manifest order. Mixed square and
## landscape widths mean some orders crowd a rail (spread fails) or overflow onto the fallback
## grid; a shuffle is only used if it lays out at least as cleanly as the manifest order does.
@export var shuffle_attempts: int = 20

## Group shared by every rail's Start/End marker pair.
@export var rail_group: String = "hall_of_fame_rail"

## Gap left between adjacent paintings along a rail, in meters (the minimum gap when spreading).
@export var rail_margin: float = 0.25
## Spread paintings evenly over every rail instead of filling rails one after another.
@export var spread_evenly: bool = true
## Each load hangs only as many of the (shuffled) paintings as fit spread evenly with at least this
## gap, in meters, between neighbours. The rest sit out this load and get their turn on later
## loads, so the hall never gets crowded however many paintings are hearted. 0 = hang them all.
@export var hang_gap: float = 4.0
## How many rows a single rail can stack before overflow moves on to the next rail (packed
## layout only).
@export var max_rows_per_rail: int = 1
## Vertical center-to-center gap between stacked rows on the same rail.
@export var row_spacing: float = 1.3

## Fallback grid, used only for paintings that don't fit any rail (or when no rails exist yet).
@export var grid_columns: int = 6
@export var grid_spacing: Vector2 = Vector2(2.0, 1.6)
@export var grid_origin: Vector3 = Vector3.ZERO
@export var grid_facing_dir: Vector3 = Vector3.BACK

## Uniform scale applied to each spawned painting on top of whatever the .glb import gives it.
@export var painting_scale: float = 1.0
## Used only if a painting's canvas mesh can't be found/measured.
@export var default_canvas_size: Vector2 = Vector2(3, 3)

## Label3D shown under each painting with title / artist / statement.
@export var show_labels: bool = true ## off = no label at all
@export var label_font_size: int = 32
@export var label_forward_offset: float = 0.05 ## how far off the wall, along the painting's normal
@export var label_drop: float = 0.3 ## extra gap below the painting's own bottom edge
@export var show_artist_info: bool = false ## off = title only; on = title + artist + statement
@export var label_max_statement_chars: int = 160

var _current_rail: int = 0


func _ready() -> void:
	_clear_previous_spawns()

	var manifest := _load_manifest()
	if manifest.is_empty():
		return

	var rails := _collect_rails()
	if rails.is_empty():
		push_warning("HallOfFameGallery: no '%s' Start/End marker pairs found - using the fallback grid for all %d painting(s)" % [rail_group, manifest.size()])

	# Load everything first - spreading needs every painting's width before placing any of them.
	var paintings: Array[Dictionary] = []
	for i in manifest.size():
		var entry: Variant = manifest[i]
		if typeof(entry) != TYPE_DICTIONARY:
			push_warning("HallOfFameGallery: skipping non-object manifest entry at index %d" % i)
			continue

		var instance := _load_painting_instance(entry)
		if instance == null:
			continue

		var size := _measure_canvas_size(instance) * painting_scale
		paintings.append({"instance": instance, "entry": entry, "width": size.x, "height": size.y})

	var placements: Array = []
	if hang_gap > 0.0 and spread_evenly and not rails.is_empty() and paintings.size() > 0:
		paintings = _pick_paintings_to_hang(rails, paintings)
		placements = _layout(rails, paintings)
	else:
		placements = _layout(rails, paintings)
		if shuffle_on_load and paintings.size() > 1:
			# Prefer the first shuffle that spreads evenly. Only if none of the attempts do, fall back
			# to the first one that lays out at least as cleanly as the manifest order (with a big
			# mixed-width collection about half of all shuffles only pack end to end, which bunches the
			# paintings onto the first walls and leaves the last ones bare).
			var baseline := _layout_quality(rails, placements)
			var fallback_paintings: Array[Dictionary] = []
			var fallback_placements: Array = []
			var found_spread := false
			for _attempt in maxi(shuffle_attempts, 1):
				var shuffled: Array[Dictionary] = paintings.duplicate()
				shuffled.shuffle()
				var shuffled_placements := _layout(rails, shuffled)
				var quality := _layout_quality(rails, shuffled_placements)
				if quality == 2:
					paintings = shuffled
					placements = shuffled_placements
					found_spread = true
					break
				if quality >= baseline and fallback_paintings.is_empty():
					fallback_paintings = shuffled
					fallback_placements = shuffled_placements
			if not found_spread and not fallback_paintings.is_empty():
				paintings = fallback_paintings
				placements = fallback_placements

	var grid_index := 0
	var overflow_count := 0

	for i in paintings.size():
		var placement: Dictionary = placements[i]
		if placement.is_empty():
			if not rails.is_empty():
				overflow_count += 1
			placement = {
				"position": _grid_position(grid_index),
				"wall_dir": global_transform.basis * Vector3.RIGHT,
				"facing": global_transform.basis * grid_facing_dir,
			}
			grid_index += 1

		_finalize_painting(paintings[i]["instance"], paintings[i]["entry"], placement, paintings[i]["height"])

	if overflow_count > 0:
		push_warning("HallOfFameGallery: %d painting(s) didn't fit any rail row, placed on the fallback grid instead" % overflow_count)

	print("HallOfFameGallery: spawned %d painting(s) from %s" % [paintings.size(), MANIFEST_PATH])


func _load_manifest() -> Array:
	if not FileAccess.file_exists(MANIFEST_PATH):
		push_warning("HallOfFameGallery: no manifest at %s - sync and copy hall-of-fame/ into the project first (see the Hall of Fame notes)" % MANIFEST_PATH)
		return []

	var file := FileAccess.open(MANIFEST_PATH, FileAccess.READ)
	if not file:
		push_error("HallOfFameGallery: failed to open manifest: %s" % MANIFEST_PATH)
		return []

	var text := file.get_as_text()
	file.close()

	var json := JSON.new()
	var error := json.parse(text)
	if error != OK:
		push_error("HallOfFameGallery: failed to parse manifest JSON (%s)" % json.get_error_message())
		return []

	if typeof(json.data) != TYPE_ARRAY:
		push_error("HallOfFameGallery: manifest.json should be a top-level array of paintings")
		return []

	return json.data


# --- RAILS ---

func _layout(rails: Array[Dictionary], paintings: Array[Dictionary]) -> Array:
	var placements: Array = []
	if spread_evenly and not rails.is_empty():
		placements = _spread_across_rails(rails, paintings)
	if placements.is_empty():
		placements = _pack_rails(rails, paintings)
	return placements


## 2 = spread evenly (when spread_evenly is on), 1 = everything on a rail, 0 = some on the grid.
func _layout_quality(rails: Array[Dictionary], placements: Array) -> int:
	for placement in placements:
		if placement.is_empty():
			return 0
	if spread_evenly and not rails.is_empty() and placements.size() > 0 and placements[0].get("spread", false):
		return 2
	return 1


func _collect_rails() -> Array[Dictionary]:
	var rails: Array[Dictionary] = []
	if rail_group.is_empty() or not is_inside_tree():
		return rails

	var starts := {}
	var ends := {}
	for node in get_tree().get_nodes_in_group(rail_group):
		if not (node is Node3D):
			continue
		var n: String = node.name
		if n.ends_with("_Start"):
			starts[n.trim_suffix("_Start")] = node
		elif n.ends_with("_End"):
			ends[n.trim_suffix("_End")] = node
		else:
			push_warning("HallOfFameGallery: rail marker '%s' doesn't end in _Start/_End, ignoring" % n)

	var keys := starts.keys()
	keys.sort_custom(func(a, b): return String(a).naturalnocasecmp_to(String(b)) < 0)

	for key in keys:
		if not ends.has(key):
			push_warning("HallOfFameGallery: rail '%s' has a Start marker but no matching End marker, skipping" % key)
			continue
		var start_node: Node3D = starts[key]
		var end_node: Node3D = ends[key]
		var start_pos := start_node.global_position
		var end_pos := end_node.global_position
		var length := start_pos.distance_to(end_pos)
		if length < 0.01:
			push_warning("HallOfFameGallery: rail '%s' has zero length, skipping" % key)
			continue

		var wall_dir := (end_pos - start_pos) / length
		var facing := start_node.global_transform.basis.z.normalized()

		# If the Start marker's blue (Z) axis points along the wall instead of away from it, the
		# standing-transform math below degenerates to an all-zero basis - no crash, no warning,
		# the painting just silently collapses to a point. Catch it here instead so it's obvious.
		if absf(facing.dot(wall_dir)) > 0.95:
			push_warning("HallOfFameGallery: rail '%s' Start marker's blue (Z) axis points along the wall instead of away from it - rotate it ~90° around the vertical axis so it points at the wall. Using a guessed facing direction for now so paintings stay visible." % key)
			facing = Vector3.UP.cross(wall_dir).normalized()

		rails.append({
			"start": start_pos,
			"wall_dir": wall_dir,
			"length": length,
			"facing": facing,
		})

	return rails


## Picks this load's paintings: the order (manifest order, or the best of `shuffle_attempts`
## shuffles) whose leading run of paintings that fits at `hang_gap` is longest, and keeps that run.
## Paintings left out are freed. Falls back to every painting if not even one fits at that gap.
func _pick_paintings_to_hang(rails: Array[Dictionary], paintings: Array[Dictionary]) -> Array[Dictionary]:
	var best: Array[Dictionary] = paintings
	var best_count := _hang_count(rails, paintings)
	if shuffle_on_load and paintings.size() > 1:
		best_count = -1
		for _attempt in maxi(shuffle_attempts, 1):
			var shuffled: Array[Dictionary] = paintings.duplicate()
			shuffled.shuffle()
			var count := _hang_count(rails, shuffled)
			if count > best_count:
				best = shuffled
				best_count = count
			if best_count == paintings.size():
				break
	if best_count <= 0:
		return best

	var hung: Array[Dictionary] = []
	for i in best.size():
		if i < best_count:
			hung.append(best[i])
		else:
			best[i]["instance"].free()
	if best_count < best.size():
		print("HallOfFameGallery: hanging %d of %d painting(s) this load (%.1f m gap)" % [best_count, best.size(), hang_gap])
	return hung


## How many paintings from the front of `paintings` can be spread evenly over the rails with every
## rail's even gap (spare length / paintings on it) at least `hang_gap`.
func _hang_count(rails: Array[Dictionary], paintings: Array[Dictionary]) -> int:
	for n in range(paintings.size(), 0, -1):
		var subset: Array[Dictionary] = []
		for i in n:
			subset.append(paintings[i])
		var shares := _rail_shares(rails, subset)
		var fits := true
		for r in rails.size():
			var share: Array = shares[r]
			if share.is_empty():
				continue
			var used := 0.0
			for i in share:
				used += subset[i]["width"]
			if (rails[r]["length"] - used) / share.size() < hang_gap:
				fits = false
				break
		if fits:
			return n
	return 0


## Which paintings go on which rail when spreading: each painting goes to whichever rail its centre
## lands on when the whole row is stretched over the combined rail length. Index lists per rail.
func _rail_shares(rails: Array[Dictionary], paintings: Array[Dictionary]) -> Array:
	var shares: Array = []
	for r in rails:
		shares.append([])
	var total_length := 0.0
	for rail in rails:
		total_length += rail["length"]
	var total_width := 0.0
	for p in paintings:
		total_width += p["width"]
	if paintings.is_empty() or total_width <= 0.0 or total_length <= 0.0:
		return shares
	var rail_i := 0
	var rail_end: float = rails[0]["length"] / total_length * total_width
	var cursor := 0.0
	for i in paintings.size():
		var centre: float = cursor + paintings[i]["width"] / 2.0
		cursor += paintings[i]["width"]
		while centre > rail_end and rail_i < rails.size() - 1:
			rail_i += 1
			rail_end += rails[rail_i]["length"] / total_length * total_width
		shares[rail_i].append(i)
	return shares


## Shares the paintings out across the rails in proportion to each rail's length (a painting goes
## to whichever rail its centre lands on when the whole row of paintings is stretched over the
## combined rail length), then spaces each rail's share evenly along it with half a gap at each end.
## Returns [] if any rail's share can't keep `rail_margin` between neighbours - the collection has
## outgrown the walls, so the caller falls back to _pack_rails.
func _spread_across_rails(rails: Array[Dictionary], paintings: Array[Dictionary]) -> Array:
	var total_length := 0.0
	for rail in rails:
		total_length += rail["length"]
	var total_width := 0.0
	for p in paintings:
		total_width += p["width"]
	if paintings.is_empty() or total_width <= 0.0:
		return []

	var shares: Array = []
	for r in rails:
		shares.append([])
	var rail_i := 0
	var rail_end: float = rails[0]["length"] / total_length * total_width
	var cursor := 0.0
	for i in paintings.size():
		var centre: float = cursor + paintings[i]["width"] / 2.0
		cursor += paintings[i]["width"]
		while centre > rail_end and rail_i < rails.size() - 1:
			rail_i += 1
			rail_end += rails[rail_i]["length"] / total_length * total_width
		shares[rail_i].append(i)

	var placements: Array = []
	placements.resize(paintings.size())
	for r in rails.size():
		var share: Array = shares[r]
		if share.is_empty():
			continue
		var rail: Dictionary = rails[r]
		var used := 0.0
		for i in share:
			used += paintings[i]["width"]
		var spare: float = rail["length"] - used
		if spare < rail_margin * (share.size() - 1):
			return []

		# Equal gaps with half a gap at each end, unless that squeezes the gaps under rail_margin -
		# then run end to end (still >= rail_margin apart, checked above).
		var gap := spare / share.size()
		var d := gap / 2.0
		if gap < rail_margin:
			gap = spare / (share.size() - 1) if share.size() > 1 else 0.0
			d = 0.0 if share.size() > 1 else spare / 2.0
		for i in share:
			var w: float = paintings[i]["width"]
			var pos: Vector3 = rail["start"] + rail["wall_dir"] * (d + w / 2.0)
			placements[i] = {"position": pos, "wall_dir": rail["wall_dir"], "facing": rail["facing"], "spread": true}
			d += w + gap

	return placements


## Sequential layout: fills each rail (row by row) before moving on to the next. {} entries are
## paintings that didn't fit anywhere (or every painting, when there are no rails).
func _pack_rails(rails: Array[Dictionary], paintings: Array[Dictionary]) -> Array:
	var cursors: Array = []
	for r in rails:
		cursors.append({"used": 0.0, "row": 0})
	_current_rail = 0

	var placements: Array = []
	for p in paintings:
		placements.append({} if rails.is_empty() else _try_place_on_rail(rails, cursors, p["width"]))
	return placements


## Tries to fit `width` on the current rail/row, advancing rows then rails as each fills up.
## Returns {} if it doesn't fit anywhere across every rail's every row.
func _try_place_on_rail(rails: Array[Dictionary], cursors: Array, width: float) -> Dictionary:
	var max_attempts: int = rails.size() * max(max_rows_per_rail, 1)
	for _attempt in max_attempts:
		var rail: Dictionary = rails[_current_rail]
		var cur: Dictionary = cursors[_current_rail]
		if cur["used"] + width <= rail["length"]:
			var center_d: float = cur["used"] + width / 2.0
			var pos: Vector3 = rail["start"] + rail["wall_dir"] * center_d + Vector3.UP * (cur["row"] * row_spacing)
			cursors[_current_rail]["used"] = cur["used"] + width + rail_margin
			return {"position": pos, "wall_dir": rail["wall_dir"], "facing": rail["facing"]}

		if cur["row"] + 1 < max_rows_per_rail:
			cursors[_current_rail] = {"used": 0.0, "row": cur["row"] + 1}
		else:
			_current_rail = (_current_rail + 1) % rails.size()

	return {}


## `grid_origin`/`grid_spacing` are authored in local space (relative to this node, wherever it
## sits in the room) - has to go through this node's own global_transform before use, otherwise
## it lands at raw world-space coordinates instead of relative to the room.
func _grid_position(index: int) -> Vector3:
	var columns: int = maxi(grid_columns, 1)
	@warning_ignore("integer_division")
	var row := index / columns
	var col := index % columns
	var local_pos := grid_origin + Vector3(col * grid_spacing.x, -row * grid_spacing.y, 0)
	return global_transform * local_pos


# --- PAINTING INSTANCING ---

## Loads the painting's PNG once, uses its own pixel dimensions to pick the square or landscape
## shared display scene (matches the convention already established in
## PaintingExporter.export_painting_png: square canvases save out exactly square, landscape ones
## save out wider than tall), instances that scene, and applies the PNG as the Canvas material -
## no per-painting .glb needed since every painting is always one of exactly two shapes.
## NOTE: this file lives under res:// with its own .import - always load it through the normal
## resource system (ResourceLoader/load()), never via FileAccess/Image.load() on the raw path.
## Exported builds ship the compiled texture, not the original file bytes at that literal path -
## reading it as a raw file only works in the editor and silently finds nothing once exported
## (confirmed: this is exactly what caused every painting to fail to spawn on a real Steam build).
func _load_painting_instance(entry: Dictionary) -> Node:
	var png_file := _string_or(entry, "png", "")
	var painting_id := _string_or(entry, "id", png_file.get_basename())

	if png_file.is_empty():
		push_warning("HallOfFameGallery: manifest entry '%s' has no png file, skipping" % painting_id)
		return null

	var png_path := HALL_OF_FAME_DIR + png_file
	if not ResourceLoader.exists(png_path):
		push_warning("HallOfFameGallery: %s not found - copy hall-of-fame/ into res://hall_of_fame/" % png_path)
		return null

	var texture := load(png_path) as Texture2D
	if texture == null:
		push_warning("HallOfFameGallery: failed to load %s as a Texture2D, skipping" % png_path)
		return null

	var is_landscape := texture.get_width() > texture.get_height()
	var scene := _LANDSCAPE_SCENE if is_landscape else _SQUARE_SCENE
	var instance := scene.instantiate()

	var canvas := instance.get_node_or_null("Canvas") as MeshInstance3D
	if canvas == null:
		push_warning("HallOfFameGallery: shared display scene has no 'Canvas' child, skipping %s" % painting_id)
		instance.queue_free()
		return null

	# Fresh StandardMaterial3D per instance (never mutate a shared one). The loaded texture is
	# used directly - no need to decode into an Image and rebuild it, since load() already gives
	# us a ready-to-use Texture2D that works the same in editor and export.
	# Alpha scissor, not alpha blend: it still cuts out transparent pixels, but renders in the
	# opaque pass. Alpha-blended canvases get depth-sorted against the Hall of Fame's cyan
	# ceiling glass (itself alpha-blended so the sun shines through it) and showed through it
	# when seen from above.
	var material := StandardMaterial3D.new()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	material.alpha_scissor_threshold = 0.5
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = texture
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	canvas.set_surface_override_material(0, material)

	instance.set_meta("hof_canvas_size", LANDSCAPE_CANVAS_SIZE if is_landscape else SQUARE_CANVAS_SIZE)
	return instance


## Size is a fixed constant per format now (set as instance metadata in _load_painting_instance)
## rather than measured from mesh geometry, since every painting is always exactly 3x3 or 5x3.
func _measure_canvas_size(instance: Node) -> Vector2:
	return instance.get_meta("hof_canvas_size", default_canvas_size)


## Canvas meshes import flat (PlaneMesh default: normal +Y, "size.y" along local Z) since that's
## how PaintingExporter.gd bakes them. Rather than trust whatever rotation the .glb's root
## happened to have, build the standing orientation from scratch: local X = along the wall,
## local Y = outward normal (facing), local Z = down (see note below - not up). Re-orthogonalized
## and handedness-corrected so imprecise marker rotation in the editor can't produce a mirror.
## NOTE: empirically the visible/painted side ends up on local -Y, not +Y as the PlaneMesh normal
## alone would suggest - confirmed in-game (paintings showed their stretcher-bar backs facing the
## room until this flip was added). Rigidly rotates the whole frame+canvas assembly together, so
## it doesn't affect the frame/canvas relative alignment, only which way the pair faces overall.
## Also confirmed via the canvas mesh's own UV data that the image's top edge sits on local -Z, not
## +Z - so local Z has to point DOWN in world space (not up) for the image to read right-side-up.
func _build_standing_transform(world_position: Vector3, wall_tangent: Vector3, facing_dir: Vector3) -> Transform3D:
	var y := -facing_dir.normalized()
	var x := (wall_tangent - y * wall_tangent.dot(y)).normalized()
	var z := x.cross(y).normalized()
	if z.dot(Vector3.UP) > 0.0:
		x = -x
		z = -z

	var standing_basis := Basis(x, y, z)
	if painting_scale != 1.0:
		standing_basis = standing_basis.scaled(Vector3.ONE * painting_scale)

	return Transform3D(standing_basis, world_position)


func _finalize_painting(instance: Node, entry: Dictionary, placement: Dictionary, height: float) -> void:
	var painting_id := _string_or(entry, "id", "")
	instance.name = String("HallOfFame_%s" % painting_id).validate_node_name()
	instance.add_to_group(GROUP_SPAWNED)
	add_child(instance)
	instance.global_transform = _build_standing_transform(placement["position"], placement["wall_dir"], placement["facing"])
	_disable_backface_culling(instance)

	if not show_labels:
		return

	var title := _string_or(entry, "title", "Untitled")
	var artist := _string_or(entry, "artistName", "Unknown Artist")
	var statement := _string_or(entry, "artistStatement", "")

	var label := Label3D.new()
	label.name = "InfoLabel"
	label.text = _build_label_text(title, artist, statement)
	label.font_size = label_font_size
	label.outline_size = 12
	label.outline_modulate = Color.BLACK
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Local axes here match _build_standing_transform: Y = outward normal, Z = down (not up - see
	# that function's note on the canvas's UV data), so "below the painting" is positive Z.
	label.position = Vector3(0, label_forward_offset, height / 2.0 + label_drop)
	instance.add_child(label)


## Getting a rail's Start marker rotated exactly right (blue axis pointing away from the wall) by
## eye, with no live preview, is an easy thing to get backwards. Rather than let a flipped
## painting render as a fully invisible blank wall (Godot backface-culls by default), make every
## spawned surface double-sided so a wrong-way marker shows a visibly mirrored painting instead -
## obviously wrong, but visible and easy to fix by rotating the marker 180°.
func _disable_backface_culling(node: Node) -> void:
	if node is MeshInstance3D and node.mesh:
		for surface_i in node.mesh.get_surface_count():
			var mat: Material = node.get_surface_override_material(surface_i)
			if mat == null:
				mat = node.mesh.surface_get_material(surface_i)
			if mat is StandardMaterial3D:
				var unique_mat := (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
				unique_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
				node.set_surface_override_material(surface_i, unique_mat)

	for child in node.get_children():
		_disable_backface_culling(child)


func _build_label_text(title: String, artist: String, statement: String) -> String:
	var text := title
	if not show_artist_info:
		return text

	text += "\nby " + artist

	if not statement.is_empty():
		var trimmed := statement
		if trimmed.length() > label_max_statement_chars:
			trimmed = trimmed.substr(0, label_max_statement_chars) + "…"
		text += "\n\n\"%s\"" % trimmed

	return text


## Dictionary.get(key, default) only falls back to `default` when the key is missing entirely -
## if the key is present but explicitly `null` (which the sync script writes for paintings with
## no artist name/statement), it returns null itself, which can't be assigned to a String var.
func _string_or(entry: Dictionary, key: String, default: String) -> String:
	var value = entry.get(key, default)
	return default if value == null else String(value)


func _clear_previous_spawns() -> void:
	if not is_inside_tree():
		return
	for node in get_tree().get_nodes_in_group(GROUP_SPAWNED):
		if is_ancestor_of(node):
			node.queue_free()
