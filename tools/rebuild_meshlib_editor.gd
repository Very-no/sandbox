@tool
extends EditorScript
## Run inside the Godot Script Editor via File -> Run (Ctrl+Shift+X) after
## dropping Cenji's Poolrooms Kit (.glb/.fbx) into res://assets/poolrooms_kit/.

const Builder := preload("res://tools/poolrooms_meshlib_builder.gd")


func _run() -> void:
	var res := Builder.build()
	if res["ok"]:
		print("Rebuilt %s with %d items (%d water tiles)." % [
			res["output"],
			res["item_count"],
			res["water_items"],
		])
		EditorInterface.get_resource_filesystem().scan()
	else:
		push_warning("Drop Cenji's Poolrooms Kit (.glb/.fbx) into res://assets/poolrooms_kit/ first.")
