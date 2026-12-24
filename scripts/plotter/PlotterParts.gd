class_name PlotterParts
extends RefCounted

## The paint plotter's parts, as sold in the shop (ShopManager adds them to
## its catalog). Each one is a real part of a hanging two-belt plotter
## (polargraph) built to the simulator's specs: 1830 x 1220 mm canvas, motors
## 2440 mm apart and 450 mm above it, NEMA 17 steppers at 1/16 microstepping
## on GT2 20-tooth pulleys, servo pen lift (the game shows the frame at 2x,
## see PaintPlotterModel.GAME_SCALE). Each part shows up on the studio's
## south wall when it's bought; the machine paints once every part is in.

## Master switch: false takes the whole plotter out of the game (shop items
## and the machine on the wall). Off until zack's shop art is done
## (2026-12-18); keep it false in any build pushed to Steam.
const ENABLED := false

## Bought first: the plans. The parts only show in the shop after this.
const BLUEPRINTS := {
	"id": "plotter_blueprints",
	"display_name": "Plotter Blueprints",
	"title": "Paint Plotter Blueprints",
	"description": "Plans for a hanging two-belt paint plotter (a polargraph) that paints your stickers onto a 6 x 4 ft canvas with paint markers, one stroke at a time. Buying them puts the machine's 13 parts in the shop.",
	"price": 250,
	"no_prop": true,
}

## Testing: the whole machine in one purchase (ShopManager.PLOTTER_TEST_KIT).
const TEST_KIT := {
	"id": "plotter_kit",
	"display_name": "Paint Plotter",
	"title": "Paint Plotter (whole machine)",
	"description": "Every part of the paint plotter at once, ready to paint. For testing.",
	"price": 100,
	"no_prop": true,
}

const PARTS: Array = [
	{
		"id": "plotter_rail",
		"display_name": "Plotter: Top Rail",
		"title": "Top Rail (2040 Extrusion)",
		"description": "2600 mm of 20x40 mm aluminium extrusion that bolts across the wall, with two steel motor brackets 2440 mm apart. Comes with a primed 6 x 4 ft canvas board to hang under it. Part 1 of 13 of the paint plotter.",
		"price": 600,
	},
	{
		"id": "plotter_motors",
		"display_name": "Plotter: Stepper Motors",
		"title": "2x NEMA 17 Stepper Motors",
		"description": "42 x 42 x 48 mm, 1.8 degrees a step (200 steps a turn), about 0.45 N·m of holding torque. One at each end of the rail, each winding a belt in and out. Part 2 of 13 of the paint plotter.",
		"price": 600,
	},
	{
		"id": "plotter_pulleys",
		"display_name": "Plotter: GT2 Pulleys",
		"title": "2x GT2 20-Tooth Pulleys + Idlers",
		"description": "Aluminium timing pulleys with a 5 mm bore for the motor shafts, 40 mm of belt per turn, plus two idler bearings to keep the belt on the teeth. Part 3 of 13 of the paint plotter.",
		"price": 150,
	},
	{
		"id": "plotter_belt",
		"display_name": "Plotter: Timing Belt",
		"title": "GT2 Timing Belt, 6 mm x 10 m",
		"description": "Fibreglass-reinforced rubber belt with 2 mm teeth. About 5 m a side: 2.7 m to reach the far bottom corner of the canvas, the rest hanging behind the pulley to the counterweight. Part 4 of 13 of the paint plotter.",
		"price": 200,
	},
	{
		"id": "plotter_counterweights",
		"display_name": "Plotter: Counterweights",
		"title": "2x Counterweights",
		"description": "About 200 g each: steel nuts in a tube, hanging on the free end of each belt so it stays tight on its pulley. Part 5 of 13 of the paint plotter.",
		"price": 75,
	},
	{
		"id": "plotter_gondola",
		"display_name": "Plotter: Gondola",
		"title": "Gondola (Paint Head)",
		"description": "A printed ring around a 608 bearing. Both belts pull on the bearing, so the marker in its middle is exactly where the maths says it is. Part 6 of 13 of the paint plotter.",
		"price": 300,
	},
	{
		"id": "plotter_servo",
		"display_name": "Plotter: Pen-Lift Servo",
		"title": "MG90S Pen-Lift Servo",
		"description": "Metal-gear micro servo on the gondola. Lifts the marker off the canvas between strokes and puts it back down, about 300 ms each way. Part 7 of 13 of the paint plotter.",
		"price": 100,
	},
	{
		"id": "plotter_controller",
		"display_name": "Plotter: Controller",
		"title": "ESP32 Controller (FluidNC)",
		"description": "An ESP32 board running FluidNC, which has the wall-plotter maths built in: it turns canvas X/Y into two belt lengths and runs the job straight off an SD card, no computer needed. Comes with a control box (little OLED, a mode dial and a speed dial) wired to its macro inputs. Part 8 of 13 of the paint plotter.",
		"price": 500,
	},
	{
		"id": "plotter_drivers",
		"display_name": "Plotter: Stepper Drivers",
		"title": "2x TMC2209 Stepper Drivers",
		"description": "Silent stepper drivers that plug into the controller, set to 1/16 microstepping (3200 steps a turn). They run cool enough for jobs that take days. Part 9 of 13 of the paint plotter.",
		"price": 250,
	},
	{
		"id": "plotter_psu",
		"display_name": "Plotter: Power Supply",
		"title": "12 V 5 A Power Supply",
		"description": "60 W enclosed supply that plugs into the wall and powers the motors, drivers, controller and servo. Part 10 of 13 of the paint plotter.",
		"price": 300,
	},
	{
		"id": "plotter_wiring",
		"display_name": "Plotter: Wiring Kit",
		"title": "Wiring Kit",
		"description": "Two 3 m stepper motor cables, a servo extension that rides down the belt to the gondola, and the power lead. Part 11 of 13 of the paint plotter.",
		"price": 150,
	},
	{
		"id": "plotter_sd",
		"display_name": "Plotter: microSD Card",
		"title": "microSD Card",
		"description": "Holds the job file the controller paints from. A single painting can be millions of moves and run for days. Part 12 of 13 of the paint plotter.",
		"price": 100,
	},
	{
		"id": "plotter_markers",
		"display_name": "Plotter: Paint Markers",
		"title": "Paint Marker Set (2 mm)",
		"description": "Acrylic paint markers with 2 mm tips, in every colour the stickers need. The gondola clamps one at a time. Part 13 of 13 of the paint plotter.",
		"price": 400,
	},
]


static func ids() -> Array:
	return PARTS.map(func(p): return p.id)


static func is_part(item_id: String) -> bool:
	return item_id.begins_with("plotter_")


## Parts still to buy, by id (empty once the machine is complete).
static func missing() -> Array:
	# Looked up by path, so this file still compiles in the bare tool projects
	var wsm: Node = (Engine.get_main_loop() as SceneTree).root.get_node_or_null("WorldStateManager")
	var owned: Array = wsm.get_purchased_items() if wsm else []
	return ids().filter(func(id): return not owned.has(id))


static func display_name(item_id: String) -> String:
	for p in PARTS:
		if p.id == item_id:
			return p.title
	return item_id
