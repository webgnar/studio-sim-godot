extends Node3D

## The paint plotter in the studio: a hanging two-belt plotter (polargraph)
## the player builds part by part from the shop (PlotterParts). Once every
## part is in, it paints the studio assistant's way (AutoplayPainter rounds,
## each round planned from what it has painted so far), one sticker at a time,
## every colour layer as real marker strokes (StickerVectorizer +
## PathPlanner), timed like the real machine (PlotPlayer / MotionEstimator).
##
## Press interact on the canvas to change the time-lapse speed (paused, 1×
## real time up to 10000×). Progress (the canvas and every sticker painted)
## is saved in user://canvas_wip/, so New Game wipes it.
##
## Machine space: see PaintPlotterModel. Place this node on a wall face at
## floor level, +z pointing into the room.

const SPEEDS := [0.0, 1.0, 10.0, 100.0, 1000.0, 10000.0]
const DEFAULT_SPEED_INDEX := 3            ## 100× when first switched on
const MARKER_MM := 2.0
const COLOUR_CHANGE_S := 60.0             ## parked while the marker is swapped
const PX_PER_MM := 1.0
const LOOKAHEAD := 2                      ## stickers planned ahead of the pen
const SAVE_DIR := "user://canvas_wip"
const SAVE_STATE := SAVE_DIR + "/paint_plotter.json"
const SAVE_CANVAS := SAVE_DIR + "/paint_plotter_canvas.png"
const SAVE_EVERY_S := 30.0
const VECTORS_PATH := "res://resources/plotter/sticker_vectors.bin"
const PEN_LIFT_M := 0.008                 ## how far the marker backs off the canvas

var machine := Polargraph.new()
var speed_index := 0
var renderer: StrokeRenderer

var _parts := {}             ## part id -> Node3D root
var _complete := false
var _canvas_mesh: MeshInstance3D
var _switch: Node            ## PaintPlotterSwitch (interaction)

# Painting state
var _painter := AutoplayPainter.new()
var _painter_ready := false
var _warmed := 0
var _painted: Array = []     ## stickers fully painted, as saved stamps {id, pos, rot, size}
var _queue: Array = []       ## this round's stickers still to plan, machine stamps
var _planned: Array = []     ## planned stickers: {stamp, layers}
var _player: PlotPlayer
var _current: Dictionary = {}
var _stamp_t := 0.0
var _park_s := 0.0           ## colour change wait before the next sticker starts
var _pos := Vector2.ZERO     ## gondola, canvas mm
var _pen_down := false
var _colour := Color(0.1, 0.1, 0.1)
var _machine_s := 0.0        ## machine time painted so far
var _round := 0

# Background work
var _task := -1
var _task_kind := ""
var _task_result: Variant = null
var _vectors := {}           ## sticker id -> {size, layers} (worker-owned once loaded)
var _vectors_loaded := false
var _save_timer := 0.0
var _dirty := false

# Rig
var _rig := {}
var _belt_slack := 0.0


func _ready() -> void:
	_build_parts()
	renderer = StrokeRenderer.new(machine.canvas_size, PX_PER_MM, MARKER_MM)
	renderer.paper = PaintPlotterModel.mat("canvas").albedo_color
	add_child(renderer)
	_attach_canvas_texture()
	_pos = Vector2(machine.canvas_size.x * 0.5, machine.canvas_size.y * 0.35)
	# Belt length from motor over the pulley to the counterweight clamp, per side
	var far := machine.xy_to_lengths(Vector2(machine.canvas_size.x, machine.canvas_size.y))
	_belt_slack = maxf(far.x, far.y) * 0.001 + 0.12
	_load_state()
	if has_node("/root/ShopManager"):
		ShopManager.item_purchased.connect(_on_item_purchased)
	_refresh_complete()
	_update_rig()


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _dirty:
		_save_state(true)


# ============================================================================
# Parts
# ============================================================================

