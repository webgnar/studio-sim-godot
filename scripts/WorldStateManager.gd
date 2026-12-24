extends Node

# WorldStateManager - Singleton for managing persistent world state (carryable paintings)
# Handles saving/loading painting positions, rotations, and textures to disk

signal world_state_loaded
## Emitted when a restore ends, however it ends (also on a missing or bad save,
## where world_state_loaded may not fire). The loading screen waits for it.
signal restore_finished

## The restore yields a frame every this many stickers, so the loading screen keeps moving
const STICKERS_PER_FRAME := 40

const SAVE_VERSION = 4
const WORLD_STATE_PATH = "user://world_state.json"
const TEXTURES_DIR = "user://world_paintings"
const CANVAS_DIR = "user://canvas_wip"
const PLAYER_ID_PATH = "user://player_id.txt"

# Preload scenes for instantiation
var carryable_painting_scene = preload("res://scenes/CarryablePainting.tscn")
var carryable_painting_5x3_scene = preload("res://scenes/CarryablePainting5x3.tscn")
var wall_nail_scene = preload("res://scenes/WallNail.tscn")

# Dictionary mapping painting nodes to their metadata
# Format: { painting_node: {"id": String, "texture_path": String, "status": String} }
var _registered_paintings: Dictionary = {}

# Array of shipped painting metadata dicts (no node reference — paintings removed from world)
var _shipped_paintings: Array = []

# Dictionary mapping nail nodes to their IDs
# Format: { nail_node: nail_id }
var _registered_nails: Dictionary = {}

# Reference to 3D painting system for saving stickers
var _painting_system_3d: PaintingSystem3D = null

# Player state flags (keys, unlocks, etc.)
var _player_flags: Dictionary = {}

# Generic misc data for arbitrary persistent values (e.g. sticker placements)
var _misc_data: Dictionary = {}

# IDs of shop items the player has purchased (e.g. "nail_gun", "trash_can")
var _purchased_items: Array[String] = []

# Dictionary mapping switch_id -> LightSwitchInteraction node
var _light_switches: Dictionary = {}

# Save-file key of the player's currently selected mirror skin ("" = default)
var _selected_skin_key: String = ""

## True while load_world_state is spread over frames; saving waits for it
var _restoring: bool = false

func _ready():
	_ensure_directories()
	# Read just the skin key from disk immediately (autoloads _ready() before any
	# scene, including the player and title screen, so the skin is available by
	# the time those nodes apply it in their own _ready()). The full
	# load_world_state() runs later, after the world scene is set up.
	_load_selected_skin_key_early()

func _load_selected_skin_key_early() -> void:
	if not FileAccess.file_exists(WORLD_STATE_PATH):
		return
	var file = FileAccess.open(WORLD_STATE_PATH, FileAccess.READ)
	if not file:
		return
	var json_string = file.get_as_text()
	file.close()
	var json = JSON.new()
	if json.parse(json_string) != OK:
		return
	_selected_skin_key = json.data.get("selected_skin_key", "")

# ============================================================================
# Registration (paintings auto-register on _ready)
# ============================================================================

func register_painting(painting: Node, painting_id: String, texture_path: String) -> void:
	"""Register a carryable painting with the save system"""
	if not painting:
		push_warning("Attempted to register null painting")
		return

	_registered_paintings[painting] = {
		"id": painting_id,
		"texture_path": texture_path,
		"name": painting.painting_name if "painting_name" in painting else "",
		"artist_statement": painting.artist_statement if "artist_statement" in painting else "",
		"status": "WIP"
	}

func unregister_painting(painting: Node) -> void:
	"""Unregister a painting when it's removed from scene"""
	if painting in _registered_paintings:
		_registered_paintings.erase(painting)

func register_nail(nail: Node, nail_id: String) -> void:
	"""Register a wall-mounted nail with the save system"""
	if not nail:
		push_warning("Attempted to register null nail")
		return

	_registered_nails[nail] = nail_id

func unregister_nail(nail: Node) -> void:
	"""Unregister a nail when it's removed from scene"""
	if nail in _registered_nails:
		_registered_nails.erase(nail)

func register_light_switch(switch_node: LightSwitchInteraction) -> void:
	"""Register a light switch with the save system"""
	if not switch_node:
		push_warning("Attempted to register null light switch")
		return
	_light_switches[switch_node.switch_id] = switch_node

func register_painting_system_3d(system: PaintingSystem3D) -> void:
	"""Register the 3D painting system for sticker persistence"""
	if not system:
		push_warning("Attempted to register null painting system")
		return

	_painting_system_3d = system
	print("PaintingSystem registered for persistence")

# ============================================================================
# Painting Metadata Helpers
# ============================================================================

func update_painting_metadata(painting: Node, painting_name: String, statement: String, status: String = "") -> void:
	"""Update a painting's name, artist statement, and optionally status"""
	# Always update node properties directly — elevator reads these at export time
	painting.painting_name = painting_name
	painting.artist_statement = statement

	if painting in _registered_paintings:
		_registered_paintings[painting]["name"] = painting_name
		_registered_paintings[painting]["artist_statement"] = statement
		if status != "":
			_registered_paintings[painting]["status"] = status
	else:
		push_warning("WorldStateManager: update_painting_metadata called for unregistered painting - node properties updated, registry skipped")

