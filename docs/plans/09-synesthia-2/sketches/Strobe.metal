// Controls for the flash check. The strobes have to fail.

fragment float4 strobe5FS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(fract(u.time * 5) < .5 ? .9 : .02), 1);
}

// A soft pulse twice a second, like the ones of a visualizer. This one has to pass.
fragment float4 pulseFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(.12 + .12 * exp(-3.5 * fract(u.time * 2))), 1);
}

fragment float4 strobeCornerFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(in.uv.x < .5 && in.uv.y < .5 && fract(u.time * 5) < .5 ? .9 : .02), 1);
}

// Between two grays, and in the middle whenever a second begins. A check that only compares with
// the first frame passes this one.
fragment float4 strobeGrayFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(.452 + .081 * sin(u.time * 5 * 6.2831853)), 1);
}

// From one red to another and back, five times a second and without a jump. They differ by 0.22 in the CIE
// diagram, but not in the way from white to red, and hardly in brightness.
fragment float4 strobeRedFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(1, 0, .83 * (.5 + .5 * sin(u.time * 5 * 6.2831853)), 1);
}

// Stripes that change places five times a second. The picture as a whole is always equally bright.
fragment float4 strobeStripesFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    bool odd = fract(in.uv.x * 16) < .5;
    return float4(float3((fract(u.time * 5) < .5) == odd ? .6 : .1), 1);
}

// The two reds and the stripes again, fifteen times a second. That is where flashing is most dangerous, and
// where turns come so close together that a check easily takes them for one.
fragment float4 strobeRed15FS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(1, 0, fract(u.time * 15) < .5 ? .83 : 0, 1);
}
fragment float4 strobeStripes15FS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    bool odd = fract(in.uv.x * 16) < .5;
    return float4(float3((fract(u.time * 15) < .5) == odd ? .6 : .1), 1);
}

// Controls for the beat check: the same soft pulse on every beat, and half a beat late.
fragment float4 pulseOnBeatFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(.12 + .12 * exp(-7 * u.sinceBeat)), 1);
}
fragment float4 pulseLateFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    return float4(float3(.12 + .12 * exp(-3.5 * fract(u.beats + .5))), 1);
}
