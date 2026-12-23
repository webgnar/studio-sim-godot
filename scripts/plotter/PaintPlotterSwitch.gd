extends InteractionComponent

## Interact points on the paint plotter (PaintPlotter): the canvas while
## parts are missing ("status": what's still needed), and the control box's
## two dials once it's built ("mode": what it paints, "speed": time-lapse).

var plotter: Node
var kind := "status"


func _on_ready() -> void:
	custom_interaction_distance = 6.0
	if plotter:
		interaction_text = plotter.text_for(kind)


func _on_hover_started() -> void:
	if plotter:
		interaction_text = plotter.text_for(kind)


func _on_interacted(_player: PlayerInteractionComponent) -> void:
	if not plotter or not plotter.is_complete():
		return
	match kind:
		"mode":
			plotter.cycle_mode()
		"speed":
			plotter.cycle_speed()
	interaction_text = plotter.text_for(kind)
