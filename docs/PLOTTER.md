# Paint-plotter simulator

A simulator for a hanging two-cord plotter (polargraph) that paints the game's
vector art on a 6 × 4 ft canvas. The math lives in plain GDScript classes with
no node dependencies, so the same code can later drive G-code for the real
machine.

All coordinates are canvas millimetres, origin at the canvas's top-left, +y down.

## Classes (scripts/plotter/)

- `Polargraph`: machine geometry and kinematics. `xy_to_lengths`, `lengths_to_xy`,
  `cord_angle`, `quality` (1 at 90°, 0 at/after 20° and 160°), `quality_grid` for
  shading, and step conversion (GT2 pulley or spool).
- `StickerVectorizer`: sticker PNG → colour layers of polygons, plus hatching/outline strokes for a given tool width (see below).
- `PathPlanner`: polylines in, moves out: `{x, y, tool_down, feed, flagged}`.
  Cleans, clips to the canvas, splits at the low-quality boundary (skip / flag /
  keep), merges endpoints within `merge_distance`, and orders strokes greedily by
  nearest neighbour. `report` has counts and lengths after each `plan()`.

With the default machine (motors 2440 mm apart, 450 mm above the canvas) the
cord angle over the whole canvas runs from 62° (bottom corners) to 139.5° (top
centre), so nothing is out of band.

## Tests

    tools/plotter/run_tests.sh /path/to/godot

Runs `tests/plotter/PlotterTests.tscn` in a bare temporary project. Don't run
that scene from the editor: the game's autoloads would start, and the sticker
marketplace claims pending sale credits on startup.

## Sticker vectors (scripts/plotter/StickerVectorizer.gd)

The game's stickers are PNGs, so before anything can be plotted each one is
turned into flat colour regions:

1. shrink to `detail` px (600) with premultiplied alpha, so edges don't pick up
   a dark or light rim
2. k-means up to `max_colors` (24), then merge colours closer than
   `merge_tolerance` (0.07), so brush texture stays one paint colour
3. merge close shades that are mingled (brush texture, blended edges:
   `mingle_tolerance`, `mingle_contact`), except colours laid down as straight
   stripes (`stripe_share`, `stripe_elongation`), which always stay
4. majority-filter speckle (`smooth_passes`), and fold patches smaller than
   `min_region` into the neighbour they touch most (no gaps)
5. trace each colour along pixel edges (outer rings positive area, holes
   negative), simplify (`simplify` px) and round off (`smooth_outline`)

Hue guard: shades of clearly different hue (`hue_guard_degrees`,
`hue_guard_saturation`) never merge, so greens and reds can't sink into a grey.

Per-sticker settings live in `resources/plotter/sticker_vector_settings.json`:
named presets (`soft` squints at painterly/photographic stickers with
`squint_mix` and `saturation_boost`; `rich` keeps close shades apart in busy
line work) and a sticker id → preset (or its own settings) map.

`paint_strokes(polygons, tool_width)` turns a placed layer into strokes: each
region is shrunk by half the tool width, outlined and hatched, and parts too
thin for the tool are painted along their own long axis.

Tuning contact sheet (original | traced | painted):

    tools/plotter/preview_stickers.sh /path/to/godot out.png 1,2,3 5 detail=600 merge_tolerance=0.07

## Plotting a whole bot painting

`tools/plotter/plot_bot_painting.sh /path/to/godot out_dir [seed] [style] [marker_mm]`

1. `tools/plotter/bot/plan_job.tscn` has AutoplayPainter plan a painting
   (style must start with `style`, e.g. `studio`), plays out every stroke
   with its mistakes, fixes, impulses and final looks, and saves what ends up
   on the canvas, back to front, as `job.json` (sticker id, centre mm,
   rotation, longest side mm). Runs in a bare project with a stub
   StickerLibrary that reads the PNGs directly: no game autoloads.
2. `tools/plotter/plot_job.gd` vectorizes each sticker once, places every
   stamp, paints its colours light to dark with `paint_strokes`, plans each
   colour with PathPlanner and times it with `MotionEstimator`
   (trapezoidal speed, corner slow-down, pen lift/drop time). Writes
   `plotted.json` (every stroke, in order) and prints the job's numbers.
3. With a 5th arg, `plot_job.gd` also writes the painting as one SVG
   (`SvgExporter`): filled colour shapes in canvas mm, one group per
   sticker, back to front, clipped to the canvas; plus `<name>_toolpaths.svg`
   with the machine's strokes as a hidden layer. Hatching is joined into
   zig-zags wherever the step between rows stays inside the shape.
4. `tools/plotter/render_job.py` draws the strokes at the marker's width;
   `tools/plotter/render_stamps.py job.json out.png` composites the sticker
   PNGs for comparison.

## Simulator: watch a job paint

`tools/plotter/run_simulator.sh /path/to/godot out_dir/plotted.json [godot args] [-- --speed=N --paused]`

Opens `scenes/plotter/PlotterSim.tscn` in a bare throwaway project (no game
autoloads). Shows the beam, motors, both cords and the gondola over the
canvas; paint goes down stroke by stroke in machine time.

- `PlotPlayer` (pure) turns a plotted job into timed moves (MotionEstimator,
  pen lifts/drops, `colour_change_s` per colour change) and hands out the ink
  laid since the last frame.
- `StrokeRenderer` is a SubViewport that's never cleared, so each frame only
  draws new ink at the marker's width.
- Panel: machine time and percent done, sticker n of N, paint layer, colour
  changes, pen lifts + drops, ink laid. Speed 1× (real time) to 100000×.
