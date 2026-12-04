extends SceneTree
## Headless CLI entry point:
##   godot --headless --path . --import
##   godot --headless --path . --script res://tools/build_poolrooms_meshlib.gd

const Builder := preload("res://tools/poolrooms_meshlib_builder.gd")


func _initialize() -> void:
	var res := Builder.build()
	if not res["ok"]:
		print("Poolrooms MeshLibrary build skipped/failed (no models found in %s)." % Builder.KIT_DIR)
		quit(0)
		return

	print("Built %s with %d items (%d water tiles, %d duplicate formats skipped)." % [
		res["output"],
		res["item_count"],
		res["water_items"],
		res["deduped"],
	])
	for item in res["items"]:
		print("  [%02d] %-32s size=%s min=%s%s" % [
			item["id"],
			item["name"],
			str(item["size"].snapped(Vector3(0.01, 0.01, 0.01))),
			str(item["min"].snapped(Vector3(0.01, 0.01, 0.01))),
			"  (WATER SHADER, no collision)" if item["water"] else "",
		])
	quit(0)