func shipped_count() -> int:
	"""How many paintings this player has shipped to the gallery"""
	return _shipped_paintings.size()

func ship_painting(painting: Node) -> void:
	"""Mark a painting as shipped to the gallery (node stays alive in gallery room)"""
	if painting not in _registered_paintings:
		push_warning("Attempted to ship unregistered painting")
		return

	var meta = _registered_paintings[painting]
	_registered_paintings[painting]["status"] = "SHIPPED"
	print("WorldStateManager: Painting '%s' shipped to gallery" % meta.get("name", meta["id"]))

func save_gallery_id_for_painting(painting_id: String, gallery_id: String) -> void:
	"""Store the gallery upload ID on a painting and persist to disk."""
	for painting in _registered_paintings.keys():
		if _registered_paintings[painting]["id"] == painting_id:
			_registered_paintings[painting]["gallery_id"] = gallery_id
			print("WorldStateManager: Gallery ID saved for '%s'" % _registered_paintings[painting].get("name", painting_id))
			save_world_state()
			return
	for i in range(_shipped_paintings.size()):
		if _shipped_paintings[i]["id"] == painting_id:
			_shipped_paintings[i]["gallery_id"] = gallery_id
			print("WorldStateManager: Gallery ID saved for '%s'" % _shipped_paintings[i].get("name", painting_id))
			save_world_state()
			return
	push_warning("WorldStateManager: No painting found with id: " + painting_id)

func save_critique_for_painting(painting_id: String, critique: String) -> void:
	"""Store the AI critique text on a shipped painting and persist to disk."""
	# Check gallery paintings (live nodes in _registered_paintings with status SHIPPED)
	for painting in _registered_paintings.keys():
		if _registered_paintings[painting]["id"] == painting_id:
			_registered_paintings[painting]["critique"] = critique
			print("WorldStateManager: Critique saved for '%s'" % _registered_paintings[painting].get("name", painting_id))
			save_world_state()
			return
	# Fallback: check legacy _shipped_paintings (old saves)
	for i in range(_shipped_paintings.size()):
		if _shipped_paintings[i]["id"] == painting_id:
			_shipped_paintings[i]["critique"] = critique
			print("WorldStateManager: Critique saved for '%s'" % _shipped_paintings[i].get("name", painting_id))
			save_world_state()
			return
	push_warning("WorldStateManager: No shipped painting found with id: " + painting_id)

func get_all_paintings() -> Array:
	"""Returns array of painting data dicts for the inventory UI (includes shipped paintings)"""
	var result = []
	for painting in _registered_paintings.keys():
		if is_instance_valid(painting):
			var meta = _registered_paintings[painting]
			result.append({
				"node": painting,
				"id": meta["id"],
				"texture_path": meta["texture_path"],
				"name": meta.get("name", ""),
				"artist_statement": meta.get("artist_statement", ""),
				"status": meta.get("status", "WIP"),
				"critique": meta.get("critique", ""),
				"gallery_id": meta.get("gallery_id", "")
			})
	# Append shipped paintings (no node reference)
	for shipped in _shipped_paintings:
		result.append({
			"node": null,
			"id": shipped["id"],
			"texture_path": shipped["texture_path"],
			"name": shipped.get("name", ""),
			"artist_statement": shipped.get("artist_statement", ""),
			"status": "SHIPPED",
			"critique": shipped.get("critique", ""),
			"gallery_id": shipped.get("gallery_id", "")
		})
	return result

# ============================================================================
# Player State Flags (Keys, Unlocks, etc.)
# ============================================================================

func set_flag(flag_name: String, value: bool = true) -> void:
	"""Set a player state flag (e.g., 'studio_key' = true when key is picked up)"""
	_player_flags[flag_name] = value

func has_flag(flag_name: String) -> bool:
	"""Check if player has a specific flag"""
	return _player_flags.get(flag_name, false)

func clear_flag(flag_name: String) -> void:
	"""Remove a player flag"""
	_player_flags.erase(flag_name)

func set_data(key: String, value: Variant) -> void:
	"""Store arbitrary persistent data (arrays, dicts, etc.) by key"""
	_misc_data[key] = value

func get_data(key: String, default: Variant = null) -> Variant:
	"""Retrieve arbitrary persistent data by key"""
	return _misc_data.get(key, default)

# ============================================================================
# Shop Purchased Items
# ============================================================================

func add_purchased_item(item_id: String) -> void:
	"""Mark a shop item as purchased. Called by ShopManager on purchase."""
	if item_id not in _purchased_items:
		_purchased_items.append(item_id)

func get_purchased_items() -> Array[String]:
	"""Return a copy of the purchased item IDs list."""
	return _purchased_items.duplicate()

func get_gallery_visitor_count() -> int:
	"""Return the number of gallery visitors the player has purchased."""
	return int(_misc_data.get("gallery_visitor_count", 0))

func increment_gallery_visitor_count() -> void:
	"""Increment the gallery visitor count by 1. Called by ShopManager on purchase."""
	_misc_data["gallery_visitor_count"] = get_gallery_visitor_count() + 1