- Keys: space play/pause, up/down speed ×2, R restart, S save the canvas.
- Timelapse: add `--write-movie out.avi --fixed-fps 30` before `--`, and
  `--quit-when-done` after it.
- On a Mac the Godot binary is `/Applications/Godot.app/Contents/MacOS/Godot`.

## In the game: the buildable paint plotter

**Switched off for now** (2026-12-18, until zack draws its shop art):
`PlotterParts.ENABLED = false` takes the whole plotter out of the game, so
no plotter items show in the shop, none can be bought, and no machine is on the
wall. Ownership stays in saves. Set it to `true` to bring it back; keep it
`false` in any build pushed to Steam until then.

The machine hangs on the art studio's south end wall
(`scenes/plotter/PaintPlotter.tscn`, instanced in `scenes/world.tscn` as
`PaintPlotter`). The player buys the blueprints (`plotter_blueprints`, $250)
first, which puts its 13 parts in the shop; each part shows up on the wall
when bought, and it only paints once all 13 are in. For testing,
`ShopManager.PLOTTER_TEST_KIT` adds a one-click "Paint Plotter" item
(`plotter_kit`, $100) that buys every part at once; set it to false to
take it out of the shop.

| Shop id | Part | Price |
|---|---|---|
| plotter_rail | 2600 mm 2040 extrusion + 2 motor brackets (+ the 6 × 4 ft canvas board) | 600 |
| plotter_motors | 2× NEMA 17 steppers (42 × 42 × 48 mm, 200 steps) | 600 |
| plotter_pulleys | 2× GT2 20T pulleys (5 mm bore) + 2 idlers | 150 |
| plotter_belt | GT2 6 mm belt, 10 m | 200 |
| plotter_counterweights | 2× ~200 g counterweights | 75 |
| plotter_gondola | Gondola: printed ring round a 608 bearing | 300 |
| plotter_servo | MG90S pen-lift servo | 100 |
| plotter_controller | ESP32 controller running FluidNC (wall-plotter kinematics, runs from SD) | 500 |
| plotter_drivers | 2× TMC2209 stepper drivers (1/16 microstepping) | 250 |
| plotter_psu | 12 V 5 A power supply (plugs into the wall outlet under the canvas) | 300 |
| plotter_wiring | 2× 3 m stepper cables, servo extension, power lead | 150 |
| plotter_sd | microSD card | 100 |
| plotter_markers | 2 mm paint marker set | 400 |

- `PlotterParts`: the part list (ShopManager appends it to its catalog).
  Shop preview drawings go in `sprites/shop_previews/<id>.png` like every
  other item (none drawn yet, so the placeholder shows).
- `PaintPlotterModel`: every part built from primitives at real size, one
  Node3D per part (group `shop_prop`, meta `shop_item_id`). Machine space:
  origin on the wall face at floor level, +x right as you face the wall, +z
  out of the wall. In the game the frame is shown at `GAME_SCALE` (2×) its
  real size: canvas 3.66 × 2.44 m, 0.80–3.24 m off the floor, motors 0.9 m
  above it and 4.88 m apart (the real machine: 1830 × 1220 mm, 450 mm,
  2440 mm). Drawing is still planned and timed on the real machine; only the
  frame, canvas and belt runs are stretched, the parts stay real size.
  Belts and gondola move in a plane 83 mm off the wall.
- `PaintPlotter`: in an auto mode AutoplayPainter plans a
  round from the stickers the machine has painted (its own record, no
  camera); the whole round is taken at once with undos resolved, so nothing
  painted ever has to come off. Each sticker's colour layers are turned into
  marker strokes (baked vectors + `paint_strokes` + PathPlanner) on a worker
  thread, two stickers ahead of the pen, and played back with PlotPlayer in
  machine time: belts, pulleys, counterweights, gondola and pen lift all
  follow it, and the marker in the gondola takes the colour being painted.
  A colour change parks the machine for 60 s. Every layer is painted, even
  ones later stickers bury.
- Interact on the canvas while parts are missing: how many are in and
  what's still needed.
- Control box (comes with the controller, left of the canvas at hand
  height): a little OLED and two dials.
  - Mode dial: Live, Studio, Hall of Fame, Aerial Map.
    - Live: the canvas is a sticker canvas (the game's own
      PaintingSystem2D, a see-through sheet over the board). Stickers the
      player stamps show as ghosts and are drawn in the order stamped; the
      ghost goes when its sticker is finished. Right-click takes back one
      that hasn't been started.
    - The other stops: the studio assistant's painter in that style, which
      begins on everything already painted (the player's stickers too) and
      plans each round from it. Turning the dial drops the stickers planned
      but not started and plans the next round in the new style. A sticker the
      old style is halfway through is cut off where it is: the pen lifts and
      the new style starts at once, counting the half sticker as painted.
      The player's own stamped stickers are always finished.
    - The player can stamp in any mode: their stickers always go next.
  - Speed dial: paused, real time, 10×, 100×, 1000×, 10000×. It switches
    itself on at 100× (in Live) the first time it's finished. At 10000×
    planning (about 4 stickers a second) is what limits it.
- Saved to `user://canvas_wip/paint_plotter.json` (mode, speed, every
  sticker painted, stamped stickers still waiting) and
  `paint_plotter_canvas.png` (New Game wipes the folder). A sticker half
  painted at quit is painted again in full on the next launch.
- Sticker vectors are baked, so the game never traces a built-in sticker:
  `tools/plotter/bake_sticker_vectors.sh /path/to/godot` writes
  `resources/plotter/sticker_vectors.bin` (zstd, ~4 MB, in every export
  preset's include filter). Re-run it after changing a sticker or
  `sticker_vector_settings.json`. Custom stickers are traced on a worker
  thread the first time they come up.
