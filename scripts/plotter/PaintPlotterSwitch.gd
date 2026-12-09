extends InteractionComponent

## Interact on the paint plotter's canvas: shows how many parts are in, and
## once the machine is complete, steps the time-lapse speed (PaintPlotter).

var plotter: Node


func _on_ready() -> void:
	custom_interaction_distance = 6.0
	if plotter:
		interaction_text = plotter.status_text()


func _on_hover_started() -> void:
	if plotter:
		interaction_text = plotter.status_text()


func _on_interacted(_player: PlayerInteractionComponent) -> void:
	if plotter and plotter.is_complete():
		plotter.cycle_speed()
		interaction_text = plotter.status_text()
