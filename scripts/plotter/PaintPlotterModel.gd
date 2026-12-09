class_name PaintPlotterModel
extends RefCounted

## Builds the paint plotter's 3D parts at real size (metres), one Node3D per
## shop part (see PlotterParts), so each part can be hidden until it's bought.
##
## Machine space: origin on the wall face at floor level, centred under the
## machine; +x to the right as you face the wall, +y up, +z out of the wall.
## The canvas hangs 0.80 m off the floor; the motors sit 450 mm above its top
## edge and 2440 mm apart, as in the simulator (Polargraph).

const CANVAS_MM := Vector2(1830.0, 1220.0)
## In the game the whole machine is shown this many times its real size
## (zack, 2026-12-09: "scale up the picture plane like 2x"). The drawing is
## planned and timed on the real 1830 x 1220 mm machine; only the 3D frame,
## canvas and belt runs are stretched. Parts (motors, gondola, boards) stay
## real size.
const GAME_SCALE := 2.0
const CANVAS_W := 1.83 * GAME_SCALE
const CANVAS_H := 1.22 * GAME_SCALE
const CANVAS_BOTTOM := 0.80
const CANVAS_TOP := CANVAS_BOTTOM + CANVAS_H
const CANVAS_FACE_Z := 0.030          ## front of the canvas board
const BELT_Z := 0.083                 ## plane the belts and gondola move in
const MOTOR_Y := CANVAS_TOP + 0.45 * GAME_SCALE
const MOTOR_X := 1.22 * GAME_SCALE
const RAIL_Y := MOTOR_Y + 0.08
const PULLEY_R := 0.00637             ## GT2 20T pitch radius
const CONTROLLER_POS := Vector3(-0.32, CANVAS_TOP + 0.24, 0.0)
const PSU_POS := Vector3(0.32, CANVAS_TOP + 0.24, 0.0)
## Control box (mode + speed dials) beside the canvas's left edge, at hand height
const CONTROL_BOX_POS := Vector3(-CANVAS_W * 0.5 - 0.155, 1.40, 0.0)
## The studio's wall outlet the power supply plugs into (south wall, under
## the canvas's right corner), machine space
const OUTLET_POS := Vector3(0.98, 0.60, 0.0)

# Materials, shared
static var _mats := {}


static func mat(key: String) -> StandardMaterial3D:
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	match key:
		"aluminium":
			m.albedo_color = Color(0.78, 0.79, 0.81); m.metallic = 0.85; m.roughness = 0.35
		"steel":
			m.albedo_color = Color(0.55, 0.56, 0.58); m.metallic = 0.9; m.roughness = 0.4
		"motor_black":
			m.albedo_color = Color(0.07, 0.07, 0.08); m.roughness = 0.5; m.metallic = 0.3
		"motor_stack":
			m.albedo_color = Color(0.62, 0.63, 0.66); m.metallic = 0.8; m.roughness = 0.45
		"belt":
			m.albedo_color = Color(0.05, 0.05, 0.05); m.roughness = 0.9
		"pla":
			m.albedo_color = Color(0.95, 0.42, 0.10); m.roughness = 0.6
		"pcb":
			m.albedo_color = Color(0.05, 0.18, 0.10); m.roughness = 0.55
		"pcb_blue":
			m.albedo_color = Color(0.08, 0.16, 0.42); m.roughness = 0.55
		"pcb_driver":
			m.albedo_color = Color(0.45, 0.07, 0.45); m.roughness = 0.55
		"chip":
			m.albedo_color = Color(0.03, 0.03, 0.03); m.roughness = 0.4
		"servo":
			m.albedo_color = Color(0.08, 0.08, 0.09); m.roughness = 0.5
		"horn":
			m.albedo_color = Color(0.92, 0.92, 0.9); m.roughness = 0.6
		"psu_dark":
			m.albedo_color = Color(0.22, 0.23, 0.25); m.metallic = 0.3; m.roughness = 0.6
		"psu":
			m.albedo_color = Color(0.70, 0.71, 0.72); m.metallic = 0.7; m.roughness = 0.5
		"cable":
			m.albedo_color = Color(0.06, 0.06, 0.06); m.roughness = 0.7
		"cable_servo":
			m.albedo_color = Color(0.55, 0.30, 0.10); m.roughness = 0.7
		"canvas":
			m.albedo_color = Color(0.96, 0.95, 0.92); m.roughness = 0.9
		"wood":
			m.albedo_color = Color(0.72, 0.56, 0.36); m.roughness = 0.8
		"sd":
			m.albedo_color = Color(0.10, 0.10, 0.12); m.roughness = 0.5
		"led_on":
			m.albedo_color = Color(0.2, 1.0, 0.3); m.emission_enabled = true; m.emission = Color(0.2, 1.0, 0.3); m.emission_energy_multiplier = 2.0
		"led_off":
			m.albedo_color = Color(0.1, 0.25, 0.12)
		"marker_tip":
			m.albedo_color = Color(0.95, 0.95, 0.95); m.roughness = 0.9
		"weight":
			m.albedo_color = Color(0.72, 0.73, 0.75); m.metallic = 0.7; m.roughness = 0.35
	_mats[key] = m
	return m


