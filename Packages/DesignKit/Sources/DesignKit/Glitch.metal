//
//  Glitch.metal
//  DesignKit
//
//  A horizontal chromatic smear (the "ilikeblurryrgb" reference): red trails to one side, cyan (green and
//  blue) to the other, fading with distance. The shape itself keeps its colour; the fringes are added with
//  max(), which reads right on the app's dark ground. `amount` is the smear length in points; 0 is a no-op.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

[[ stitchable ]] half4 rgbSplit(float2 position, SwiftUI::Layer layer, float amount) {
    half4 base = layer.sample(position);
    const int taps = 6;
    half3 fringe = half3(0);
    half alpha = 0;
    for (int i = 0; i < taps; i++) {
        float t = (float(i) + 1.0) / float(taps);
        half w = half(1.0 - t * 0.75);
        half4 right = layer.sample(position + float2(amount * t, 0));
        half4 left = layer.sample(position - float2(amount * t * 0.7, 0));
        fringe = max(fringe, half3(right.r, left.g * 0.85h, left.b) * w);
        alpha = max(alpha, max(right.a, left.a) * w);
    }
    return half4(max(base.rgb, fringe), max(base.a, alpha));
}