func get_seen_visitor_skins() -> Array:
	"""Return array of skin keys (basename of material file) the player has encountered."""
	return _misc_data.get("seen_visitor_skins", [])

func add_seen_visitor_skin(skin_key: String) -> void:
	"""Record a visitor skin as seen. No-op if already recorded."""
	var seen: Array = get_seen_visitor_skins()
	if skin_key in seen:
		return
	seen.append(skin_key)
	_misc_data["seen_visitor_skins"] = seen
	save_world_state()

func get_player_id() -> String:
	"""Return this installation's stable player ID, generating it on first call."""
	if FileAccess.file_exists(PLAYER_ID_PATH):
		var read_file = FileAccess.open(PLAYER_ID_PATH, FileAccess.READ)
		if read_file:
			var existing_pid = read_file.get_as_text().strip_edges()
			read_file.close()
			if not existing_pid.is_empty():
				return existing_pid
	var pid = _generate_player_id()
	var file = FileAccess.open(PLAYER_ID_PATH, FileAccess.WRITE)
	if file:
		file.store_string(pid)
		file.close()
	return pid

func _generate_player_id() -> String:
	var rng = RandomNumberGenerator.new()
	rng.randomize()
	return "%08x%04x%04x%04x%012x" % [
		rng.randi(),
		rng.randi() & 0xffff,
		(rng.randi() & 0x0fff) | 0x4000,
		(rng.randi() & 0x3fff) | 0x8000,
		(int(rng.randi()) << 16) | (rng.randi() & 0xffff)
	]

func get_listed_sticker_ids() -> Array:
	return _misc_data.get("listed_sticker_ids", [])

func set_listed_sticker_ids(ids: Array) -> void:
	_misc_data["listed_sticker_ids"] = ids

# ============================================================================
# Selected Player Skin (chosen at the mirror)
# ============================================================================

func get_selected_skin_key() -> String:
	"""Return the save-key of the player's currently selected skin ('' = default)."""
	return _selected_skin_key

func set_selected_skin_key(key: String) -> void:
	"""Record the player's chosen mirror skin in memory. Called by MirrorInteraction on
	skin change. Does NOT trigger a full save_world_state() (that's a heavy operation -
	painting/nail iteration, texture writes, JSON write to disk - and would stutter the
	game if run on every skin cycle). The key rides along on the next full save
	(manual save computer, elevator shipment, purchase, etc.)."""
	_selected_skin_key = key

# ============================================================================
# Save/Load
# ============================================================================

func save_world_state() -> bool:
	"""
	Save all registered paintings to JSON file
	Returns true on success, false on failure
	"""
	# Saving mid-restore would write a half-loaded world over the save
	if _restoring:
		await restore_finished

	# Force drop all carried paintings to save accurate positions
	_force_drop_carried_paintings()

	# Wait one frame for physics to settle after force drop
	await get_tree().process_frame

	# Build light switch states
	var light_switch_states = {}
	for switch_id in _light_switches:
		var switch_node = _light_switches[switch_id]
		if is_instance_valid(switch_node):
			light_switch_states[switch_id] = switch_node.is_switch_on()

	# Build save data
	var save_data = {
		"version": SAVE_VERSION,
		"last_saved": _get_timestamp(),
		"paintings": [],
		"shipped_paintings": _shipped_paintings.duplicate(true),
		"nails": [],
		"stickers_3d": [],
		"economy": _save_economic_state(),  # PHASE 0: Economy save
		"player_flags": _player_flags,  # Player state flags (keys, unlocks, etc.)
		"misc_data": _misc_data.duplicate(true),  # Generic arbitrary persistent data
		"purchased_items": _purchased_items.duplicate(),  # Shop items bought by player
		"light_switches": light_switch_states,  # Light switch on/off states
		"player": _save_player_state(),
		"selected_skin_key": _selected_skin_key  # Player's chosen mirror skin
	}

	var valid_painting_ids = []

	# Save nails
	for nail in _registered_nails.keys():
		if not is_instance_valid(nail):
			continue

		var nail_id = _registered_nails[nail]
		var _nail_component = _find_nail_component(nail)

		var nail_data = {
			"id": nail_id,
			"position": {
				"x": nail.global_position.x,
				"y": nail.global_position.y,
				"z": nail.global_position.z
			},
			"rotation": {
				"x": nail.global_rotation.x,
				"y": nail.global_rotation.y,
				"z": nail.global_rotation.z
			}
		}

		save_data["nails"].append(nail_data)

	# Save paintings
	for painting in _registered_paintings.keys():
		if not is_instance_valid(painting):
			continue

		var metadata = _registered_paintings[painting]
		var painting_id = metadata["id"]
		var texture_path = metadata["texture_path"]

		# Store painting data
		var painting_data = {
			"id": painting_id,
			"texture_path": texture_path,
			"name": metadata.get("name", ""),
			"artist_statement": metadata.get("artist_statement", ""),
			"status": metadata.get("status", "WIP"),
			"critique": metadata.get("critique", ""),
			"gallery_id": metadata.get("gallery_id", ""),
			"is_landscape": painting.scene_file_path.contains("5x3"),
			"is_commissioned": painting.is_commissioned if "is_commissioned" in painting else false,
			"process": painting.process_stats if "process_stats" in painting else {},
			"recording": painting.recording if "recording" in painting else {},
			"position": {
				"x": painting.global_position.x,
				"y": painting.global_position.y,
				"z": painting.global_position.z
			},
			"rotation": {
				"x": painting.global_rotation.x,
				"y": painting.global_rotation.y,
				"z": painting.global_rotation.z
			},
			"hung_on_nail": ""  # Will be filled if painting is hung
		}

		# Check if painting is hung on a nail
		var hanging_comp = _find_hanging_component(painting)
		if hanging_comp and hanging_comp.is_hung and hanging_comp.current_nail:
			# Find the nail ID
			var nail_node = hanging_comp.current_nail.get_parent()
			if nail_node in _registered_nails:
				painting_data["hung_on_nail"] = _registered_nails[nail_node]

		# Save signature texture if present
		var sig_system = painting.get_node_or_null("PaintingSignatureSystem") as PaintingSignatureSystem
		if sig_system and sig_system.has_signature():
			var sig_path = _save_signature_texture(sig_system.get_signature_image(), painting_id)
			if sig_path != "":
				painting_data["signature_texture_path"] = sig_path

		save_data["paintings"].append(painting_data)
		valid_painting_ids.append(painting_id)

	# Save 3D stickers
	if _painting_system_3d:
		for placed_layer in _painting_system_3d.placed_layers:
			if not is_instance_valid(placed_layer.node):
				continue

			var sticker_data = {
				"id": placed_layer.id,
				"position": {
					"x": placed_layer.node.global_position.x,
					"y": placed_layer.node.global_position.y,
					"z": placed_layer.node.global_position.z
				},
				"rotation": {
					"x": placed_layer.node.global_rotation.x,
					"y": placed_layer.node.global_rotation.y,
					"z": placed_layer.node.global_rotation.z
				},
				"pixel_size": placed_layer.node.pixel_size,
				"order": placed_layer.order,
				"rotation_deg": placed_layer.rotation_deg,
				"surface_key": placed_layer.surface_key  # NEW: Save surface association
			}

			save_data["stickers_3d"].append(sticker_data)

	# Save in-progress 2D canvas
	save_data["canvas_2d"] = _save_canvas_2d()

	# Write to file
	var file = FileAccess.open(WORLD_STATE_PATH, FileAccess.WRITE)
	if not file:
		push_error("Failed to open world state file for writing: " + str(FileAccess.get_open_error()))
		return false

	var json_string = JSON.stringify(save_data, "\t")
	file.store_string(json_string)
	file.close()

	# Include shipped painting IDs so their textures aren't cleaned up
	for shipped in _shipped_paintings:
		valid_painting_ids.append(shipped["id"])

	# Clean up orphaned texture files
	_cleanup_orphaned_textures(valid_painting_ids)

	# Save assistant canvas PNG if one exists in memory
	var canvas = get_tree().get_first_node_in_group("assistant_canvas")
	if canvas and canvas.has_method("save_to_disk"):
		canvas.save_to_disk()

	# Save sticker wall placements
	for wall in get_tree().get_nodes_in_group("sticker_wall_managers"):
		if wall.has_method("_save_stickers_only"):
			wall._save_stickers_only()

	print("World state saved: %d paintings, %d nails, %d 3D stickers" % [save_data["paintings"].size(), save_data["nails"].size(), save_data["stickers_3d"].size()])
	return true

func is_restoring() -> bool:
	return _restoring

func load_world_state(world_root: Node3D) -> void:
	"""
	Load world state from JSON and spawn paintings in the world
	Silently fails if save file doesn't exist (normal for new games).
	Spread over frames (one painting, a batch of stickers... per frame) so the
	loading screen never freezes on a big save.
	"""
	_restoring = true
	await _load_world_state(world_root)
	_restoring = false
	restore_finished.emit()

