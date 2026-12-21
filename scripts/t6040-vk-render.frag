#version 450
// iterations = 0 and mask = 0 give the plain push-constant colour (the smoke test). The integer loop is the
// sustained fragment load; masking its hash with 0 keeps the result bit-exact on every driver.
layout(push_constant) uniform Color { vec4 value; uint iterations; uint mask; } color;
layout(location = 0) out vec4 pixel;
void main() {
    uint h = uint(gl_FragCoord.x) * 73856093u ^ uint(gl_FragCoord.y) * 19349663u;
    for (uint i = 0u; i < color.iterations; ++i) h = (h ^ (h >> 15)) * 2246822519u + i;
    pixel = color.value + vec4(float(h & color.mask));
}
