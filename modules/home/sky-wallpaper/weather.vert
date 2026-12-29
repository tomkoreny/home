#version 440

layout(location = 0) in vec4 qt_Vertex;
layout(location = 1) in vec2 qt_MultiTexCoord0;
layout(location = 0) out vec2 point;
layout(location = 1) out float alpha;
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

float random(float n) {
    float h = fract(n * 0.1031);
    h *= h + 33.33;
    return fract(h * (h + h));
}

void main() {
    // Two edges of a particle, then two collapsed edges to disconnect it from
    // the next one. This draws the whole field in a single Qt Quick grid.
    float column = round(qt_MultiTexCoord0.x * (4.0 * capacity - 1.0));
    float edge = mod(column, 4.0);
    float i = floor((column + 1.0) / 4.0);
    point.x = edge == 1.0 || edge == 2.0 ? 1.0 : -1.0;
    point.y = edge >= 2.0 ? -1.0 : 2.0 * qt_MultiTexCoord0.y - 1.0;
    alpha = clamp(amount - i, 0.0, 1.0);
    if (alpha == 0.0) {
        gl_Position = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }

    float id = i + seed + kind * 187.0;
    float depth = random(id + 7.3);
    float phase = random(id + 19.9);
    float t = motion.x;
    vec2 pos;
    if (kind == 0.0) {
        float x = 1.6 * fract((i / (capacity - 1.0) + 0.3) / 1.6 + (0.002 + depth * 0.004) * t) - 0.3;
        vec2 radius = vec2(1.0, 0.24) * (0.15 + random(id + 42.0) * 0.125) * area.x;
        pos = vec2(x, 0.52 + phase * 0.4) * area + point * radius;
        alpha *= 0.42;
    } else if (kind == 1.0) {
        float slant = clamp(motion.w / 90.0, -0.6, 0.6);
        float progress = phase + t * (0.9 + depth * 0.9) / 1.06;
        float y = 1.06 * fract(progress) - 0.04;
        float x = fract(random(id + floor(progress) * 0.731) + slant * y * area.y / area.x);
        float dy = point.y * (6.0 + depth * 13.0);
        pos = vec2(x, y) * area + vec2(point.x * (0.8 + depth * 0.65) + slant * dy, dy);
        alpha *= 0.16 + depth * 0.34;
    } else if (kind == 2.0) {
        float progress = phase + 1.7 * t;
        float age = fract(progress);
        float splash = id + floor(progress) * 0.731;
        vec2 centre = vec2(random(splash + 83.7), mix(ground, 1.0, random(splash + 2.1)));
        pos = centre * area + point * vec2(3.0 + age * 17.0, 1.0 + age * 5.0);
        alpha *= 0.4 * (1.0 - age);
    } else if (kind == 3.0) {
        float progress = phase + (0.035 + depth * 0.06) * t / 1.04;
        float x = fract(random(id + floor(progress) * 0.731) + motion.y / 900.0);
        pos = vec2(x, 1.04 * fract(progress) - 0.02) * area;
        pos.x += sin(t / 1.1 + random(id + 78.9) * 6.28) * 11.0;
        pos += point * (1.2 + depth * depth * 4.2) * 1.5;
        alpha *= 0.45 + depth * 0.5;
    } else {
        float speed = 0.012 + depth * 0.02;
        float progress = phase + speed * (t + motion.z / 40.0) / 1.06;
        float x = fract(random(id + floor(progress) * 0.731) + speed * motion.y * 0.09);
        pos = (vec2(x, fract(progress)) * 1.06 - 0.03) * area;
        pos.x += sin(t / 1.4 + random(id + 61.6) * 6.28) * 14.0;
        float angle = 6.28 * random(id + 17.3) + t * 0.6 + motion.z / 30.0;
        vec2 radius = vec2(0.55, 0.45 + 0.4 * abs(sin(0.8 * angle))) * (5.0 + random(id + 3.1) * 8.0);
        mat2 spin = mat2(cos(angle), sin(angle), -sin(angle), cos(angle));
        pos += spin * (point * radius);
        alpha *= 0.85;
    }
    gl_Position = qt_Matrix * vec4(pos, 0.0, 1.0);
}
