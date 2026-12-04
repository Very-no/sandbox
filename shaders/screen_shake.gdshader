// Full-screen overlay for explosions: shakes the rendered picture (whatever
// camera is active) and washes it out with a flash.
shader_type canvas_item;

uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap;
uniform vec2 shake_offset = vec2(0.0);  // In UV units.
uniform float shake_angle = 0.0;        // Radians.
uniform float flash : hint_range(0.0, 1.0) = 0.0;
uniform vec3 flash_color : source_color = vec3(1.0, 0.97, 0.9);

void fragment() {
	// Rotate and shift around the centre, zoomed in slightly so the edges
	// never show.
	vec2 uv = SCREEN_UV - 0.5;
	float zoom = 1.0 + length(shake_offset) * 2.0 + abs(shake_angle);
	float s = sin(shake_angle);
	float c = cos(shake_angle);
	uv = mat2(vec2(c, s), vec2(-s, c)) * uv / zoom + 0.5 + shake_offset;
	vec3 col = textureLod(screen, uv, 0.0).rgb;
	// Overexposed: brights blow out first, then everything goes white.
	col = mix(col, vec3(1.0) - (vec3(1.0) - col) * (1.0 - flash), flash);
	col = mix(col, flash_color, flash * flash);
	COLOR = vec4(col, 1.0);
}