func _load_world_state(world_root: Node3D) -> void:
	if not FileAccess.file_exists(WORLD_STATE_PATH):
		world_state_loaded.emit()
		return  # No save file, nothing to load

	var file = FileAccess.open(WORLD_STATE_PATH, FileAccess.READ)
	if not file:
		push_warning("Failed to open world state file for reading")
		return

	var json_string = file.get_as_text()
	file.close()

	# Parse JSON
	var json = JSON.new()
	var error = json.parse(json_string)
	if error != OK:
		push_error("Failed to parse world state JSON: " + json.get_error_message())
		return

	var save_data = json.data

	# Validate version (accept version 2 or 3 for backward compatibility)
	var save_version = save_data.get("version", 0)
	if save_version < 2 or save_version > SAVE_VERSION:
		push_warning("World state version mismatch (got %d, expected 2-%d), skipping load" % [save_version, SAVE_VERSION])
		return

	# Load nails FIRST (before paintings)
	var nails_array = save_data.get("nails", [])
	var nail_id_map = {}  # Map nail_id -> nail_node for painting attachment
	var nails_loaded = 0

	for nail_data in nails_array:
		var nail = _load_nail(world_root, nail_data)
		if nail:
			nail_id_map[nail_data["id"]] = nail
			nails_loaded += 1

	# Load shipped paintings (metadata-only, no nodes to spawn)
	_shipped_paintings = save_data.get("shipped_paintings", [])

	# Load paintings SECOND (after nails)
	var paintings_array = save_data.get("paintings", [])
	var paintings_loaded = 0

	for painting_data in paintings_array:
		if await _load_painting(world_root, painting_data, nail_id_map):
			paintings_loaded += 1
		await get_tree().process_frame

	# Remove any _shipped_paintings entries whose ID is now tracked as a live node.
	# Old save files (created before the gallery was added) may have entries in both
	# "paintings" (re-spawned above) and "shipped_paintings", causing inventory duplicates.
	var live_ids: Array = []
	for p in _registered_paintings.keys():
		live_ids.append(_registered_paintings[p]["id"])
	_shipped_paintings = _shipped_paintings.filter(func(s): return not s["id"] in live_ids)

	# Load 3D stickers THIRD (after nails and paintings)
	var stickers_array = save_data.get("stickers_3d", [])
	var stickers_loaded = 0

	if _painting_system_3d:
		for i in range(stickers_array.size()):
			if _load_sticker_3d(stickers_array[i]):
				stickers_loaded += 1
			if i % STICKERS_PER_FRAME == STICKERS_PER_FRAME - 1:
				await get_tree().process_frame
	else:
		push_warning("PaintingSystem not registered, skipping 3D sticker load")

	# Load in-progress 2D canvas
	var canvas_data = save_data.get("canvas_2d", {})
	if not canvas_data.is_empty():
		_load_canvas_2d(canvas_data)

	# PHASE 0: Load economic state
	var economy_data = save_data.get("economy", {})
	_load_economic_state(economy_data)

	# Restore light switch states
	var light_switch_data = save_data.get("light_switches", {})
	for switch_id in light_switch_data:
		if switch_id in _light_switches:
			var switch_node = _light_switches[switch_id]
			if is_instance_valid(switch_node):
				switch_node.restore_switch_state(light_switch_data[switch_id])

	# Load player state flags
	_player_flags = save_data.get("player_flags", {})

	# Restore player position/rotation
	var player_data = save_data.get("player", {})
	if not player_data.is_empty():
		_restore_player_state(player_data)

	# Load generic misc data
	_misc_data = save_data.get("misc_data", {})

	# Load selected player skin (already read early in _ready(), kept in sync here)
	_selected_skin_key = save_data.get("selected_skin_key", "")

	# Load purchased shop items and reveal them in the world
	var purchased_raw = save_data.get("purchased_items", [])
	_purchased_items.clear()
	for id in purchased_raw:
		_purchased_items.append(str(id))
	if has_node("/root/ShopManager"):
		ShopManager.reveal_purchased_items()
		await get_tree().process_frame
		# Respawn gallery visitors purchased in previous sessions
		var visitor_count = get_gallery_visitor_count()
		for i in range(visitor_count):
			ShopManager.spawn_gallery_visitor()
			await get_tree().process_frame

	print("World state loaded: %d/%d nails, %d/%d paintings, %d/%d stickers" % [nails_loaded, nails_array.size(), paintings_loaded, paintings_array.size(), stickers_loaded, stickers_array.size()])
	world_state_loaded.emit()

func clear_world_state() -> void:
	"""
	Clear all world state data (called on New Game)
	Deletes save file and all texture files
	"""
	# Delete save file
	if FileAccess.file_exists(WORLD_STATE_PATH):
		DirAccess.remove_absolute(WORLD_STATE_PATH)

	# Delete textures directory
	if DirAccess.dir_exists_absolute(TEXTURES_DIR):
		_delete_directory_recursive(TEXTURES_DIR)

	# Clear registered paintings, shipped paintings, and nails
	_registered_paintings.clear()
	_shipped_paintings.clear()
	_registered_nails.clear()

	# Clear 3D stickers
	if _painting_system_3d:
		_painting_system_3d.clear_canvas()

	# Clear in-progress canvas data
	if DirAccess.dir_exists_absolute(CANVAS_DIR):
		_delete_directory_recursive(CANVAS_DIR)
	var active_canvas = PaintingModeManager.painting_system_2d
	if active_canvas:
		active_canvas.clear_canvas_full()

	# Clear player flags
	_player_flags.clear()

	# Clear misc data
	_misc_data.clear()

	# Clear shop purchases
	_purchased_items.clear()

	# Clear selected skin
	_selected_skin_key = ""

	print("World state cleared")

# ============================================================================
# Helpers
# ============================================================================

func _ensure_directories() -> void:
	"""Ensure required directories exist"""
	var dir = DirAccess.open("user://")
	if not dir:
		push_error("Failed to open user:// directory")
		return

	if not dir.dir_exists("world_paintings"):
		var error = dir.make_dir("world_paintings")
		if error != OK:
			push_error("Failed to create world_paintings directory: " + str(error))

	if not dir.dir_exists("canvas_wip"):
		var error = dir.make_dir("canvas_wip")
		if error != OK:
			push_error("Failed to create canvas_wip directory: " + str(error))