## Canvas mm (origin top-left, +y down) to machine space, at depth z.
static func canvas_to_local(p: Vector2, z: float = BELT_Z) -> Vector3:
	return Vector3((-CANVAS_MM.x * 0.0005 + p.x * 0.001) * GAME_SCALE, CANVAS_TOP - p.y * 0.001 * GAME_SCALE, z)


static func box(parent: Node3D, size: Vector3, pos: Vector3, material: String, node_name := "") -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var m := BoxMesh.new()
	m.size = size
	mi.mesh = m
	mi.material_override = mat(material)
	mi.position = pos
	if node_name != "":
		mi.name = node_name
	parent.add_child(mi)
	return mi


## A cylinder whose axis runs along z (out of the wall), or y if `upright`.
static func cyl(parent: Node3D, radius: float, length: float, pos: Vector3, material: String, upright := false, node_name := "") -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var m := CylinderMesh.new()
	m.top_radius = radius
	m.bottom_radius = radius
	m.height = length
	m.radial_segments = 20
	m.rings = 1
	mi.mesh = m
	mi.material_override = mat(material)
	mi.position = pos
	if not upright:
		mi.rotation_degrees = Vector3(90, 0, 0)
	if node_name != "":
		mi.name = node_name
	parent.add_child(mi)
	return mi


## A straight run of belt or cable: a unit-length box stretched between two
## points in the x/y plane (see set_span).
static func span(parent: Node3D, width_z: float, thickness: float, material: String, node_name := "") -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var m := BoxMesh.new()
	m.size = Vector3(thickness, 1.0, width_z)
	mi.mesh = m
	mi.material_override = mat(material)
	if node_name != "":
		mi.name = node_name
	parent.add_child(mi)
	return mi


static func set_span(mi: MeshInstance3D, a: Vector3, b: Vector3) -> void:
	var d := b - a
	var length := Vector2(d.x, d.y).length()
	if length < 1e-5:
		mi.visible = false
		return
	mi.visible = true
	var angle := atan2(-d.x, d.y)
	mi.transform = Transform3D(Basis(Vector3(0, 0, 1), angle) * Basis.from_scale(Vector3(1, length, 1)), (a + b) * 0.5)


## A cable along a fixed list of points (for wiring that doesn't move).
static func cable(parent: Node3D, points: Array, radius: float, material: String) -> void:
	for i in points.size() - 1:
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var mi := cyl(parent, radius, a.distance_to(b), (a + b) * 0.5, material, true)
		var dir := (b - a).normalized()
		var axis := Vector3.UP.cross(dir)
		if axis.length() > 1e-5:   # (straight up or down needs no turn)
			mi.basis = Basis(axis.normalized(), Vector3.UP.angle_to(dir))


# ----------------------------------------------------------------------------
# Parts. Each takes its part root (a Node3D in machine space) and fills it.
# ----------------------------------------------------------------------------