func _build_parts() -> void:
	var builders := {
		"plotter_rail": PaintPlotterModel.build_rail,
		"plotter_motors": PaintPlotterModel.build_motors,
		"plotter_pulleys": PaintPlotterModel.build_pulleys,
		"plotter_belt": PaintPlotterModel.build_belt,
		"plotter_counterweights": PaintPlotterModel.build_counterweights,
		"plotter_gondola": PaintPlotterModel.build_gondola,
		"plotter_servo": PaintPlotterModel.build_servo,
		"plotter_controller": PaintPlotterModel.build_controller,
		"plotter_drivers": PaintPlotterModel.build_drivers,
		"plotter_psu": PaintPlotterModel.build_psu,
		"plotter_wiring": PaintPlotterModel.build_wiring,
		"plotter_sd": PaintPlotterModel.build_sd,
		"plotter_markers": PaintPlotterModel.build_markers,
	}
	for id in PlotterParts.ids():
		var root := Node3D.new()
		root.name = id
		# Hidden until bought: WorldSetup hides every shop_prop before the first
		# frame and ShopManager reveals the ones owned
		root.add_to_group("shop_prop")
		root.set_meta("shop_item_id", id)
		add_child(root)
		builders[id].call(root)
		_parts[id] = root
	# The marker in the gondola comes with the marker set
	PaintPlotterModel.build_marker(_parts["plotter_markers"])
	_rig = {
		"gondola": _parts["plotter_gondola"].get_node("Gondola"),
		"servo": _parts["plotter_servo"].get_node("Servo"),
		"marker": _parts["plotter_markers"].get_node("Marker"),
		"active_l": _parts["plotter_belt"].get_node("ActiveL"),
		"active_r": _parts["plotter_belt"].get_node("ActiveR"),
		"drop_l": _parts["plotter_belt"].get_node("DropL"),
		"drop_r": _parts["plotter_belt"].get_node("DropR"),
		"weight_l": _parts["plotter_counterweights"].get_node("WeightL"),
		"weight_r": _parts["plotter_counterweights"].get_node("WeightR"),
		"spin_l": _parts["plotter_pulleys"].get_node("PulleyL/Spin"),
		"spin_r": _parts["plotter_pulleys"].get_node("PulleyR/Spin"),
		"servo_lead": _parts["plotter_wiring"].get_node("ServoLead"),
		"led": _parts["plotter_controller"].get_node("Board/Led"),
	}
	# Interact on the canvas board: parts count, or the speed once it's built
	var board: MeshInstance3D = _parts["plotter_rail"].get_node("CanvasBoard")
	var body := StaticBody3D.new()
	body.collision_layer = 8
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(1.83, 1.22, 0.03)
	shape.shape = bs
	body.add_child(shape)
	body.position = board.position
	_parts["plotter_rail"].add_child(body)
	_switch = preload("res://scripts/plotter/PaintPlotterSwitch.gd").new()
	_switch.plotter = self
	_parts["plotter_rail"].add_child(_switch)


func _attach_canvas_texture() -> void:
	# The painted surface: a quad just in front of the board showing the ink
	_canvas_mesh = MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(1.83, 1.22)
	_canvas_mesh.mesh = quad
	_canvas_mesh.position = Vector3(0, PaintPlotterModel.CANVAS_BOTTOM + 0.61, PaintPlotterModel.CANVAS_FACE_Z)
	var m := StandardMaterial3D.new()
	m.albedo_texture = renderer.get_texture()
	# A viewport texture has no mipmaps: sample it plainly, or it reads as
	# bare paper from across the room
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	m.roughness = 0.85
	_canvas_mesh.material_override = m
	_parts["plotter_rail"].add_child(_canvas_mesh)


func _on_item_purchased(item_id: String) -> void:
	if PlotterParts.is_part(item_id):
		_refresh_complete()
		_update_rig()


func _refresh_complete() -> void:
	var was := _complete
	_complete = PlotterParts.missing().is_empty()
	if _complete and not was and speed_index == 0 and not FileAccess.file_exists(SAVE_STATE):
		speed_index = DEFAULT_SPEED_INDEX   # switches itself on the first time it's finished
	_update_switch_text()


func missing_parts() -> Array:
	return PlotterParts.missing()


func is_complete() -> bool:
	return _complete


func speed() -> float:
	return SPEEDS[speed_index] if _complete else 0.0


func cycle_speed() -> void:
	if not _complete:
		return
	speed_index = (speed_index + 1) % SPEEDS.size()
	_dirty = true
	_update_switch_text()