func _cleanup_orphaned_textures(valid_painting_ids: Array) -> void:
	"""Delete texture files not referenced in current save data"""
	if not DirAccess.dir_exists_absolute(TEXTURES_DIR):
		return

	var dir = DirAccess.open(TEXTURES_DIR)
	if not dir:
		return

	dir.list_dir_begin()
	var filename = dir.get_next()

	while filename != "":
		if not dir.current_is_dir() and filename.ends_with(".png"):
			# Extract painting ID from filename (remove .png extension)
			var painting_id = filename.get_basename()

			# Strip _signature suffix so signature PNGs aren't orphaned
			if painting_id.ends_with("_signature"):
				painting_id = painting_id.substr(0, painting_id.length() - 10)

			# Check if this ID is in the valid list
			if not painting_id in valid_painting_ids:
				var full_path = TEXTURES_DIR + "/" + filename
				DirAccess.remove_absolute(full_path)
				print("Cleaned up orphaned texture: " + filename)

		filename = dir.get_next()

	dir.list_dir_end()

func _force_drop_carried_paintings() -> void:
	"""Force drop all paintings being carried (before saving)"""
	for painting in _registered_paintings.keys():
		if not is_instance_valid(painting):
			continue

		# Find PaintingHangingComponent (or fallback to CarryableComponent for old paintings)
		var hanging_comp = painting.get_node_or_null("PaintingHangingComponent")
		if not hanging_comp:
			hanging_comp = painting.get_node_or_null("CarryableComponent")

		if hanging_comp and hanging_comp.has_method("drop") and hanging_comp.is_carried:
			hanging_comp.drop()

func _get_timestamp() -> String:
	"""Get current timestamp as ISO 8601 string"""
	var time = Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02dT%02d:%02d:%02d" % [
		time.year, time.month, time.day,
		time.hour, time.minute, time.second
	]

func _load_nail(world_root: Node3D, nail_data: Dictionary) -> Node:
	"""
	Load a single nail from save data
	Returns nail node on success, null on failure
	"""
	var position_data = nail_data.get("position", {})
	var rotation_data = nail_data.get("rotation", {})

	# Instantiate nail
	var nail = wall_nail_scene.instantiate()

	# Add to world
	world_root.add_child(nail)

	# Set transform
	nail.global_position = Vector3(
		position_data.get("x", 0.0),
		position_data.get("y", 0.0),
		position_data.get("z", 0.0)
	)
	nail.global_rotation = Vector3(
		rotation_data.get("x", 0.0),
		rotation_data.get("y", 0.0),
		rotation_data.get("z", 0.0)
	)

	return nail

func _load_painting(world_root: Node3D, painting_data: Dictionary, nail_id_map: Dictionary = {}) -> bool:
	"""
	Load a single painting from save data
	Returns true on success, false on failure
	"""
	var painting_id = painting_data.get("id", "")
	var texture_path = painting_data.get("texture_path", "")
	var position_data = painting_data.get("position", {})
	var rotation_data = painting_data.get("rotation", {})

	# Validate data
	if painting_id == "" or texture_path == "":
		push_warning("Invalid painting data, skipping")
		return false

	# Check if texture file exists
	if not FileAccess.file_exists(texture_path):
		push_warning("Texture file missing for painting: " + texture_path)
		return false

	# Instantiate painting (use 5x3 scene for landscape paintings)
	var is_landscape = painting_data.get("is_landscape", false)
	var scene_to_use = carryable_painting_5x3_scene if is_landscape else carryable_painting_scene
	var painting = scene_to_use.instantiate()

	# Set metadata (must be set before adding to tree so _ready can register)
	painting.painting_id = painting_id
	painting.texture_path = texture_path
	painting.painting_name = painting_data.get("name", "")
	painting.artist_statement = painting_data.get("artist_statement", "")
	painting.is_commissioned = painting_data.get("is_commissioned", false)
	var saved_process = painting_data.get("process", {})
	painting.process_stats = saved_process if typeof(saved_process) == TYPE_DICTIONARY else {}
	var saved_recording = painting_data.get("recording", {})
	painting.recording = saved_recording if typeof(saved_recording) == TYPE_DICTIONARY else {}

	# Store status to apply after registration
	var saved_status = painting_data.get("status", "WIP")

	# Add to world (triggers _ready → register_painting with default "WIP" status)
	world_root.add_child(painting)

	# Apply saved status, critique, and gallery_id (overrides defaults set during registration)
	if painting in _registered_paintings:
		_registered_paintings[painting]["status"] = saved_status
		var saved_critique = painting_data.get("critique", "")
		if saved_critique != "":
			_registered_paintings[painting]["critique"] = saved_critique
		var saved_gallery_id = painting_data.get("gallery_id", "")
		if saved_gallery_id != "":
			_registered_paintings[painting]["gallery_id"] = saved_gallery_id

	# Set transform
	painting.global_position = Vector3(
		position_data.get("x", 0.0),
		position_data.get("y", 0.0),
		position_data.get("z", 0.0)
	)
	painting.global_rotation = Vector3(
		rotation_data.get("x", 0.0),
		rotation_data.get("y", 0.0),
		rotation_data.get("z", 0.0)
	)

	# Load and apply texture (decoded on a worker thread so a big PNG can't hold up a frame)
	var image = Image.new()
	var error = await _load_image_in_background(image, texture_path)
	if error != OK:
		push_error("Failed to load texture image: " + str(error))
		painting.queue_free()
		return false

	var texture = ImageTexture.create_from_image(image)

	# Apply texture to mesh
	var mesh_instance = painting.get_node_or_null("MeshInstance3D")
	if mesh_instance:
		var material = StandardMaterial3D.new()
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.albedo_texture = texture
		mesh_instance.set_surface_override_material(0, material)

	# Load signature texture if present
	var sig_path = painting_data.get("signature_texture_path", "")
	if sig_path != "" and FileAccess.file_exists(sig_path):
		var sig_image = Image.new()
		if await _load_image_in_background(sig_image, sig_path) == OK:
			var sig_system = painting.get_node_or_null("PaintingSignatureSystem") as PaintingSignatureSystem
			if sig_system:
				sig_system.initialize_from_image(sig_image)
				painting.signature_texture_path = sig_path

	# Check if painting was hung on a nail
	var hung_on_nail_id = painting_data.get("hung_on_nail", "")
	if hung_on_nail_id != "" and hung_on_nail_id in nail_id_map:
		var nail = nail_id_map[hung_on_nail_id]
		var nail_component = _find_nail_component(nail)
		if nail_component:
			# Wait one frame for painting to finish setup
			await get_tree().process_frame
			# Attach painting to nail
			nail_component.accept_painting(painting)

	return true