static func build_rail(root: Node3D) -> void:
	# 2040 extrusion: 2600 x 40 x 20 mm, slot lines front and top
	box(root, Vector3(2.6 * GAME_SCALE, 0.040, 0.020), Vector3(0, RAIL_Y, 0.010), "aluminium")
	for dy in [-0.010, 0.010]:
		box(root, Vector3(2.6 * GAME_SCALE, 0.006, 0.002), Vector3(0, RAIL_Y + dy, 0.0205), "steel")
	# End caps
	for sx in [-1, 1]:
		box(root, Vector3(0.004, 0.040, 0.020), Vector3(sx * 1.302 * GAME_SCALE, RAIL_Y, 0.010), "motor_black")
	# Motor brackets: 3 mm steel plates bolted to the front of the rail,
	# hanging down behind each motor
	for sx in [-1, 1]:
		var plate := box(root, Vector3(0.06, 0.135, 0.003), Vector3(sx * MOTOR_X, MOTOR_Y + 0.035, 0.0215), "steel")
		plate.name = "Bracket"
		for c in [Vector2(-0.02, RAIL_Y - 0.01), Vector2(0.02, RAIL_Y - 0.01), Vector2(-0.02, RAIL_Y + 0.01), Vector2(0.02, RAIL_Y + 0.01)]:
			cyl(root, 0.003, 0.003, Vector3(sx * MOTOR_X + c.x, c.y, 0.0245), "motor_black")
	# Wall anchors
	for x in [-1.0, -0.33, 0.33, 1.0]:
		cyl(root, 0.004, 0.004, Vector3(x, RAIL_Y, 0.0215), "steel")
	# The canvas board: 6 x 4 ft primed board on a wooden cleat
	var board := box(root, Vector3(CANVAS_W, CANVAS_H, 0.018), Vector3(0, CANVAS_BOTTOM + CANVAS_H * 0.5, CANVAS_FACE_Z - 0.012), "canvas")
	board.name = "CanvasBoard"
	box(root, Vector3(1.6 * GAME_SCALE, 0.06, 0.012), Vector3(0, CANVAS_TOP - 0.1, 0.006), "wood")


static func build_motors(root: Node3D) -> void:
	for sx in [-1, 1]:
		var m := Node3D.new()
		m.name = "MotorL" if sx < 0 else "MotorR"
		m.position = Vector3(sx * MOTOR_X, MOTOR_Y, 0.0)
		root.add_child(m)
		# 42.3 mm square, 48 mm long, shaft pointing out of the wall: black end
		# caps, silver stack in between
		box(m, Vector3(0.0423, 0.0423, 0.009), Vector3(0, 0, 0.0665), "motor_black")
		box(m, Vector3(0.0423, 0.0423, 0.030), Vector3(0, 0, 0.047), "motor_stack")
		box(m, Vector3(0.0423, 0.0423, 0.009), Vector3(0, 0, 0.0275), "motor_black")
		# Bevelled corners read as darker strips, and the 4 face screws
		for c in [Vector2(1, 1), Vector2(1, -1), Vector2(-1, 1), Vector2(-1, -1)]:
			box(m, Vector3(0.004, 0.004, 0.048), Vector3(c.x * 0.0195, c.y * 0.0195, 0.047), "motor_black")
			cyl(m, 0.0016, 0.001, Vector3(c.x * 0.0155, c.y * 0.0155, 0.0715), "steel")
		# Raised boss round the shaft
		cyl(m, 0.011, 0.002, Vector3(0, 0, 0.072), "motor_black")
		# Connector on the side facing the middle
		box(m, Vector3(0.008, 0.016, 0.012), Vector3(-sx * 0.025, 0, 0.0305), "horn")
		# 5 mm D-shaft through the bracket
		cyl(m, 0.0025, 0.024, Vector3(0, 0, 0.083), "steel", false, "Shaft")