func status_text() -> String:
	if not _complete:
		var missing := PlotterParts.missing()
		var have := PlotterParts.PARTS.size() - missing.size()
		var names: Array = missing.slice(0, 2).map(func(id): return PlotterParts.display_name(id))
		var more := "" if missing.size() <= 2 else " +%d more" % (missing.size() - 2)
		return "Paint plotter: %d of %d parts. Needs %s%s" % [have, PlotterParts.PARTS.size(), ", ".join(names), more]
	var s: float = SPEEDS[speed_index]
	var state := "Paused" if s == 0.0 else ("Real time" if s == 1.0 else "%d× time-lapse" % int(s))
	return "Plotter: %s (change speed). Round %d, sticker %d, %s painted" % [state, maxi(_round, 1), _painted.size() + 1, _duration(_machine_s)]


func _update_switch_text() -> void:
	if _switch:
		_switch.interaction_text = status_text()


static func _duration(s: float) -> String:
	var h := int(s / 3600.0)
	if h >= 24:
		return "%dd %dh" % [h / 24, h % 24]
	return "%dh %02dm" % [h, int(s / 60.0) % 60]


# ============================================================================
# Painting
# ============================================================================

func _process(delta: float) -> void:
	_poll_task()
	# Only redraw the canvas while ink is going down (or it's being wiped)
	var drawing := not renderer.is_ready() or (_complete and speed() > 0.0)
	renderer.render_target_update_mode = SubViewport.UPDATE_ALWAYS if drawing else SubViewport.UPDATE_DISABLED
	if not _complete:
		return
	_save_timer += delta
	if _save_timer >= SAVE_EVERY_S:
		_save_timer = 0.0
		if _dirty:
			_save_state(false)
	if Engine.get_process_frames() % 30 == 0:
		_update_switch_text()
	if not _vectors_loaded:
		_start_task("vectors", _load_vectors)
		return
	if not _painter_ready:
		_warm_up_painter()
		return
	_feed_planner()
	var s := speed()
	if s > 0.0 and renderer.is_ready():
		_run_machine(delta * s)
	_update_rig()


func _warm_up_painter() -> void:
	if not has_node("/root/StickerLibrary"):
		return
	var library: Array = StickerLibrary.sticker_library
	# One sticker a frame, so looking at them all never stalls a frame
	if _warmed < library.size():
		_painter.warm_up(_warmed)
		_warmed += 1
		return
	var placed: Array[Dictionary] = []
	for st in _painted:
		var idx := _sticker_index(st.id)
		if idx >= 0:
			placed.append({"sticker": idx, "pos": Vector2(st.pos[0], st.pos[1]), "rot": st.rot, "size": st.size, "ponder": false, "precise": false})
	_painter.begin_assistant(machine.canvas_size.y / machine.canvas_size.x, placed, _style())
	_painter_ready = true


func _style() -> String:
	var s: String = AutomationManager.assistant_style if has_node("/root/AutomationManager") else "studio"
	return "studio" if s == "random" else s


func _sticker_index(id: String) -> int:
	var library: Array = StickerLibrary.sticker_library
	for i in library.size():
		if library[i].id == id:
			return i
	return -1


## Keeps the next few stickers planned ahead of the pen.
func _feed_planner() -> void:
	if _task >= 0:
		return
	if _queue.is_empty() and _planned.is_empty() and _current.is_empty():
		_start_task("round", _plan_round_task)
		return
	if _queue.is_empty() or _planned.size() >= LOOKAHEAD:
		return
	var stamp: Dictionary = _queue.pop_front()
	var start: Vector2 = _planned[-1].end if not _planned.is_empty() else (_current.end if not _current.is_empty() else _pos)
	var img: Image = null
	var idx: int = stamp.sticker
	var id: String = StickerLibrary.sticker_library[idx].id
	if not _vectors.has(id):
		# A custom sticker: trace it here (the texture is only safe to read on
		# the main thread)
		var tex: Texture2D = StickerLibrary.sticker_library[idx].texture
		img = tex.get_image() if tex else null
		if img and img.is_compressed():
			img.decompress()
	_start_task("stamp", _plan_stamp_task.bind(stamp, id, start, img))


## Worker: the painter plans a round from the stickers on the canvas; take
## all of it (undos resolved) so the machine never has to un-paint.
func _plan_round_task() -> void:
	_painter.plan_round()
	var stamps: Array = []
	var guard := 0
	while guard < 5000:
		guard += 1
		var s := _painter.assistant_stroke()
		if s.has("action"):
			if not stamps.is_empty():
				stamps.pop_back()
		else:
			stamps.append(s)
		if _painter.needs_round():
			break
	_task_result = stamps


