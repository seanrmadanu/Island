#include <metal_stdlib>
using namespace metal;

namespace atmosphere {
float hash(float2 p) {
    float3 v = fract(p.xyx * float3(.1031, .1030, .0973));
    v += dot(v, v.yzx + 33.33);
    return fract((v.x + v.y) * v.z);
}

float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f*f*(3.-2.*f);
    return mix(mix(hash(i),hash(i+float2(1,0)),f.x),
               mix(hash(i+float2(0,1)),hash(i+1.),f.x),f.y);
}

// Rotated octaves break up the texture's grid. Fine wisps drift past the cloud body.
float cloud(float2 p, float t) {
    float a = .515, f = 0.;
    for (int k=0; k<6; ++k) {
        f += a * noise(p);
        p = float2(1.63*p.x-1.21*p.y,1.21*p.x+1.63*p.y) + float2(7.1,t*.021);
        a *= .5;
    }
    return f;
}

float drops(float2 p, float t, float rain, float snow) {
    if (snow>0.) p.x += .04*sin(t*1.3+p.y*4.);
    else p.x += p.y*.18;
    float2 grid = snow>0. ? float2(9.,8.) : float2(24.,5.);
    p = p*grid - float2(0,t*(snow>0. ? 1.4 : 12.));
    float2 cell=floor(p);
    float n=hash(cell);
    float2 d=(fract(p)-.2-.6*float2(n,hash(cell+18.)))/grid;
    d.y *= snow>0. ? 1. : .13;
    return step(n,.38*(rain+snow))*exp(-dot(d,d)*(snow>0. ? 16000. : 115000.));
}
}

[[ stitchable ]] half4 islandSky(float2 pos, float4 bounds, float t, float4 phase, float4 weather) {
    using namespace atmosphere;
    float2 uv=(pos-bounds.xy)/bounds.zw;
    float2 p=uv*float2(bounds.z/bounds.w,1.);
    float night=phase.x, warm=phase.y, cover=phase.w;
    float fog=weather.z;
    float2 light=float2((.84-.055*phase.z)*bounds.z/bounds.w,
                        night>.8 ? .32 : mix(.24,.78,warm));
    float2 delta=p-light;
    float r=length(delta);
    float3 top=mix(float3(.085,.33,.64),float3(.28,.24,.48),warm);
    float3 horizon=mix(float3(.64,.84,.96),float3(1.,.51,.25),warm);
    top=mix(top,float3(.018,.027,.092),night);
    horizon=mix(horizon,float3(.10,.21,.35),night);
    float3 sky=mix(top,horizon,pow(saturate(uv.y),1.4));
    float3 sun=mix(float3(1.,.94,.74),float3(1.,.48,.16),warm);
    sun=mix(sun,float3(.41,.62,1.),night);
    float glow=exp(-r*2.6);
    sky+=sun*(glow*.59+exp(-r*10.)*.8)*(1.-.65*night)*(1.-cover);
    if (night>.5) {
        float2 stars=p*13.;
        float n=hash(floor(stars));
        float2 d=fract(stars)-.15-.7*float2(n,hash(floor(stars)+4.));
        sky+=step(.79,n)*exp(-dot(d,d)*210.)*(.52+.2*sin(t*1.5+n*140.))*night;
        if (night<.99) {
            float rock=noise(delta*40.)*.18;
            sky=mix(sky,float3(.94,.96,1.)-rock,1.-smoothstep(.071,.081,r));
        }
    } else {
        sky+=sun*.9*exp(-r*r*130.)*(1.-cover);
    }
    float2 wind=float2(t*.042,0);
    float2 q=p*float2(1.18,2.25)-wind;
    float haze=cloud(q*float2(.65,1.7)+wind*.55,t);
    float f=cloud(q+float2(haze*.43,haze*.19),t);
    // Thin high-altitude streaks stay visible even in clear weather.
    if (cover < .01) {
        float cirrus=cloud(p*float2(.93,5.3)-wind*1.8+float2(.4,haze*1.6),t);
        float veil=smoothstep(.33,.76,cirrus)*(.12+.24*haze);
        sky=mix(sky,mix(float3(.94,.96,1.),sun,warm),veil*(1.-.83*night));
    }
    float edge=.72-.59*cover-.075*uv.y;
    float density=smoothstep(edge-.085,edge+.17,f);
    float shade=cloud(q+float2(haze*.43,haze*.19)-normalize(delta+.0001)*.085,t);
    float rim=saturate(.52+(f-shade)*2.9);
    float3 low=mix(float3(.43,.55,.72),float3(.12,.16,.24),cover);
    low=mix(low,float3(.05,.075,.14),night);
    float3 high=mix(float3(.97,.99,1.),float3(1.,.64,.42),warm);
    high=mix(high,float3(.24,.33,.49),night);
    float3 vapor=mix(low,high,saturate(rim+.26-.58*cover-.52*(f-edge)));
    vapor+=sun*glow*(1.-night*.64)*(.52+rim)*(1.-cover);
    sky=mix(sky,vapor,density*mix(.34,.98,smoothstep(0.,.26,cover)));
    sky=mix(sky,float3(.72,.78,.83)*(1.-night*.65),fog*(.32+.61*haze));
    if (weather.x+weather.y>0.) {
        sky+=.38*drops(p,t,weather.x,weather.y)+.19*drops(p*1.55,t*.85,weather.x,weather.y);
    }
    if (weather.w>0.) sky+=float3(.27,.34,.46)*exp(-7.*fmod(t,11.))*haze;
    // Shade the clock side without losing the highlights on the right.
    sky*=mix(.49,1.,smoothstep(.24,.92,uv.x));
    return half4(half3(saturate(sky)),1.);
}