static func build_pulleys(root: Node3D) -> void:
	for sx in [-1, 1]:
		var p := Node3D.new()
		p.name = "PulleyL" if sx < 0 else "PulleyR"
		p.position = Vector3(sx * MOTOR_X, MOTOR_Y, BELT_Z)
		root.add_child(p)
		var spin := Node3D.new()
		spin.name = "Spin"
		p.add_child(spin)
		# Hub with grub screw, toothed part, flanges
		cyl(spin, 0.008, 0.007, Vector3(0, 0, -0.008), "aluminium")
		cyl(spin, PULLEY_R + 0.0005, 0.007, Vector3.ZERO, "aluminium")
		cyl(spin, 0.009, 0.001, Vector3(0, 0, 0.004), "aluminium")
		cyl(spin, 0.009, 0.001, Vector3(0, 0, -0.004), "aluminium")
		box(spin, Vector3(0.003, 0.002, 0.003), Vector3(0, 0.008, -0.008), "motor_black")
		# Idler bearing just below the pulley, on the outer side: keeps the
		# counterweight side of the belt wrapped round the teeth
		var idler := cyl(root, 0.0055, 0.005, Vector3(sx * (MOTOR_X + 0.012), MOTOR_Y - 0.03, BELT_Z), "steel")
		idler.name = "Idler"
		cyl(root, 0.0015, 0.06, Vector3(sx * (MOTOR_X + 0.012), MOTOR_Y - 0.03, BELT_Z - 0.03), "steel")


## Belts are built here but laid out every frame (PaintPlotter._update_rig).
static func build_belt(root: Node3D) -> void:
	for side in ["L", "R"]:
		span(root, 0.006, 0.0014, "belt", "Active" + side)
		span(root, 0.006, 0.0014, "belt", "Drop" + side)
		# Wrap over the top of the pulley
		box(root, Vector3(0.014, 0.0014, 0.006), Vector3((-1 if side == "L" else 1) * MOTOR_X, MOTOR_Y + PULLEY_R, BELT_Z), "belt").name = "Wrap" + side


static func build_counterweights(root: Node3D) -> void:
	for side in ["L", "R"]:
		var w := Node3D.new()
		w.name = "Weight" + side
		root.add_child(w)
		# Steel tube of nuts, 30 mm across, 110 mm long, with a belt clamp
		cyl(w, 0.015, 0.11, Vector3(0, -0.075, 0), "weight", true)
		cyl(w, 0.0155, 0.006, Vector3(0, -0.018, 0), "steel", true)
		cyl(w, 0.0155, 0.006, Vector3(0, -0.132, 0), "steel", true)
		box(w, Vector3(0.012, 0.016, 0.009), Vector3(0, -0.008, 0), "pla")


static func build_gondola(root: Node3D) -> void:
	var g := Node3D.new()
	g.name = "Gondola"
	root.add_child(g)
	# Printed ring, 100 mm across, around a 608 bearing the belts pull on
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.032
	torus.outer_radius = 0.050
	torus.rings = 24
	torus.ring_segments = 8
	ring.mesh = torus
	ring.material_override = mat("pla")
	ring.rotation_degrees = Vector3(90, 0, 0)
	ring.scale = Vector3(1, 0.45, 1)
	g.add_child(ring)
	# Spokes from ring to hub
	for a in [0.0, 120.0, 240.0]:
		var s := box(g, Vector3(0.006, 0.036, 0.006), Vector3.ZERO, "pla")
		s.rotation_degrees = Vector3(0, 0, a)
		s.position = Vector3(0, 0.025, 0).rotated(Vector3(0, 0, 1), deg_to_rad(a))
	cyl(g, 0.011, 0.007, Vector3.ZERO, "steel")          # 608 bearing
	cyl(g, 0.0125, 0.003, Vector3(0, 0, 0.005), "pla")   # belt clamp plate
	# Marker sleeve the marker slides in
	cyl(g, 0.0105, 0.04, Vector3(0, 0, -0.012), "pla")
	# Servo mount on top of the ring
	box(g, Vector3(0.035, 0.006, 0.02), Vector3(0, 0.051, 0), "pla")


