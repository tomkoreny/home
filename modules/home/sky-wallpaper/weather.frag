#version 440

layout(location = 0) in vec2 point;
layout(location = 1) in float alpha;
layout(location = 0) out vec4 color;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 motion;
    vec4 hue;
    vec2 area;
    float kind;
    float capacity;
    float amount;
    float light;
    float seed;
    float ground;
};

float fillShape(float d) {
    float edge = 0.5 * fwidth(d);
    return 1.0 - smoothstep(-edge, edge, d);
}

void main() {
    float opacity = alpha * qt_Opacity;
    vec3 tint = hue.rgb;
    if (kind == 0.0) {
        opacity *= max(0.0, 1.0 - length(point));
    } else if (kind == 1.0) {
        opacity *= 1.0 - smoothstep(0.25, 1.0, abs(point.x));
    } else if (kind == 2.0) {
        float r = length(point);
        float edge = fwidth(r) * 1.35;
        opacity *= 1.0 - smoothstep(0.0, edge, abs(r - 1.0 + 0.55 * edge));
    } else if (kind == 3.0) {
        vec2 p = point * 1.5;
        float flake = fillShape(length(p) - 1.0);
        float shade = fillShape(length(p - vec2(0.0, 0.25)) - 1.18);
        tint = mix(vec3(0.498, 0.565, 0.741), tint, flake);
        opacity *= mix(0.5 * light * shade, 1.0, flake);
    } else {
        opacity *= fillShape(abs(point.x) + point.y * point.y + 0.13 * point.y - 0.94);
    }
    color = vec4(tint * opacity, opacity);
}