## Worker: one sticker's colour layers as marker strokes, planned from `start`.
func _plan_stamp_task(stamp: Dictionary, id: String, start: Vector2, img: Image) -> void:
	if not _vectors.has(id):
		var vz := StickerVectorizer.new()
		_vectors[id] = vz.vectorize(img) if img else {"size": Vector2.ONE, "layers": []}
	var v: Dictionary = _vectors[id]
	var canvas := machine.canvas_size
	var centre := Vector2(stamp.pos.x * canvas.x, stamp.pos.y * canvas.y)
	var longest: float = stamp.size * canvas.x
	var mm: float = longest / maxf(v.size.x, v.size.y)
	var planner := PathPlanner.new(machine)
	planner.merge_distance = MARKER_MM * 0.25
	planner.low_quality = PathPlanner.LowQuality.KEEP
	planner.return_home = false
	var pos := start
	var layers: Array = []
	for L in v.layers:
		var placed := StickerVectorizer.transform_polylines(L.polygons, v.size, centre, stamp.rot, mm)
		var strokes := StickerVectorizer.paint_strokes(placed, MARKER_MM)
		if strokes.is_empty():
			continue
		planner.home = pos
		var moves := planner.plan(strokes)
		if moves.is_empty():
			continue
		layers.append({"color": L.color, "lines": _down_runs(moves)})
		pos = Vector2(moves[-1].x, moves[-1].y)
	_task_result = {"stamp": stamp, "id": id, "layers": layers, "start": start, "end": pos}


static func _down_runs(moves: Array) -> Array:
	var runs := []
	var cur := PackedVector2Array()
	var prev := Vector2.ZERO
	for m in moves:
		if m.tool_down:
			if cur.is_empty():
				cur.append(prev)
			cur.append(Vector2(m.x, m.y))
		elif not cur.is_empty():
			runs.append(cur)
			cur = PackedVector2Array()
		prev = Vector2(m.x, m.y)
	if not cur.is_empty():
		runs.append(cur)
	return runs


