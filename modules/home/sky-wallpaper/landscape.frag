#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 color;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 sun;
    vec4 weather;
    vec2 pavement;
};
layout(binding = 1) uniform sampler2D clearDay;
layout(binding = 2) uniform sampler2D clearDusk;
layout(binding = 3) uniform sampler2D clearNight;
layout(binding = 4) uniform sampler2D rainDay;
layout(binding = 5) uniform sampler2D rainNight;
layout(binding = 6) uniform sampler2D whiteDay;
layout(binding = 7) uniform sampler2D whiteNight;

void main() {
    vec2 uv = qt_TexCoord0;
    float ground = clamp((uv.y - pavement.x) / (pavement.y - pavement.x), 0.0, 1.0);
    float cover = weather.x;
    float wet = cover * mix(1.0, weather.y, ground);
    float frost = weather.z * mix(weather.w, 1.0, ground);
    vec3 dry = mix(texture(clearNight, uv).rgb, texture(clearDusk, uv).rgb, sun.y);
    dry = mix(dry, texture(clearDay, uv).rgb, sun.x);
    float luma = dot(dry, vec3(0.213, 0.715, 0.072));
    dry = mix(dry, vec3(luma), 0.5 * cover) * (1.0 - sun.w * cover);
    vec3 rain = mix(texture(rainNight, uv).rgb, texture(rainDay, uv).rgb, sun.z);
    vec3 snow = mix(texture(whiteNight, uv).rgb, texture(whiteDay, uv).rgb, sun.z);
    color = vec4(mix(mix(dry, rain, wet), snow, frost), 1.0) * qt_Opacity;
}
