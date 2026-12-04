// Crude oil floating on the sea: near-black, glossy, with a rainbow sheen
// that shifts with the viewing angle, and ragged noisy edges.
shader_type spatial;
render_mode cull_back;

uniform float radius = 1.0;  // Of the slick, in the mesh's own units.

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 5; i++) {
		v += a * noise(p);
		p *= 2.1;
		a *= 0.5;
	}
	return v;
}

varying vec2 local_xz;

void vertex() {
	local_xz = VERTEX.xz;
}

void fragment() {
	vec2 p = local_xz / radius;
	float edge = length(p) + (fbm(p * 3.0) - 0.5) * 0.55;
	if (edge > 0.92) {
		discard;
	}
	float swirl = fbm(p * 6.0 + vec2(TIME * 0.01, 0.0));
	// Thin-film colours: hue depends on film thickness and viewing angle.
	float facing = dot(NORMAL, VIEW);
	float film = swirl * 3.0 + facing * 2.0 + TIME * 0.02;
	vec3 rainbow = 0.5 + 0.5 * cos(6.2831 * (film + vec3(0.0, 0.33, 0.67)));
	float sheen = smoothstep(0.35, 0.75, swirl) * (1.0 - facing * 0.6);
	ALBEDO = mix(vec3(0.015, 0.012, 0.01), rainbow * 0.35, sheen * 0.6);
	METALLIC = 0.3;
	ROUGHNESS = 0.08 + swirl * 0.1;
	SPECULAR = 0.7;
}
