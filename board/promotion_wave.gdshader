shader_type canvas_item;

uniform vec2 center_world;
uniform float wave_radius = 100.0;
uniform float cycle_seconds = 2.0;

varying vec2 world_position;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	float radius = max(wave_radius, 1.0);
	float band_width = radius * 0.24;
	float phase = fract(TIME / cycle_seconds);
	float front = mix(-band_width, radius + band_width, phase);
	float distance_from_center = distance(world_position, center_world);
	float ring = 1.0 - smoothstep(
		0.0, band_width, abs(distance_from_center - front)
	);

	COLOR.a *= mix(0.55, 1.0, ring);
}