static func build_servo(root: Node3D) -> void:
	var s := Node3D.new()
	s.name = "Servo"
	root.add_child(s)
	# MG90S: 22.8 x 12.2 x 28.5 mm with mounting ears and a white horn
	box(s, Vector3(0.0228, 0.0285, 0.0122), Vector3(0, 0.068, 0.0), "servo")
	box(s, Vector3(0.032, 0.0025, 0.0122), Vector3(0, 0.0745, 0.0), "servo")
	cyl(s, 0.0025, 0.004, Vector3(0.005, 0.068, 0.008), "horn")
	var horn := box(s, Vector3(0.004, 0.022, 0.0015), Vector3(0.005, 0.068, 0.0105), "horn")
	horn.name = "Horn"
	# Lift arm down to the marker collar
	box(s, Vector3(0.0015, 0.05, 0.0015), Vector3(0.005, 0.04, 0.012), "steel").name = "LiftWire"


static func build_marker(root: Node3D) -> void:
	var m := Node3D.new()
	m.name = "Marker"
	root.add_child(m)
	# Paint marker: 15 mm body, coloured cap end and barrel band, 2 mm white nib
	var body := cyl(m, 0.0075, 0.125, Vector3(0, 0, 0.0825), "horn", false, "Body")
	var band := cyl(m, 0.0078, 0.06, Vector3(0, 0, 0.11), "horn", false, "Band")
	var tip := MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0075
	cone.bottom_radius = 0.0015
	cone.height = 0.016
	tip.mesh = cone
	tip.material_override = mat("horn")
	tip.rotation_degrees = Vector3(90, 0, 0)
	tip.position = Vector3(0, 0, 0.012)
	tip.name = "Collar"
	m.add_child(tip)
	cyl(m, 0.001, 0.005, Vector3(0, 0, 0.0025), "marker_tip", false, "Nib")
	var colour := StandardMaterial3D.new()
	colour.albedo_color = Color(0.1, 0.1, 0.1)
	colour.roughness = 0.4
	band.material_override = colour
	body.set_meta("colour_mat", colour)
	m.set_meta("colour_mat", colour)


static func build_controller(root: Node3D) -> void:
	var c := Node3D.new()
	c.name = "Board"
	c.position = CONTROLLER_POS
	root.add_child(c)
	# Carrier board on standoffs, flat to the wall: 100 x 70 mm
	box(c, Vector3(0.10, 0.07, 0.0016), Vector3(0, 0, 0.0118), "pcb")
	for p in [Vector2(-0.045, -0.03), Vector2(0.045, -0.03), Vector2(-0.045, 0.03), Vector2(0.045, 0.03)]:
		cyl(c, 0.0025, 0.011, Vector3(p.x, p.y, 0.0055), "aluminium")
	# ESP32 dev board (blue) with its shielded module
	box(c, Vector3(0.028, 0.051, 0.0016), Vector3(-0.025, 0.002, 0.0175), "pcb_blue")
	box(c, Vector3(0.018, 0.025, 0.003), Vector3(-0.025, 0.012, 0.0198), "steel")
	box(c, Vector3(0.008, 0.006, 0.003), Vector3(-0.025, -0.023, 0.0198), "steel")   # USB
	# Headers the drivers plug into
	for x in [0.012, 0.036]:
		box(c, Vector3(0.0025, 0.022, 0.008), Vector3(x - 0.0085, 0.0, 0.016), "chip")
		box(c, Vector3(0.0025, 0.022, 0.008), Vector3(x + 0.0085, 0.0, 0.016), "chip")
	# Terminal blocks: power in, motors, servo
	box(c, Vector3(0.015, 0.008, 0.009), Vector3(-0.035, -0.031, 0.017), "pcb_blue")
	box(c, Vector3(0.042, 0.008, 0.009), Vector3(0.024, 0.031, 0.017), "horn")
	box(c, Vector3(0.008, 0.004, 0.006), Vector3(0.045, -0.02, 0.0155), "chip")
	# microSD slot
	box(c, Vector3(0.014, 0.015, 0.002), Vector3(0.040, -0.026, 0.0137), "steel")
	# Status LED
	cyl(c, 0.0018, 0.002, Vector3(-0.045, 0.028, 0.0135), "led_off", false, "Led")


