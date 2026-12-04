// A flag rippling in the wind. The mesh is a subdivided plane in the XY
// plane with the hoist (pole side) at x = 0 and the fly end at x = width;
// waves travel away from the pole and grow towards the free end.
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D flag_texture : source_color, filter_linear_mipmap;
uniform float width = 100.0;
uniform float amplitude = 4.0;
uniform float wavelength = 38.0;
uniform float speed = 1.6;

void vertex() {
	float along = clamp(VERTEX.x / width, 0.0, 1.0);
	float phase = VERTEX.x / wavelength * 6.2831 - TIME * speed;
	float wave = sin(phase) + 0.35 * sin(phase * 2.3 + VERTEX.y * 0.05 + TIME * 0.7);
	VERTEX.z += wave * amplitude * along;
	VERTEX.y -= along * along * amplitude * 0.6;  // The fly end sags a little.
	// Tilt the normal with the slope of the wave for shading.
	float slope = cos(phase) * amplitude * along * 6.2831 / wavelength;
	NORMAL = normalize(vec3(-slope, 0.0, 1.0));
}

void fragment() {
	ALBEDO = texture(flag_texture, UV).rgb;
	ROUGHNESS = 0.85;
	// Fabric is lit from both sides.
	BACKLIGHT = vec3(0.3);
}
