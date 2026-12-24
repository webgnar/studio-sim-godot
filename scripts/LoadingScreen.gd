extends CanvasLayer

## Loading screen shown when entering the world from the title screen.
## Every chunk of data the scene is made of (each texture, model, material,
## sound...) gets slapped onto a black background as a sticker the moment it is
## loaded on the background thread. The same file always gets the same sticker,
## bigger files get bigger stickers, and files from the same folder land near
## each other. Once the scene is in the tree it stays up through a
## shader warm-up sweep and until frame times settle, so the player never sees
## the world's first-second hitches.
## Files load much faster than the warm-up takes, so stickers are paced to
## spread evenly over how long the last load took (saved in user://), rather
## than all going down the moment their file arrives.
## Godot compiles a material's shader the first time it is drawn, which freezes
## the whole game (stickers included) for as long as it takes. So the world is
## never drawn all at once while the screen is up: 3D drawing stays off until a
## camera has looked at one object of each distinct material, a few per frame
## with everything else hidden from it, and only then does the full sweep run.
## Usage: LoadingScreen.begin_preload(path) as early as possible (optional),
##        then await LoadingScreen.load_scene(path)

signal finished

const MIN_DISPLAY_TIME: float = 1.5      ## Seconds, so a fast load still reads as a loading screen
const FADE_IN_TIME: float = 0.35
const FADE_OUT_TIME: float = 0.5
const DEFAULT_EXPECTED_TIME: float = 10.0 ## Seconds the screen is expected to stay up, until a load has been timed
const MIN_STICKER_RATE: float = 5.0      ## Stickers per second, so the screen never looks stuck
const MAX_STICKERS_PER_FRAME: int = 3    ## No bursts, even after a long frame
const FLUSH_TIME: float = 0.6            ## Once everything is ready, leftover chunk stickers go down over this long
const FLUSH_TIMEOUT: float = 1.5
const STATS_PATH = "user://loading_screen.cfg"
const MAX_STICKERS: int = 400            ## Oldest stickers get peeled off past this
const MAX_CHUNKS: int = 3000             ## Cap on how many dependencies get tracked
const STICKER_SIZE_MIN: float = 90.0     ## Longest side in px at 1080p, for the smallest files
const STICKER_SIZE_MAX: float = 340.0    ## ...and for the biggest
const CLUSTER_SPREAD: float = 200.0      ## How far a folder's stickers scatter from its spot
const TEXT_CLEARANCE: float = 40.0       ## Stickers keep this far from the LOADING text
const SMOOTH_FRAME_MS: float = 50.0      ## A frame under this isn't a hitch
const SMOOTH_FRAMES_NEEDED: int = 15
const SETTLE_TIMEOUT: float = 4.0  ## Never hold the screen longer than this waiting
const SWEEP_FOV: float = 60.0            ## Narrow views, so each warm-up frame compiles only a few shaders
const SWEEP_YAW_STEPS: int = 10
const SWEEP_PITCHES := [0.0, -45.0, 45.0]
const WARM_LAYER: int = 20               ## Render layer borrowed during warm-up (unused in the game)
const WARM_MAX_PER_FRAME: int = 8        ## Most objects drawn together in one warm-up frame
const WARM_FAST_FRAME_MS: float = 40.0   ## Frames quicker than this let one more material in per frame
const WARM_SLOW_FRAME_MS: float = 100.0  ## Frames slower than this halve how many go at once
## Safety net only. On a first launch (no shaders cached on disk yet) every
## compile is slow, and stopping early would leave the rest for the sweep to
## compile all in one frame: a far worse freeze than a long, moving load.
const WARM_TIMEOUT: float = 240.0
const RESTORE_START_WAIT: float = 1.0    ## Seconds to wait for the save restore to start
const RESTORE_TIMEOUT: float = 60.0      ## Never wait longer than this for it to finish
const MAX_WARM_MATERIALS: int = 1500

# Some sticker PNGs have a faint near-transparent border that reads as a thin
# box on black, so drop pixels under 10% alpha
const ART_SHADER := """
shader_type canvas_item;
void fragment() { COLOR.a *= step(0.1, COLOR.a); }
"""

var is_loading: bool = false

