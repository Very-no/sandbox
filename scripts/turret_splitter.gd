class_name TurretSplitter
extends RefCounted
## The battleship model has no separate turret parts: every turret's geometry
## is merged into meshes shared with the rest of the ship. At load time this
## cuts each turret out by region (a box for the housing and one for the
## barrels, in ship-local metres) so the pieces can rotate.
##
## A triangle goes to a region only if all three of its corners are inside it,
## so large hull and deck triangles that merely cross a region are left alone.


## Cuts the turrets out of every mesh under `ship` and returns, for each spec,
## {"housing": ArrayMesh, "barrels": ArrayMesh} with vertices relative to the
## spec's pivot and trunnion. Meshes on the ship are replaced with copies that
## no longer contain the turret triangles.
##
## Each spec: {pivot: Vector3, trunnion: Vector3, housing: AABB, barrels: AABB}.
static func split(ship: Node3D, specs: Array) -> Array:
	# Regions in priority order: all barrels first, then all housings, so the
	# overlap at the gun ports goes with the barrels.
	var regions: Array = []
	for i in specs.size():
		regions.append({"turret": i, "part": "barrels", "box": specs[i].barrels, "origin": specs[i].trunnion})
	for i in specs.size():
		regions.append({"turret": i, "part": "housing", "box": specs[i].housing, "origin": specs[i].pivot})
	for region in regions:
		region.mesh = ArrayMesh.new()
	var all_regions := AABB()
	for i in regions.size():
		all_regions = regions[i].box if i == 0 else all_regions.merge(regions[i].box)

	for mesh_instance: MeshInstance3D in ship.find_children("*", "MeshInstance3D", true, false):
		if mesh_instance.mesh == null:
			continue
		var to_ship := _relative_transform(mesh_instance, ship)
		if not (to_ship * mesh_instance.get_aabb()).intersects(all_regions):
			continue
		var replacement := _split_mesh(mesh_instance.mesh, to_ship, regions)
		if replacement:
			mesh_instance.mesh = replacement

	var result: Array = []
	for i in specs.size():
		result.append({})
	for region in regions:
		result[region.turret][region.part] = region.mesh
	return result


## Returns a copy of `mesh` without the triangles that fall in a region (adding
## those to the regions' meshes), or null if no triangle did.
static func _split_mesh(mesh: Mesh, to_ship: Transform3D, regions: Array) -> ArrayMesh:
	var replacement := ArrayMesh.new()
	var changed := false
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var material := mesh.surface_get_material(s)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(vertices.size()))

		# Which regions each vertex is inside, as a bitmask.
		var masks := PackedInt32Array()
		masks.resize(vertices.size())
		var any_inside := false
		for v in vertices.size():
			var point := to_ship * vertices[v]
			var mask := 0
			for r in regions.size():
				if regions[r].box.has_point(point):
					mask |= 1 << r
			masks[v] = mask
			any_inside = any_inside or mask != 0

		var turret_count := regions.size() / 2
		var kept := PackedInt32Array()
		# Per region: indices of its triangles. Plain Arrays, because a packed
		# array read out of an Array is a copy and appending to it would be lost.
		var taken: Array = []
		for r in regions.size():
			taken.append([])
		var took_any := false
		if any_inside:
			for t in range(0, indices.size(), 3):
				var a := indices[t]
				var b := indices[t + 1]
				var c := indices[t + 2]
				var r := _region_for_triangle(masks[a], masks[b], masks[c], turret_count)
				if r < 0:
					kept.append_array([a, b, c])
					continue
				(taken[r] as Array).append_array([a, b, c])
				took_any = true

		if not took_any:
			replacement.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			replacement.surface_set_material(replacement.get_surface_count() - 1, material)
		else:
			changed = true
			if not kept.is_empty():
				var kept_arrays := arrays.duplicate()
				kept_arrays[Mesh.ARRAY_INDEX] = kept
				replacement.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, kept_arrays)
				replacement.surface_set_material(replacement.get_surface_count() - 1, material)
			for r in regions.size():
				if not (taken[r] as Array).is_empty():
					var to_region := Transform3D(Basis(), -regions[r].origin) * to_ship
					var piece := _extract(arrays, PackedInt32Array(taken[r]), to_region)
					var mesh_out: ArrayMesh = regions[r].mesh
					mesh_out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, piece)
					mesh_out.surface_set_material(mesh_out.get_surface_count() - 1, material)
	return replacement if changed else null


## Which region a triangle goes to, from its corners' region bitmasks, or -1 to
## leave it on the ship. Regions are all barrels (0..n-1) then all housings
## (n..2n-1). A triangle wholly in one region goes there (barrels first). One
## whose corners are spread over a turret's barrels and housing boxes, like the
## sloped gun-port face, goes with the housing.
static func _region_for_triangle(a: int, b: int, c: int, turret_count: int) -> int:
	var common := a & b & c
	if common != 0:
		var r := 0
		while ((common >> r) & 1) == 0:
			r += 1
		return r
	if a == 0 or b == 0 or c == 0:
		return -1
	for i in turret_count:
		var pair := (1 << i) | (1 << (i + turret_count))
		if (a & pair) != 0 and (b & pair) != 0 and (c & pair) != 0:
			return i + turret_count
	return -1


## Builds compact surface arrays holding only the given triangles, with
## positions, normals and tangents moved by `xf`.
static func _extract(arrays: Array, triangle_indices: PackedInt32Array, xf: Transform3D) -> Array:
	var remap := {}
	var order := PackedInt32Array()
	var new_indices := PackedInt32Array()
	new_indices.resize(triangle_indices.size())
	for i in triangle_indices.size():
		var old := triangle_indices[i]
		if not remap.has(old):
			remap[old] = order.size()
			order.append(old)
		new_indices[i] = remap[old]

	var normal_basis := xf.basis.inverse().transposed()
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	for k in Mesh.ARRAY_MAX:
		var src = arrays[k]
		if src == null or k == Mesh.ARRAY_INDEX:
			continue
		match k:
			Mesh.ARRAY_VERTEX:
				var dst := PackedVector3Array()
				for o in order:
					dst.append(xf * (src as PackedVector3Array)[o])
				out[k] = dst
			Mesh.ARRAY_NORMAL:
				var dst := PackedVector3Array()
				for o in order:
					dst.append((normal_basis * (src as PackedVector3Array)[o]).normalized())
				out[k] = dst
			Mesh.ARRAY_TANGENT:
				var dst := PackedFloat32Array()
				var s := src as PackedFloat32Array
				for o in order:
					var t := (xf.basis * Vector3(s[o * 4], s[o * 4 + 1], s[o * 4 + 2])).normalized()
					dst.append_array([t.x, t.y, t.z, s[o * 4 + 3]])
				out[k] = dst
			Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2:
				var dst := PackedVector2Array()
				for o in order:
					dst.append((src as PackedVector2Array)[o])
				out[k] = dst
			Mesh.ARRAY_COLOR:
				var dst := PackedColorArray()
				for o in order:
					dst.append((src as PackedColorArray)[o])
				out[k] = dst
			_:
				pass  # Bones, weights and custom channels aren't used by this model.
	out[Mesh.ARRAY_INDEX] = new_indices
	return out


static func _relative_transform(node: Node3D, top: Node3D) -> Transform3D:
	var xf := Transform3D()
	var n: Node = node
	while n != top and n is Node3D:
		xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf
