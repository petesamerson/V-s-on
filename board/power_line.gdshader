shader_type canvas_item;
render_mode unshaded;

uniform float speed = 0.55;
uniform float strength = 0.85;
uniform float base_brightness = 1.0;

void fragment() {
	float phase = fract(UV.x - TIME * speed);

	float pulse = 1.0 - smoothstep(
		0.04,
		0.23,
		abs(phase - 0.5)
	);

	vec3 base = COLOR.rgb * base_brightness;

	COLOR.rgb = mix(
		base,
		vec3(1.0),
		pulse * strength
	);
}