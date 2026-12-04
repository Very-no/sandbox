@tool
class_name PoolroomsMeshLibBuilder
extends RefCounted
## Scans res://assets/poolrooms_kit for .glb/.gltf/.fbx models (preferring .glb
## when both GLB and FBX copies exist), generates Jolt-ready trimesh collisions,
## assigns the custom Poolrooms water shader to water tiles, and saves a
## MeshLibrary at res://resources/poolrooms_meshlib.tres.

const KIT_DIR := "res://assets/poolrooms_kit"
const OUTPUT_PATH := "res://resources/poolrooms_meshlib.tres"
const WATER_MATERIAL_PATH := "res://resources/poolrooms_water.tres"

const FORMAT_PRIORITY := {
	"glb": 3,
	"gltf": 2,
	"fbx": 1,
}


static func build() -> Dictionary:
	var result := {
		"ok": false,
		"item_count": 0,
		"water_items": 0,
		"deduped": 0,
		"output": OUTPUT_PATH,
		"items": [],
	}

	var files_by_stem: Dictionary = {}
	var deduped := [0]
	_scan_dir(KIT_DIR, files_by_stem, deduped)
	result["deduped"] = deduped[0]

	if files_by_stem.is_empty():
		push_warning("No .glb/.gltf/.fbx files found in %s." % KIT_DIR)
		return result

	var water_mat: Material = load(WATER_MATERIAL_PATH)
	var stems: Array = files_by_stem.keys()
	stems.sort()

	var lib := MeshLibrary.new()
	var item_id := 0

	for stem in stems:
		var path: String = files_by_stem[stem]["path"]
		var packed := ResourceLoader.load(path)
		if packed == null or not (packed is PackedScene):
			push_warning("Skipping non-scene resource: %s" % path)
			continue

		var root: Node = (packed as PackedScene).instantiate()
		if root == null:
			continue

		var mesh_entries: Array = []
		_collect_meshes(root, Transform3D.IDENTITY, mesh_entries)

		if mesh_entries.is_empty():
			root.free()
			push_warning("No MeshInstance3D found in %s" % path)
			continue

		var item_name := path.get_file().get_basename()
		var is_water := item_name.to_lower().contains("water")

		var final_mesh: Mesh
		var item_xform := Transform3D.IDENTITY

		if mesh_entries.size() == 1:
			var entry: Dictionary = mesh_entries[0]
			var src_mesh: Mesh = entry["mesh"]
			item_xform = entry["transform"]
			final_mesh = src_mesh.duplicate(true) as Mesh
		else:
			final_mesh = _merge_meshes(mesh_entries)

		if is_water and water_mat != null:
			for surf_idx in range(final_mesh.get_surface_count()):
				final_mesh.surface_set_material(surf_idx, water_mat)

		lib.create_item(item_id)
		lib.set_item_name(item_id, item_name)
		lib.set_item_mesh(item_id, final_mesh)
		lib.set_item_mesh_transform(item_id, item_xform)

		if not is_water:
			var shape := final_mesh.create_trimesh_shape()
			if shape != null:
				lib.set_item_shapes(item_id, [shape, item_xform])
		else:
			result["water_items"] += 1

		var aabb := item_xform * final_mesh.get_aabb()
		result["items"].append({
			"id": item_id,
			"name": item_name,
			"water": is_water,
			"size": aabb.size,
			"min": aabb.position,
		})
		item_id += 1
		root.free()

	var save_err := ResourceSaver.save(lib, OUTPUT_PATH)
	if save_err != OK:
		push_error("Failed to save MeshLibrary to %s: %s" % [OUTPUT_PATH, error_string(save_err)])
		return result

	result["ok"] = true
	result["item_count"] = item_id
	return result


static func _scan_dir(dir_path: String, files_by_stem: Dictionary, deduped: Array) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	while true:
		var entry := dir.get_next()
		if entry.is_empty():
			break
		if entry.begins_with("."):
			continue
		var full_path := dir_path.path_join(entry)
		if dir.current_is_dir():
			_scan_dir(full_path, files_by_stem, deduped)
		else:
			var ext := entry.get_extension().to_lower()
			if not FORMAT_PRIORITY.has(ext):
				continue
			var stem := entry.get_basename().to_lower()
			var prio: int = FORMAT_PRIORITY[ext]
			if files_by_stem.has(stem):
				deduped[0] += 1
				if prio > int(files_by_stem[stem]["priority"]):
					files_by_stem[stem] = {"path": full_path, "priority": prio}
			else:
				files_by_stem[stem] = {"path": full_path, "priority": prio}
	dir.list_dir_end()


static func _collect_meshes(node: Node, parent_xform: Transform3D, out: Array) -> void:
	var current_xform := parent_xform
	if node is Node3D:
		current_xform = parent_xform * (node as Node3D).transform

	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			var copy_mesh := mi.mesh.duplicate(true) as Mesh
			for i in range(copy_mesh.get_surface_count()):
				var override_mat := mi.get_surface_override_material(i)
				if override_mat != null:
					copy_mesh.surface_set_material(i, override_mat)
			out.append({"mesh": copy_mesh, "transform": current_xform})

	for child in node.get_children():
		_collect_meshes(child, current_xform, out)


static func _merge_meshes(entries: Array) -> ArrayMesh:
	var merged := ArrayMesh.new()
	for entry in entries:
		var src_mesh: Mesh = entry["mesh"]
		var xform: Transform3D = entry["transform"]
		for surf_idx in range(src_mesh.get_surface_count()):
			var st := SurfaceTool.new()
			st.append_from(src_mesh, surf_idx, xform)
			var mat := src_mesh.surface_get_material(surf_idx)
			var temp_mesh := st.commit()
			if temp_mesh.get_surface_count() > 0:
				var arrays := temp_mesh.surface_get_arrays(0)
				merged.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
				if mat != null:
					merged.surface_set_material(merged.get_surface_count() - 1, mat)
	return merged