var _root: Control
var _sticker_layer: Node2D
var _label: Label
var _art_material: ShaderMaterial
var _was_muted: bool = false  ## Master bus mute state before the screen went up
var _textures: Array[Texture2D] = []
var _scan_task: int = -1
var _watch: Array = []          ## Chunks not loaded yet: {path, size, folder}
var _watch_cursor: int = 0
var _chunk_queue: Array = []    ## Loaded chunks waiting for their sticker
var _folder_spots: Dictionary = {}
var _shown_at: int = 0
var _expected_time: float = DEFAULT_EXPECTED_TIME
var _sticker_allowance: float = 0.0
var _flushing: bool = false
var _dots_timer: float = 0.0
var _phase: String = ""
var _longest_frame_ms: float = 0.0
var _longest_frame_phase: String = ""
var _last_frame_us: int = 0
var _3d_was_disabled: bool = false
var _3d_held_off: bool = false
var _paused_views: Dictionary = {}  ## The scene's own 3D views (mirrors...) -> their update mode

func _ready() -> void:
	layer = 110  # Above SceneTransition (100)
	process_mode = Node.PROCESS_MODE_ALWAYS

	_root = Control.new()
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var bg = ColorRect.new()
	bg.color = Color.BLACK
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_sticker_layer = Node2D.new()
	_root.add_child(_sticker_layer)

	_label = Label.new()
	_label.text = "LOADING..."
	# Dots appear one by one without the word sliding around
	_label.visible_characters_behavior = TextServer.VC_CHARS_AFTER_SHAPING
	_label.add_theme_font_override("font", load("res://fonts/studio-sim.ttf"))
	_label.add_theme_font_size_override("font_size", 120)
	_label.add_theme_color_override("font_color", Color.WHITE)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_label)
	_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var art_shader = Shader.new()
	art_shader.code = ART_SHADER
	_art_material = ShaderMaterial.new()
	_art_material.shader = art_shader

	visible = false
	set_process(false)

func begin_preload(scene_path: String) -> void:
	"""Start loading a scene on background threads. Safe to call more than once.
	Also starts tracking its chunks, so ones that finish before the screen shows
	still get their sticker."""
	if ResourceLoader.load_threaded_get_status(scene_path) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
		ResourceLoader.load_threaded_request(scene_path, "", true)
	if _scan_task == -1 and _watch.is_empty() and _chunk_queue.is_empty():
		_scan_task = WorkerThreadPool.add_task(_scan_chunks.bind(scene_path), false, "LoadingScreen chunk scan")
		set_process(true)