func _load_vectors() -> void:
	var f := FileAccess.open_compressed(VECTORS_PATH, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	_task_result = f.get_var() if f else {}


func _start_task(kind: String, fn: Callable) -> void:
	if _task >= 0:
		return
	_task_kind = kind
	_task_result = null
	_task = WorkerThreadPool.add_task(fn, false, "Paint plotter " + kind)


func _poll_task() -> void:
	if _task < 0 or not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	match _task_kind:
		"vectors":
			_vectors = _task_result if _task_result is Dictionary else {}
			_vectors_loaded = true
			if _vectors.is_empty():
				push_warning("PaintPlotter: no baked sticker vectors at " + VECTORS_PATH)
		"round":
			_queue = _task_result if _task_result is Array else []
			_round += 1
			print("PaintPlotter: round %d planned, %d stickers" % [_round, _queue.size()])
		"stamp":
			if _task_result is Dictionary:
				_planned.append(_task_result)


## Runs the machine forward by `dt` seconds of machine time.
func _run_machine(dt: float) -> void:
	var budget := dt
	var guard := 0
	while budget > 0.0 and guard < 64:
		guard += 1
		if _current.is_empty():
			if _planned.is_empty():
				return   # still planning: the gondola waits where it is
			_start_next()
			continue
		if _park_s > 0.0:
			var wait := minf(_park_s, budget)
			_park_s -= wait
			budget -= wait
			_machine_s += wait
			continue
		var left := _player.total_time - _stamp_t
		var step := minf(left, budget)
		_stamp_t += step
		budget -= step
		_machine_s += step
		renderer.paint(_player.advance_to(_stamp_t))
		_pos = _player.position
		_pen_down = _player.pen_down
		if _player.current_layer >= 0:
			_set_colour(_player.layer_color(_player.current_layer))
		if _player.done():
			_finish_current()
	_dirty = true


func _start_next() -> void:
	_current = _planned.pop_front()
	_player = PlotPlayer.new()
	_player.colour_change_s = COLOUR_CHANGE_S
	_player.setup(_current.layers, _pos)
	_stamp_t = 0.0
	_park_s = 0.0
	if not _current.layers.is_empty():
		var first: Color = _current.layers[0].color
		if not first.is_equal_approx(_colour):
			_park_s = COLOUR_CHANGE_S


func _finish_current() -> void:
	var st: Dictionary = _current.stamp
	_painted.append({"id": _current.id, "pos": [st.pos.x, st.pos.y], "rot": st.rot, "size": st.size})
	_current = {}
	_player = null
	_pen_down = false


func _set_colour(c: Color) -> void:
	if c.is_equal_approx(_colour):
		return
	_colour = c
	var m: StandardMaterial3D = _rig.marker.get_meta("colour_mat")
	m.albedo_color = c


# ============================================================================
# Rig: belts, counterweights, gondola, pen lift
# ============================================================================

func _update_rig() -> void:
	if _rig.is_empty():
		return
	var g := PaintPlotterModel.canvas_to_local(_pos, PaintPlotterModel.BELT_Z)
	_rig.gondola.position = g
	_rig.servo.position = g
	var lift := 0.0 if _pen_down else PEN_LIFT_M
	_rig.marker.position = Vector3(g.x, g.y, PaintPlotterModel.CANVAS_FACE_Z + lift)
	_rig.servo.get_node("Horn").rotation_degrees.z = 0.0 if _pen_down else 35.0
	var mx := PaintPlotterModel.MOTOR_X
	var my := PaintPlotterModel.MOTOR_Y
	var r := PaintPlotterModel.PULLEY_R
	var z := PaintPlotterModel.BELT_Z
	var lengths := machine.xy_to_lengths(_pos) * 0.001
	for side in [["l", -1.0, lengths.x], ["r", 1.0, lengths.y]]:
		var sx: float = side[1]
		var length: float = side[2]
		# Active run: from the pulley's inner tangent down to the gondola
		PaintPlotterModel.set_span(_rig["active_" + side[0]], Vector3(sx * mx, my, z), g)
		# Free run: down the outer side to the counterweight
		var drop := clampf(_belt_slack - length, 0.05, my - 0.2)
		var top := Vector3(sx * (mx + r), my, z)
		var bottom := Vector3(sx * (mx + r), my - drop, z)
		PaintPlotterModel.set_span(_rig["drop_" + side[0]], top, bottom)
		_rig["weight_" + side[0]].position = bottom
		# Pulley turns with the belt: 40 mm of belt a turn
		_rig["spin_" + side[0]].rotation.z = -sx * length / (2.0 * PI * r)
	# Servo lead rides beside the left belt down to the servo
	PaintPlotterModel.set_span(_rig.servo_lead, Vector3(-mx + 0.012, my - 0.005, z + 0.006), g + Vector3(-0.006, 0.07, 0.006))
	_rig.led.material_override = PaintPlotterModel.mat("led_on" if speed() > 0.0 else "led_off")


# ============================================================================
# Save / load (user://canvas_wip is wiped on New Game)
# ============================================================================

func _save_state(final: bool) -> void:
	_dirty = false
	DirAccess.make_dir_recursive_absolute(SAVE_DIR)
	var f := FileAccess.open(SAVE_STATE, FileAccess.WRITE)
	if not f:
		return
	f.store_string(JSON.stringify({
		"version": 1,
		"speed_index": speed_index,
		"machine_s": _machine_s,
		"round": _round,
		"colour": _colour.to_html(false),
		"gondola": [_pos.x, _pos.y],
		"painted": _painted,
	}))
	f.close()
	# The canvas: a sticker half-painted when the game closes is painted again
	# in full next time (marker over marker, as the real machine would after a
	# restart)
	if renderer and renderer.is_ready() and not _painted.is_empty():
		var img := renderer.get_texture().get_image()
		if img:
			img.convert(Image.FORMAT_RGB8)   # the viewport's alpha is never written
			img.save_png(SAVE_CANVAS)
	if final:
		print("PaintPlotter: saved, %d stickers painted" % _painted.size())


func _load_state() -> void:
	if not FileAccess.file_exists(SAVE_STATE):
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(SAVE_STATE))
	if not data is Dictionary:
		return
	speed_index = clampi(int(data.get("speed_index", 0)), 0, SPEEDS.size() - 1)
	_machine_s = float(data.get("machine_s", 0.0))
	_round = int(data.get("round", 0))
	_painted = data.get("painted", [])
	var g: Array = data.get("gondola", [])
	if g.size() == 2:
		_pos = Vector2(g[0], g[1])
	_colour = Color.html(str(data.get("colour", "1a1a1a")))
	if FileAccess.file_exists(SAVE_CANVAS):
		var img := Image.load_from_file(ProjectSettings.globalize_path(SAVE_CANVAS))
		if img:
			renderer.base = ImageTexture.create_from_image(img)