func _load_image_in_background(image: Image, path: String) -> Error:
	var result := [ERR_BUG]
	var task = WorkerThreadPool.add_task(func(): result[0] = image.load(path), false, "WorldStateManager image load")
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	return result[0]

func _load_sticker_3d(sticker_data: Dictionary) -> bool:
	"""
	Load a single 3D sticker from save data
	Returns true on success, false on failure
	"""
	if not _painting_system_3d:
		return false

	var sticker_id = sticker_data.get("id", "")
	var position_data = sticker_data.get("position", {})
	var rotation_data = sticker_data.get("rotation", {})
	var pixel_size = sticker_data.get("pixel_size", 0.001)
	var order = sticker_data.get("order", 0)
	var rotation_deg = sticker_data.get("rotation_deg", 0.0)
	var surface_key = sticker_data.get("surface_key", "migrated")  # NEW: Load surface key (default for old saves)

	# Validate data
	if sticker_id == "":
		push_warning("Invalid sticker data: missing id")
		return false

	# Find sticker definition in library
	var definition: PaintingLayerDefinition = StickerLibrary.get_definition_by_id(sticker_id)

	if not definition:
		push_warning("Sticker definition not found for id: " + sticker_id + " (library may have changed)")
		return false

	# Recreate Sprite3D node
	var sprite = Sprite3D.new()
	sprite.texture = definition.texture
	sprite.centered = true
	sprite.top_level = true
	sprite.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	sprite.no_depth_test = false
	sprite.pixel_size = pixel_size

	# Use material with render_priority (NEW - same as spawn_sticker)
	sprite.material_override = _painting_system_3d._get_or_create_material(definition.texture, order)

	# Add to canvas root
	_painting_system_3d.canvas_root.add_child(sprite)

	# Set transform
	sprite.global_position = Vector3(
		position_data.get("x", 0.0),
		position_data.get("y", 0.0),
		position_data.get("z", 0.0)
	)
	sprite.global_rotation = Vector3(
		rotation_data.get("x", 0.0),
		rotation_data.get("y", 0.0),
		rotation_data.get("z", 0.0)
	)

	# Create PlacedLayer tracking structure with surface key (NEW)
	var placed = PlacedLayer.new(sticker_id, sprite, order, 1.0, surface_key)
	placed.rotation_deg = rotation_deg
	_painting_system_3d.placed_layers.append(placed)

	# Add to spatial hash (NEW)
	_painting_system_3d._add_to_spatial_hash(placed)

	# Update surface_order_counters to prevent conflicts (NEW - fixed)
	if surface_key in _painting_system_3d.surface_order_counters:
		if order >= _painting_system_3d.surface_order_counters[surface_key]:
			_painting_system_3d.surface_order_counters[surface_key] = order + 1
	else:
		_painting_system_3d.surface_order_counters[surface_key] = order + 1

	return true

func _delete_directory_recursive(path: String) -> void:
	"""Recursively delete a directory and all its contents"""
	var dir = DirAccess.open(path)
	if not dir:
		return

	dir.list_dir_begin()
	var filename = dir.get_next()

	while filename != "":
		var full_path = path + "/" + filename

		if dir.current_is_dir():
			_delete_directory_recursive(full_path)
		else:
			DirAccess.remove_absolute(full_path)

		filename = dir.get_next()

	dir.list_dir_end()
	DirAccess.remove_absolute(path)

func _save_signature_texture(image: Image, painting_id: String) -> String:
	"""Save a signature image to disk alongside the painting texture."""
	var filename = painting_id + "_signature.png"
	var full_path = TEXTURES_DIR + "/" + filename
	var error = image.save_png(full_path)
	if error != OK:
		push_error("Failed to save signature texture: " + str(error))
		return ""
	return full_path

