# Cenji's Poolrooms Kit Folder

Download **Backrooms Level 37 – Poolrooms Kit** by Cenji from:
https://cenji.itch.io/backrooms-level-37

Unzip the `.glb` (or `.fbx`) files directly into this folder (`res://assets/poolrooms_kit/`).
If both GLB and FBX folders are unpacked here, the builder automatically prefers `.glb` and skips duplicates.

Then rebuild `res://resources/poolrooms_meshlib.tres` either:
- **In Godot Editor:** open `res://tools/rebuild_meshlib_editor.gd` and press **File → Run** (`Ctrl+Shift+X`), or
- **From terminal:**
  ```bash
  godot --headless --path . --import
  godot --headless --path . --script res://tools/build_poolrooms_meshlib.gd
  ```