static func build_drivers(root: Node3D) -> void:
	for i in 2:
		var x: float = [0.012, 0.036][i]
		var d := Node3D.new()
		d.name = "Driver%d" % i
		d.position = CONTROLLER_POS + Vector3(x, 0, 0)
		root.add_child(d)
		# TMC2209 stick: 15 x 20 mm board, chip, stick-on heatsink
		box(d, Vector3(0.0153, 0.0204, 0.0016), Vector3(0, 0, 0.0208), "pcb_driver")
		box(d, Vector3(0.009, 0.009, 0.0075), Vector3(0, 0.002, 0.0254), "aluminium")
		for k in 5:
			box(d, Vector3(0.0012, 0.009, 0.004), Vector3(-0.0036 + k * 0.0018, 0.002, 0.031), "aluminium")
		cyl(d, 0.0012, 0.0015, Vector3(0.005, -0.008, 0.0222), "steel")   # current trim pot


static func build_psu(root: Node3D) -> void:
	var p := Node3D.new()
	p.name = "Psu"
	p.position = PSU_POS
	root.add_child(p)
	# 12 V 5 A enclosed supply: 110 x 78 x 36 mm, perforated lid, screw terminals
	box(p, Vector3(0.110, 0.078, 0.036), Vector3(0, 0, 0.018), "psu")
	for k in 6:
		box(p, Vector3(0.07, 0.003, 0.0006), Vector3(0.01, 0.025 - k * 0.009, 0.0363), "motor_black")
	box(p, Vector3(0.014, 0.07, 0.012), Vector3(-0.048, 0, 0.042), "motor_black")
	for k in 5:
		cyl(p, 0.0022, 0.002, Vector3(-0.048, -0.028 + k * 0.014, 0.0485), "steel")
	cyl(p, 0.0016, 0.002, Vector3(-0.035, 0.034, 0.0365), "led_on")


static func build_wiring(root: Node3D) -> void:
	var c := CONTROLLER_POS
	var top := RAIL_Y - 0.03
	# Stepper cables: controller up under the rail, along it to each motor
	for sx in [-1, 1]:
		var off: float = 0.004 * sx
		cable(root, [
			c + Vector3(0.024 + off, 0.035, 0.018),
			Vector3(c.x + 0.024 + off, top, 0.026),
			Vector3(sx * (MOTOR_X - 0.045), top, 0.026),
			Vector3(sx * (MOTOR_X - 0.025), MOTOR_Y, 0.031),
		], 0.0025, "cable")
	# 12 V lead PSU -> controller
	cable(root, [PSU_POS + Vector3(-0.048, 0.01, 0.045), PSU_POS + Vector3(-0.06, 0.05, 0.02), c + Vector3(-0.035, 0.05, 0.02), c + Vector3(-0.035, -0.031, 0.02)], 0.002, "cable")
	# Mains lead down the wall to the outlet under the canvas's right corner
	var o := OUTLET_POS
	cable(root, [PSU_POS + Vector3(-0.048, -0.02, 0.045), PSU_POS + Vector3(-0.03, -0.06, 0.01),
		Vector3(o.x, PSU_POS.y - 0.06, 0.01), Vector3(o.x, o.y + 0.08, 0.01), Vector3(o.x + 0.015, o.y + 0.01, 0.03)], 0.003, "cable")
	box(root, Vector3(0.02, 0.03, 0.025), Vector3(o.x + 0.015, o.y, 0.03), "cable")   # plug
	# Servo extension: from the controller along the rail to the left motor,
	# then down the left belt (laid out every frame)
	cable(root, [c + Vector3(-0.045, -0.02, 0.018), Vector3(c.x - 0.05, top - 0.012, 0.026), Vector3(-MOTOR_X + 0.045, top - 0.012, 0.026), Vector3(-MOTOR_X + 0.012, MOTOR_Y - 0.005, BELT_Z + 0.006)], 0.0012, "cable_servo")
	span(root, 0.0025, 0.0025, "cable_servo", "ServoLead")


static func build_sd(root: Node3D) -> void:
	# microSD card half in its slot: 11 x 15 x 1 mm
	box(root, Vector3(0.011, 0.007, 0.001), CONTROLLER_POS + Vector3(0.040, -0.0365, 0.0137), "sd")


static func build_markers(root: Node3D) -> void:
	# The marker set's tray on the floor under the canvas (the gondola holds
	# the one in use; see build_marker)
	var tray := Node3D.new()
	tray.name = "Tray"
	tray.position = Vector3(0.55, 0.0, 0.12)
	root.add_child(tray)
	box(tray, Vector3(0.30, 0.025, 0.12), Vector3(0, 0.0125, 0), "horn")
	var colours := [Color("e63b2e"), Color("f2b632"), Color("2f6fd6"), Color("2b9348"), Color("111111"), Color("f4f1ea"), Color("8e44ad"), Color("f08aa4"), Color("7a4a2a"), Color("31c6d4")]
	for i in colours.size():
		var mi := cyl(tray, 0.0075, 0.14, Vector3(-0.12 + i * 0.026, 0.033, 0), "horn")
		mi.rotation_degrees = Vector3(90, 0, 0)
		var m := StandardMaterial3D.new()
		m.albedo_color = colours[i]
		m.roughness = 0.4
		mi.material_override = m


## Control box on the wall left of the canvas, wired to the controller's
## macro inputs: a small OLED, a mode dial and a speed dial. Comes with the
## controller. Knob nodes: ControlBox/ModeKnob, ControlBox/SpeedKnob, each
## with a Pointer that turns.
static func build_control_box(root: Node3D) -> void:
	var b := Node3D.new()
	b.name = "ControlBox"
	b.position = CONTROL_BOX_POS
	root.add_child(b)
	# 100 x 160 x 45 mm enclosure
	box(b, Vector3(0.10, 0.16, 0.045), Vector3(0, 0, 0.0225), "psu_dark")
	box(b, Vector3(0.09, 0.15, 0.002), Vector3(0, 0, 0.0455), "motor_black")
	# OLED
	box(b, Vector3(0.07, 0.035, 0.002), Vector3(0, 0.05, 0.0465), "chip")
	var oled := Label3D.new()
	oled.name = "Display"
	oled.text = ""
	oled.font_size = 64
	oled.pixel_size = 0.00018
	oled.modulate = Color(0.55, 0.85, 1.0)
	oled.outline_size = 0
	oled.position = Vector3(0, 0.05, 0.048)
	oled.shaded = false
	oled.double_sided = false
	b.add_child(oled)
	for k in 2:
		var knob := Node3D.new()
		knob.name = "ModeKnob" if k == 0 else "SpeedKnob"
		knob.position = Vector3(0, 0.008 - k * 0.052, 0.046)
		b.add_child(knob)
		cyl(knob, 0.016, 0.004, Vector3(0, 0, 0.001), "steel")        # collar
		cyl(knob, 0.012, 0.018, Vector3(0, 0, 0.011), "motor_black")  # knob
		var pointer := Node3D.new()
		pointer.name = "Pointer"
		knob.add_child(pointer)
		box(pointer, Vector3(0.0025, 0.011, 0.002), Vector3(0, 0.006, 0.0205), "horn")
		var label := Label3D.new()
		label.text = "MODE" if k == 0 else "SPEED"
		label.font_size = 40
		label.pixel_size = 0.00016
		label.modulate = Color(0.85, 0.85, 0.85)
		label.outline_size = 0
		label.position = Vector3(0, -0.021, 0.0012)
		b.add_child(label)
		label.position += knob.position
	# Cable up the wall to the controller
	var c := CONTROLLER_POS
	cable(root, [CONTROL_BOX_POS + Vector3(0, 0.08, 0.02), Vector3(CONTROL_BOX_POS.x, c.y - 0.06, 0.008), Vector3(c.x - 0.06, c.y - 0.06, 0.008), c + Vector3(-0.045, -0.031, 0.018)], 0.002, "cable")