func _find_nail_component(nail: Node) -> Node:
	"""Find NailComponent in nail node hierarchy"""
	for child in nail.get_children():
		if child.has_method("accept_painting"):
			return child
	return null

func _find_hanging_component(painting: Node) -> Node:
	"""Find PaintingHangingComponent in painting node hierarchy"""
	for child in painting.get_children():
		if child.has_method("hang_on_nail"):
			return child
	return null

# ============================================================================
# Player Position Save/Load
# ============================================================================

func _save_player_state() -> Dictionary:
	var player = get_tree().get_first_node_in_group("player")
	if not is_instance_valid(player):
		return {}
	var head = player.get_node_or_null("Head")
	return {
		"position": {
			"x": player.global_position.x,
			"y": player.global_position.y,
			"z": player.global_position.z
		},
		"rotation_y": player.rotation.y,
		"head_rotation_x": head.rotation.x if head else 0.0
	}

func _restore_player_state(data: Dictionary) -> void:
	var player = get_tree().get_first_node_in_group("player")
	if not is_instance_valid(player):
		return
	var pos_data = data.get("position", {})
	if not pos_data.is_empty():
		player.global_position = Vector3(
			float(pos_data.get("x", player.global_position.x)),
			float(pos_data.get("y", player.global_position.y)),
			float(pos_data.get("z", player.global_position.z))
		)
	var rot_y = float(data.get("rotation_y", player.rotation.y))
	var head_x = float(data.get("head_rotation_x", 0.0))
	if player.has_method("apply_saved_rotation"):
		player.apply_saved_rotation(rot_y, head_x)
	else:
		player.rotation.y = rot_y
		var head = player.get_node_or_null("Head")
		if head:
			head.rotation.x = head_x

func restore_player_position_early() -> void:
	"""Apply saved player position/rotation before the first frame renders.
	Called from WorldSetup before await get_tree().process_frame to prevent
	the 1-frame snap from the editor origin to the saved position."""
	if not FileAccess.file_exists(WORLD_STATE_PATH):
		return
	var file = FileAccess.open(WORLD_STATE_PATH, FileAccess.READ)
	if not file:
		return
	var json = JSON.new()
	if json.parse(file.get_as_text()) != OK:
		file.close()
		return
	file.close()
	var player_data = json.data.get("player", {})
	if player_data.is_empty():
		return
	_restore_player_state(player_data)

# ============================================================================
# PHASE 0: Economy Save/Load
# ============================================================================

func _save_economic_state() -> Dictionary:
	"""Save economy data to dictionary"""
	var economy_data = {}

	# Save money if EconomyManager exists
	if has_node("/root/EconomyManager"):
		economy_data["money"] = EconomyManager.get_money()

	# Save recent paintings if StyleTracker exists
	if has_node("/root/StyleTracker"):
		economy_data["recent_paintings"] = StyleTracker.get_recent_paintings()

	# PHASE 1: Save automation state if AutomationManager exists
	if has_node("/root/AutomationManager"):
		economy_data["automation"] = AutomationManager.get_save_data()

	return economy_data

func _load_economic_state(economy_data: Dictionary):
	"""Load economy data from dictionary"""
	# Load money if EconomyManager exists
	if has_node("/root/EconomyManager") and economy_data.has("money"):
		EconomyManager.set_money(economy_data["money"])
		print("Loaded economy: $%d" % economy_data["money"])

	# Load recent paintings if StyleTracker exists
	if has_node("/root/StyleTracker") and economy_data.has("recent_paintings"):
		StyleTracker.set_recent_paintings(economy_data["recent_paintings"])
		print("Loaded painting history: %d paintings" % economy_data["recent_paintings"].size())

	# PHASE 1: Load automation state if AutomationManager exists
	if has_node("/root/AutomationManager") and economy_data.has("automation"):
		AutomationManager.load_save_data(economy_data["automation"])
		print("Loaded automation state")


# ============================================================================
# In-Progress 2D Canvas Save/Load
# ============================================================================

func _save_canvas_2d() -> Dictionary:
	"""Serialize the active PaintingSystem2D canvas for persistence"""
	var painting_system = PaintingModeManager.painting_system_2d
	if not painting_system or not painting_system.has_canvas_content():
		return {}

	var data = painting_system.serialize_canvas()

	# Save baked background image as PNG
	var bg_image = painting_system.get_background_image()
	if bg_image:
		DirAccess.make_dir_recursive_absolute(CANVAS_DIR)
		var bg_path = CANVAS_DIR + "/background.png"
		bg_image.save_png(bg_path)
		data["background_path"] = bg_path

	return data


func _load_canvas_2d(data: Dictionary) -> void:
	"""Restore the active PaintingSystem2D canvas from saved data"""
	var painting_system = PaintingModeManager.painting_system_2d
	if not painting_system:
		push_warning("WorldStateManager: No 2D painting system registered, skipping canvas restore")
		return

	var bg_image: Image = null
	var bg_path = data.get("background_path", "")
	if bg_path != "" and FileAccess.file_exists(bg_path):
		bg_image = Image.new()
		if bg_image.load(bg_path) != OK:
			bg_image = null

	painting_system.restore_canvas(data, bg_image)