func load_scene(scene_path: String) -> void:
	"""Cover the screen, load and switch to scene_path, warm it up, then reveal it."""
	if is_loading:
		return
	is_loading = true
	var started_at = Time.get_ticks_msec()

	# Blocks UIManager's pause/menu input and other SceneTransition users
	SceneTransition.is_transitioning = true
	var input_was_enabled = CameraManager.player_input_enabled
	CameraManager.set_player_input(false)

	_start_animation()
	var phase_at = Time.get_ticks_msec()
	var timings := []
	_phase = "load"
	_longest_frame_ms = 0.0
	_longest_frame_phase = ""
	_last_frame_us = Time.get_ticks_usec()
	var fade_in = create_tween()
	fade_in.tween_property(_root, "modulate:a", 1.0, FADE_IN_TIME)
	await fade_in.finished
	# The loading screen is silent: no sticker sounds, and the world's audio
	# (music, ambience, first-frame sounds) stays muted until it's revealed
	_was_muted = AudioServer.is_bus_mute(0)
	AudioServer.set_bus_mute(0, true)

	# 1. Background-thread load
	begin_preload(scene_path)
	while ResourceLoader.load_threaded_get_status(scene_path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await get_tree().process_frame
	var scene = ResourceLoader.load_threaded_get(scene_path) as PackedScene
	if scene == null:
		push_error("LoadingScreen: Failed to load scene: %s" % scene_path)
		_finish(input_was_enabled)
		return
	_collect_loaded_chunks(true)
	phase_at = _log_phase(timings, "load", phase_at)
	_phase = "instantiate"

	# 2. Build the scene's nodes on a worker thread (allowed for nodes outside
	# the tree), so the stickers keep moving; then enter it on the main thread
	var instance = await _instantiate_in_background(scene)
	phase_at = _log_phase(timings, "instantiate", phase_at)
	_phase = "enter tree"
	if instance == null:
		push_error("LoadingScreen: Failed to instantiate scene: %s" % scene_path)
		_finish(input_was_enabled)
		return
	# Nothing 3D gets drawn until the warm-up below starts compiling the world's
	# materials a few at a time. Otherwise the first frame draws (and compiles)
	# everything the player can see at once, and the stickers stop dead.
	_hold_3d_off()
	_pause_scene_views(instance)
	var restore_done := [false]
	if WorldStateManager:
		WorldStateManager.restore_finished.connect(func(): restore_done[0] = true, CONNECT_ONE_SHOT)
	var error = get_tree().change_scene_to_node(instance)
	if error != OK:
		push_error("LoadingScreen: Failed to change scene (Error code: %d)" % error)
		instance.free()
		_finish(input_was_enabled)
		return
	await get_tree().process_frame
	await get_tree().process_frame
	# In case the new scene's setup turned input back on, keep it off until revealed
	CameraManager.set_player_input(false)
	phase_at = _log_phase(timings, "enter tree", phase_at)

	# The save restore spreads over frames (paintings, stickers, bought props,
	# visitors). Wait for it so the warm-up sees everything that will be on show.
	_phase = "save restore"
	await _wait_for_restore(restore_done)
	phase_at = _log_phase(timings, "save restore", phase_at)

	# 3. Compile every material now, a few per frame, not mid-play
	_phase = "material warm-up"
	var warmed = await _warm_up_materials()
	phase_at = _log_phase(timings, "material warm-up (%d)" % warmed, phase_at)
	_release_3d()  # In case there was nothing to warm up
	_resume_scene_views()

	# Then look all the way around the player for anything still uncompiled
	_phase = "shader sweep"
	await _warm_up_shaders()
	phase_at = _log_phase(timings, "shader sweep", phase_at)
	_phase = "settle"

	# 4. Hold until the world runs smoothly (first-frame scripts, streaming, etc.)
	await _wait_for_smooth_frames()
	phase_at = _log_phase(timings, "settle", phase_at)
	_phase = "flush"

	# Leftover chunk stickers go down quickly, then reveal
	_flushing = true
	var flush_deadline = Time.get_ticks_msec() + FLUSH_TIMEOUT * 1000.0
	while (not _chunk_queue.is_empty() and Time.get_ticks_msec() < flush_deadline) \
			or Time.get_ticks_msec() - started_at < MIN_DISPLAY_TIME * 1000.0:
		await get_tree().process_frame
	_log_phase(timings, "flush", phase_at)

	var shown_for = (Time.get_ticks_msec() - _shown_at) / 1000.0
	_save_expected_time(shown_for)
	var summary = "[LoadingScreen] %.1fs total: %s. Longest frame %.0f ms (%s)" % [
		shown_for, ", ".join(timings), _longest_frame_ms, _longest_frame_phase]
	print(summary)
	if DebugLogger and not OS.has_feature("editor"):
		DebugLogger.write_log(summary)

	_finish(input_was_enabled)

func _log_phase(timings: Array, phase: String, since: int) -> int:
	var now = Time.get_ticks_msec()
	timings.append("%s %.1fs" % [phase, (now - since) / 1000.0])
	return now

func _instantiate_in_background(scene: PackedScene) -> Node:
	var result := []
	var task = WorkerThreadPool.add_task(func(): result.append(scene.instantiate()), true, "LoadingScreen instantiate")
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	return result[0] if not result.is_empty() else null

func _load_expected_time() -> float:
	var stats = ConfigFile.new()
	if stats.load(STATS_PATH) != OK:
		return DEFAULT_EXPECTED_TIME
	return clampf(float(stats.get_value("timing", "last_load_seconds", DEFAULT_EXPECTED_TIME)), 2.0, 60.0)

func _save_expected_time(seconds: float) -> void:
	var stats = ConfigFile.new()
	stats.load(STATS_PATH)
	stats.set_value("timing", "last_load_seconds", seconds)
	stats.save(STATS_PATH)

func _finish(input_was_enabled: bool) -> void:
	AudioServer.set_bus_mute(0, _was_muted)
	_release_3d()
	_resume_scene_views()
	_phase = ""
	CameraManager.set_player_input(input_was_enabled)
	SceneTransition.is_transitioning = false
	var fade_out = create_tween()
	fade_out.tween_property(_root, "modulate:a", 0.0, FADE_OUT_TIME)
	await fade_out.finished
	_stop_animation()
	is_loading = false
	finished.emit()

# --- Warm-up ---

func _warm_up_shaders() -> void:
	"""Turn a camera all the way around the player over a few dozen frames.
	Godot compiles a material's shader the first time it is drawn, which is
	what makes the first look around the studio stutter."""
	var viewport = get_viewport()
	var player_cam = viewport.get_camera_3d()
	var scene = get_tree().current_scene
	if player_cam == null or scene == null:
		return

	var sweep_cam = Camera3D.new()
	sweep_cam.fov = SWEEP_FOV
	sweep_cam.near = player_cam.near
	sweep_cam.far = player_cam.far
	sweep_cam.cull_mask = player_cam.cull_mask
	sweep_cam.environment = player_cam.environment
	sweep_cam.attributes = player_cam.attributes
	scene.add_child(sweep_cam)
	sweep_cam.global_position = player_cam.global_position
	sweep_cam.make_current()

	var base_yaw = player_cam.global_rotation.y
	for pitch in SWEEP_PITCHES:
		for step in range(SWEEP_YAW_STEPS):
			sweep_cam.global_rotation = Vector3(deg_to_rad(pitch), base_yaw + step * TAU / SWEEP_YAW_STEPS, 0.0)
			await RenderingServer.frame_post_draw

	if is_instance_valid(player_cam):
		player_cam.make_current()
	sweep_cam.queue_free()
	await RenderingServer.frame_post_draw

func _wait_for_restore(restore_done: Array) -> void:
	if not WorldStateManager:
		return
	var started_at = Time.get_ticks_msec()
	while not restore_done[0]:
		var waited = (Time.get_ticks_msec() - started_at) / 1000.0
		if waited > RESTORE_TIMEOUT:
			break
		if waited > RESTORE_START_WAIT and not WorldStateManager.is_restoring():
			break  # This scene doesn't restore a save
		await get_tree().process_frame

func _hold_3d_off() -> void:
	if _3d_held_off:
		return
	var viewport = get_viewport()
	_3d_was_disabled = viewport.disable_3d
	viewport.disable_3d = true
	_3d_held_off = true

func _release_3d() -> void:
	if not _3d_held_off:
		return
	get_viewport().disable_3d = _3d_was_disabled
	_3d_held_off = false

func _pause_scene_views(scene: Node) -> void:
	"""Mirrors and other in-world cameras would draw the whole room on the
	first frame no matter what; they wait until the warm-up is done"""
	_paused_views.clear()
	for node in scene.find_children("*", "SubViewport", true, false):
		var view := node as SubViewport
		if view.own_world_3d or view.find_children("*", "Camera3D", true, false).is_empty():
			continue
		_paused_views[view] = view.render_target_update_mode
		view.render_target_update_mode = SubViewport.UPDATE_DISABLED

func _resume_scene_views() -> void:
	for view in _paused_views:
		if is_instance_valid(view):
			view.render_target_update_mode = _paused_views[view]
	_paused_views.clear()

func _warm_up_materials() -> int:
	"""Show the camera one object for each distinct look in the world
	(material, mesh format, lightmapped or not...), with everything else hidden
	from it, as many per frame as keeps frames short. Each draw compiles that
	look's shaders, so by the end the world can be drawn without long compile
	freezes. Returns how many looks were drawn.
	It has to be the game's own viewport: an off-screen SubViewport compiles
	different shader variants and leaves most of the freeze for later."""
	var viewport = get_viewport()
	var player_cam = viewport.get_camera_3d()
	var scene = get_tree().current_scene
	if player_cam == null or scene == null:
		return 0

	# Lights (and probes, decals, lightmaps...) count only if the camera sees
	# them too: shaders compile differently with no lights in view
	var bit = 1 << (WARM_LAYER - 1)
	var lit: Array[VisualInstance3D] = []
	for node in scene.find_children("*", "VisualInstance3D", true, false):
		if not node is GeometryInstance3D and node.is_visible_in_tree() and not (node.layers & bit):
			node.layers |= bit
			lit.append(node)
	# A reflection probe draws the whole room into itself the first time it is
	# seen, compiling everything at once. Until the end it only sees what is
	# being warmed, refreshed every frame; put back, it redraws for real.
	var probes := {}
	for node in lit:
		if node is ReflectionProbe:
			probes[node] = [node.cull_mask, node.update_mode]
			node.cull_mask = bit
			node.update_mode = ReflectionProbe.UPDATE_ALWAYS

	var todo: Array[GeometryInstance3D] = []
	var seen := {}
	for node in scene.find_children("*", "GeometryInstance3D", true, false):
		var geometry := node as GeometryInstance3D
		if geometry.layers == 0 or not geometry.is_visible_in_tree():
			continue  # Never drawn (e.g. CSG shapes the baked meshes stand in for)
		if geometry.get_viewport() != viewport:
			continue  # Inside the game's own SubViewports, which draw themselves
		var key = _look_key(geometry)
		if key == "" or seen.has(key):
			continue
		seen[key] = true
		todo.append(geometry)
		if todo.size() >= MAX_WARM_MATERIALS:
			break
	if todo.is_empty():
		_unborrow_layer(lit, bit, probes)
		return 0

	var cam = Camera3D.new()
	cam.fov = SWEEP_FOV
	cam.cull_mask = bit  # Sees only what's being warmed this frame
	cam.environment = player_cam.environment
	cam.attributes = player_cam.attributes
	scene.add_child(cam)
	cam.make_current()
	_release_3d()

	var eye = player_cam.global_position
	var deadline = Time.get_ticks_msec() + WARM_TIMEOUT * 1000.0
	var per_frame = 1
	var index = 0
	var drawn = 0
	var last = Time.get_ticks_usec()
	while index < todo.size() and Time.get_ticks_msec() < deadline:
		var batch: Array[GeometryInstance3D] = []
		var box := AABB()
		while index < todo.size() and batch.size() < per_frame:
			var geometry = todo[index]
			index += 1
			if not is_instance_valid(geometry) or not geometry.is_inside_tree():
				continue
			var geometry_box: AABB = geometry.global_transform * geometry.get_aabb()
			box = geometry_box if batch.is_empty() else box.merge(geometry_box)
			geometry.layers |= bit
			batch.append(geometry)
		if batch.is_empty():
			break
		_frame_camera(cam, box, eye)
		await RenderingServer.frame_post_draw
		for geometry in batch:
			if is_instance_valid(geometry):
				geometry.layers &= ~bit
		drawn += batch.size()

		var now = Time.get_ticks_usec()
		var frame_ms = (now - last) / 1000.0
		last = now
		if frame_ms > WARM_SLOW_FRAME_MS:
			per_frame = maxi(1, per_frame / 2)
		elif frame_ms < WARM_FAST_FRAME_MS:
			per_frame = mini(WARM_MAX_PER_FRAME, per_frame + 1)

	_unborrow_layer(lit, bit, probes)
	if is_instance_valid(player_cam):
		player_cam.make_current()
	cam.queue_free()
	return drawn

func _unborrow_layer(nodes: Array, bit: int, probes: Dictionary) -> void:
	for node in nodes:
		if is_instance_valid(node):
			node.layers &= ~bit
	for probe in probes:
		if is_instance_valid(probe):
			probe.cull_mask = probes[probe][0]
			probe.update_mode = probes[probe][1]

func _frame_camera(cam: Camera3D, box: AABB, eye: Vector3) -> void:
	"""Point cam at box from the player's side, far enough back to see all of it"""
	var center = box.get_center()
	var reach = maxf(box.size.length(), 0.5)  # Whole box in view at SWEEP_FOV
	var dir = eye - center
	dir = dir.normalized() if dir.length() > 0.01 else Vector3(0.0, 0.3, 1.0).normalized()
	var spot = center + dir * reach
	cam.near = 0.05
	cam.far = reach + box.size.length() + 10.0
	var up = Vector3.UP if absf(dir.y) < 0.99 else Vector3.FORWARD
	cam.look_at_from_position(spot, center, up)

func _look_key(geometry: GeometryInstance3D) -> String:
	"""What decides which shaders drawing this compiles: its kind, materials,
	mesh formats, lightmap and shadow settings. Two objects with the same key
	only need to be drawn once."""
	var parts: Array = [geometry.get_class(), geometry.gi_mode, geometry.cast_shadow,
		geometry.material_override.get_instance_id() if geometry.material_override else 0,
		geometry.material_overlay.get_instance_id() if geometry.material_overlay else 0]
	var mesh: Mesh = null
	if geometry is MeshInstance3D:
		var mesh_instance := geometry as MeshInstance3D
		mesh = mesh_instance.mesh
		if mesh == null:
			return ""
		for surface in range(mesh.get_surface_count()):
			var material = mesh_instance.get_active_material(surface)
			parts.append(material.get_instance_id() if material else 0)
	elif geometry is MultiMeshInstance3D:
		var multimesh = (geometry as MultiMeshInstance3D).multimesh
		mesh = multimesh.mesh if multimesh else null
		if mesh == null:
			return ""
		parts.append([multimesh.use_colors, multimesh.use_custom_data])
		for surface in range(mesh.get_surface_count()):
			var material = mesh.surface_get_material(surface)
			parts.append(material.get_instance_id() if material else 0)
	elif geometry is GPUParticles3D:
		var particles := geometry as GPUParticles3D
		parts.append(particles.process_material.get_instance_id() if particles.process_material else 0)
		for pass_index in range(particles.draw_passes):
			var pass_mesh = particles.get_draw_pass_mesh(pass_index)
			if pass_mesh:
				for surface in range(pass_mesh.get_surface_count()):
					var material = pass_mesh.surface_get_material(surface)
					parts.append(material.get_instance_id() if material else 0)
	elif geometry is CPUParticles3D:
		var cpu_mesh = (geometry as CPUParticles3D).mesh
		if cpu_mesh:
			for surface in range(cpu_mesh.get_surface_count()):
				var material = cpu_mesh.surface_get_material(surface)
				parts.append(material.get_instance_id() if material else 0)
	elif geometry is SpriteBase3D:
		var sprite := geometry as SpriteBase3D
		parts.append([sprite.billboard, sprite.transparent, sprite.shaded, sprite.double_sided,
			sprite.alpha_cut, sprite.texture_filter])
	elif geometry is Label3D:
		var label := geometry as Label3D
		parts.append([label.billboard, label.shaded, label.double_sided, label.alpha_cut,
			label.texture_filter, label.outline_size > 0])
	else:
		parts.append(geometry.get_instance_id())  # Unknown kind: draw each one
	if mesh is ArrayMesh:
		for surface in range(mesh.get_surface_count()):
			parts.append((mesh as ArrayMesh).surface_get_format(surface))
	return str(parts)

func _wait_for_smooth_frames() -> void:
	var deadline = Time.get_ticks_msec() + SETTLE_TIMEOUT * 1000.0
	var smooth_count = 0
	var last = Time.get_ticks_usec()
	while smooth_count < SMOOTH_FRAMES_NEEDED and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		var now = Time.get_ticks_usec()
		var frame_ms = (now - last) / 1000.0
		last = now
		smooth_count = smooth_count + 1 if frame_ms < SMOOTH_FRAME_MS else 0

# --- Data chunks ---

func _scan_chunks(scene_path: String) -> void:
	"""Worker thread: list every file the scene depends on, recursively"""
	var found: Array = []
	var seen = {scene_path: true}
	var pending: Array[String] = [scene_path]
	while not pending.is_empty() and found.size() < MAX_CHUNKS:
		var path = pending.pop_back()
		for dependency in ResourceLoader.get_dependencies(path):
			var dep_path = _dependency_path(dependency)
			if dep_path == "" or seen.has(dep_path):
				continue
			seen[dep_path] = true
			found.append({"path": dep_path, "size": _data_size(dep_path), "folder": dep_path.get_base_dir()})
			pending.append(dep_path)
	_watch = found

func _dependency_path(dependency: String) -> String:
	"""Dependencies come back as 'uid::type::path' (or just 'path')"""
	for part in dependency.split("::"):
		if part.begins_with("res://"):
			return part
	if dependency.begins_with("uid://"):
		var id = ResourceUID.text_to_id(dependency.get_slice("::", 0))
		if ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return ""

func _data_size(path: String) -> int:
	"""Bytes on disk, following the import remap in exported builds"""
	if FileAccess.file_exists(path):
		return FileAccess.get_size(path)
	var import_file = ConfigFile.new()
	if import_file.load(path + ".import") == OK:
		var imported = str(import_file.get_value("remap", "path", ""))
		if imported != "" and FileAccess.file_exists(imported):
			return FileAccess.get_size(imported)
	return 50000

func _collect_loaded_chunks(take_all: bool = false) -> void:
	"""Move chunks that are now in memory to the sticker queue. Checks a slice
	of the list each frame; take_all flushes it once the scene has loaded."""
	if _scan_task != -1:
		if not WorkerThreadPool.is_task_completed(_scan_task):
			return
		WorkerThreadPool.wait_for_task_completion(_scan_task)
		_scan_task = -1
	if _watch.is_empty():
		return
	if take_all:
		_chunk_queue.append_array(_watch)
		_watch.clear()
		return
	var checks = mini(64, _watch.size())
	for i in range(checks):
		_watch_cursor = _watch_cursor % _watch.size()
		var chunk = _watch[_watch_cursor]
		if ResourceLoader.has_cached(chunk.path):
			_chunk_queue.append(chunk)
			_watch.remove_at(_watch_cursor)
			if _watch.is_empty():
				return
		else:
			_watch_cursor += 1

# --- Sticker animation ---

func _start_animation() -> void:
	_textures.clear()
	if StickerLibrary:
		for definition in StickerLibrary.sticker_library:
			if definition.texture:
				_textures.append(definition.texture)
	for child in _sticker_layer.get_children():
		child.queue_free()
	_root.modulate.a = 0.0
	_folder_spots.clear()
	_shown_at = Time.get_ticks_msec()
	_expected_time = _load_expected_time()
	_sticker_allowance = 0.0
	_flushing = false
	visible = true
	set_process(true)

func _stop_animation() -> void:
	set_process(false)
	visible = false
	_watch.clear()
	_chunk_queue.clear()
	for child in _sticker_layer.get_children():
		child.queue_free()

func _process(delta: float) -> void:
	# Wall clock, since Godot caps delta after a long frame
	var now_us = Time.get_ticks_usec()
	var frame_ms = (now_us - _last_frame_us) / 1000.0
	_last_frame_us = now_us
	if _phase != "" and frame_ms > _longest_frame_ms:
		_longest_frame_ms = frame_ms
		_longest_frame_phase = _phase
	_collect_loaded_chunks()
	if not visible:
		return  # Tracking chunks before the screen shows; they're placed once it does

	# One sticker per chunk, paced so the chunks still to come spread over the
	# time this load is expected to take. Files arrive in a rush, but the
	# warm-up after them is long, so this keeps stickers going the whole time.
	var remaining = _chunk_queue.size() + _watch.size()
	var time_left: float
	if _flushing:
		time_left = FLUSH_TIME
	else:
		var elapsed = (Time.get_ticks_msec() - _shown_at) / 1000.0
		time_left = maxf(_expected_time - elapsed, 2.0)
	var rate = maxf(MIN_STICKER_RATE, remaining / time_left)
	# Clamp delta so a frozen frame doesn't turn into a burst
	_sticker_allowance = minf(_sticker_allowance + rate * minf(delta, 0.1), MAX_STICKERS_PER_FRAME)
	while _sticker_allowance >= 1.0:
		_sticker_allowance -= 1.0
		if not _chunk_queue.is_empty():
			_place_chunk_sticker(_chunk_queue.pop_front())
		else:
			_place_random_sticker()  # Nothing loaded right now; keep the screen alive

	_dots_timer += delta
	_label.visible_characters = 7 + int(_dots_timer * 3.0) % 4

func _text_rect() -> Rect2:
	"""Screen area the LOADING text covers, including the dots"""
	var font = _label.get_theme_font("font")
	var font_size = _label.get_theme_font_size("font_size")
	var text_size = font.get_string_size("LOADING...", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	return Rect2(_root.size * 0.5 - text_size * 0.5, text_size)

func _clear_of_text(spot: Vector2, radius: float) -> bool:
	"""Whether a sticker's bounding circle stays off the text"""
	var keep_out = _text_rect().grow(TEXT_CLEARANCE)
	return spot.distance_to(spot.clamp(keep_out.position, keep_out.end)) > radius

func _random_spot(center: Vector2, spread: float, radius: float) -> Variant:
	"""A sticker center near center (anywhere on screen if spread is 0) that
	stays off the text, or null"""
	var screen = _root.size
	for attempt in range(20):
		var spot: Vector2
		if spread > 0.0:
			spot = center + Vector2.from_angle(randf() * TAU) * spread * sqrt(randf())
			spot = spot.clamp(Vector2.ZERO, screen)
		else:
			spot = Vector2(randf_range(0.0, screen.x), randf_range(0.0, screen.y))
		if _clear_of_text(spot, radius):
			return spot
	return null

func _new_folder_spot(ui_scale: float) -> Vector2:
	"""Center for a new folder's cluster: on screen, off the text, and as far
	from the other folders as a handful of tries can find"""
	var inset = _root.size * 0.12
	var best = _root.size * 0.5
	var best_gap = -1.0
	for attempt in range(16):
		var spot = Vector2(randf_range(inset.x, _root.size.x - inset.x), randf_range(inset.y, _root.size.y - inset.y))
		if not _clear_of_text(spot, CLUSTER_SPREAD * ui_scale * 0.5):
			continue
		var gap = INF
		for other in _folder_spots.values():
			gap = minf(gap, spot.distance_to(other))
		if gap > best_gap:
			best = spot
			best_gap = gap
	return best

func _place_chunk_sticker(chunk: Dictionary) -> void:
	"""Sticker for one loaded file: picked by its path, sized by its bytes,
	placed around its folder's spot"""
	if _textures.is_empty():
		return
	var ui_scale = _root.size.y / 1080.0
	# ~1 KB files get the smallest stickers, ~10 MB the biggest
	var weight = clampf((log(maxf(chunk.size, 1.0)) / log(10.0) - 3.0) / 4.0, 0.0, 1.0)
	var target = lerpf(STICKER_SIZE_MIN, STICKER_SIZE_MAX, weight) * ui_scale

	if not _folder_spots.has(chunk.folder):
		_folder_spots[chunk.folder] = _new_folder_spot(ui_scale)
	var spot = _random_spot(_folder_spots[chunk.folder], CLUSTER_SPREAD * ui_scale, target * 0.5)
	if spot == null:
		return
	var texture: Texture2D = _textures[absi(hash(chunk.path)) % _textures.size()]
	_slap_sticker(texture, spot, target)

func _place_random_sticker() -> void:
	if _textures.is_empty():
		return
	var ui_scale = _root.size.y / 1080.0
	var target = randf_range(STICKER_SIZE_MIN, STICKER_SIZE_MAX) * ui_scale
	var spot = _random_spot(Vector2.ZERO, 0.0, target * 0.5)
	if spot != null:
		_slap_sticker(_textures.pick_random(), spot, target)

func _slap_sticker(texture: Texture2D, spot: Vector2, target: float) -> void:
	"""Place texture centered on spot with its longest side target px"""
	var tex_size = texture.get_size()
	if tex_size.x <= 0 or tex_size.y <= 0:
		return
	var final_scale = target / maxf(tex_size.x, tex_size.y)

	var sticker = Node2D.new()
	sticker.position = spot
	sticker.rotation = deg_to_rad(randf_range(-30.0, 30.0))

	var art = Sprite2D.new()
	art.texture = texture
	art.material = _art_material
	art.flip_h = randf() < 0.5
	sticker.add_child(art)

	_sticker_layer.add_child(sticker)
	while _sticker_layer.get_child_count() > MAX_STICKERS:
		var oldest = _sticker_layer.get_child(0)
		_sticker_layer.remove_child(oldest)
		oldest.queue_free()

	# Slap it down: start big and see-through, snap to size
	sticker.scale = Vector2.ONE * final_scale * 1.4
	sticker.modulate.a = 0.0
	var tween = sticker.create_tween().set_parallel(true)
	tween.tween_property(sticker, "scale", Vector2.ONE * final_scale, 0.14).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tween.tween_property(sticker, "modulate:a", 1.0, 0.06)
