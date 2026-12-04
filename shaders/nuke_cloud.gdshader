// Billowing smoke puff for the nuclear explosion's fireball and mushroom
// cloud. Each puff is a sphere pushed in and out by 3D noise; `heat` makes it
// glow from white-hot through orange to dull red, `fade` dissolves it with a
// dither so it can stay opaque (no sorting problems between puffs).
shader_type spatial;
render_mode cull_back, fog_disabled;

uniform float heat : hint_range(0.0, 1.0) = 0.0;
uniform float glow : hint_range(0.0, 1.0) = 0.0;  // Leftover glow on the underside.
uniform float fade : hint_range(0.0, 1.0) = 1.0;
uniform vec3 smoke_dark : source_color = vec3(0.23, 0.2, 0.18);
uniform vec3 smoke_light : source_color = vec3(0.78, 0.72, 0.66);
uniform float lumpiness = 0.28;
uniform float churn_speed = 0.12;

varying vec3 world_pos;
varying float lump;

float hash(vec3 p) {
	p = fract(p * 0.3183099 + 0.1);
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash(i + vec3(0, 0, 0)), hash(i + vec3(1, 0, 0)), f.x),
				   mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
			   mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x),
				   mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * noise(p);
		p = p * 2.03 + vec3(1.7, 9.2, 3.1);
		a *= 0.5;
	}
	return v;
}

void vertex() {
	// Seed from the puff's own position so neighbouring puffs differ.
	vec3 seed = MODEL_MATRIX[3].xyz * 0.013;
	float t = TIME * churn_speed;
	lump = fbm(VERTEX * 1.6 + seed + vec3(0.0, -t, t * 0.5));
	VERTEX += NORMAL * (lump - 0.5) * 2.0 * lumpiness;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

vec3 heat_color(float h) {
	// Dull red -> orange -> yellow -> white as h goes 0 -> 1.
	vec3 c = mix(vec3(0.6, 0.05, 0.0), vec3(1.0, 0.35, 0.02), smoothstep(0.0, 0.35, h));
	c = mix(c, vec3(1.0, 0.8, 0.3), smoothstep(0.35, 0.7, h));
	return mix(c, vec3(1.0, 0.98, 0.9), smoothstep(0.7, 1.0, h));
}

void fragment() {
	float detail = fbm(world_pos * 0.035 + vec3(0.0, -TIME * 0.05, 0.0));
	float shade = clamp(lump * 0.9 + detail * 0.6 - 0.2, 0.0, 1.0);
	ALBEDO = mix(smoke_dark, smoke_light, shade);
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;

	// Hot cores glow through the cracks between lumps; the underside keeps a
	// faint glow for a while after the surface has cooled.
	vec3 world_normal = (INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz;
	float underside = clamp(-world_normal.y, 0.0, 1.0);
	float h = clamp(heat * (0.75 + 0.5 * (1.0 - shade)), 0.0, 1.0);
	float strength = heat * heat * 6.0 + glow * underside * 2.5;
	EMISSION = heat_color(max(h, glow * 0.4)) * strength;
	ALBEDO *= 1.0 - clamp(heat * 1.2, 0.0, 0.9);

	// Dithered dissolve.
	if (fade < 0.999) {
		float d = hash(vec3(floor(FRAGCOORD.xy), 0.0));
		if (fade < d) {
			discard;
		}
	}
}
