// The Active column's drum: each row is warped as if printed on a cylinder that faces you at the
// top row and curves away toward the bottom, with a slight fisheye that pinches the sides in so the
// corners look round. Built by build.sh into Island.app/Contents/Resources/default.metallib.
#include <metal_stdlib>
using namespace metal;

// pos:    the destination pixel, in the row's own coordinates.
// bounds: the row's bounds (x, y, width, height).
// top:    where the row's top edge is in the drum's visible area.
// viewH:  the drum's visible height.
// focus:  the line that faces you, from the top of the visible area.
// curve:  0 = flat, 1 = a full cylinder (the bottom edge is a quarter turn away).
// bulge:  how much rows narrow as they turn away (rounds the corners).
// Returns where to sample the flat, unwarped row.
[[ stitchable ]] float2 drumRow(float2 pos, float4 bounds, float top, float viewH, float focus, float curve, float bulge) {
    float span = max(viewH - focus, 1.0);                     // focus line -> bottom edge
    float yv = top + pos.y;                                   // this pixel, in the visible area
    float d = clamp((yv - focus) / span, -0.999, 0.999);
    float theta = asin(d);                                    // how far round the drum it is
    float srcV = focus + span * mix(d, theta, curve);         // arc length: more of the list fits near the edges
    float k = 1.0 + bulge * (1.0 - cos(theta));               // narrower as it turns away
    float cx = bounds.z * 0.5;
    return float2(cx + (pos.x - cx) * k, srcV - top);
}
