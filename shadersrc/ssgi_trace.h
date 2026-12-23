// Visibility bitmask trace (Therrien et al. 2023).
// 16 float sectors, uniform in sin^2 so each carries the same cosine weight.
// Define SSGI_SLICES (even) and SSGI_STEPS before including.
#include "ssgi_common.h"

sampler ColorBuffer   : register( s0 );   // _rt_FullFrameFB
sampler WPDepthBuffer : register( s1 );   // _rt_WPDepth
sampler NormalBuffer  : register( s2 );   // _rt_NormalsTangents
sampler NoiseBuffer   : register( s3 );   // ssgi_bluenoise (64x64, wrapped)

const float4 C0 : register( c0 );   // xy = 1/rtSize   zw = rtSize
const float4 C1 : register( c1 );   // x = radius   y = projScale    z = thickness   w = minRadiusPx
const float4 C2 : register( c2 );   // x = frame    y = maxRadiusPx  zw = unused
const float4 C3 : register( c3 );   // xyz = eyePos                                 w = linearise

#define g_InvRTSize     C0.xy
#define g_RTSize        C0.zw
#define g_Radius        C1.x
#define g_ProjScale     C1.y
#define g_Thickness     C1.z
#define g_MinRadiusPx   C1.w
#define g_Frame         C2.x
#define g_MaxRadiusPx   C2.y
#define g_EyePos        C3.xyz
#define g_Linearise     C3.w

static const float4 kSect0 = float4(  0.0f,  1.0f,  2.0f,  3.0f );
static const float4 kSect1 = float4(  4.0f,  5.0f,  6.0f,  7.0f );
static const float4 kSect2 = float4(  8.0f,  9.0f, 10.0f, 11.0f );
static const float4 kSect3 = float4( 12.0f, 13.0f, 14.0f, 15.0f );
#define SSGI_NSECT    16.0f
#define SSGI_INVNSECT 0.0625f

struct PS_INPUT
{
    float2 vPos : VPOS;
    float2 uv   : TEXCOORD0;
};

float4 main( PS_INPUT i ) : COLOR0
{
    float2 uv = ( i.vPos + 0.5f ) * g_InvRTSize;

    float4 wpd = tex2Dlod( WPDepthBuffer, float4( uv, 0, 0 ) );
    if ( SSGI_IS_SKY( wpd.a ) ) return 0.0f;

    float3 P  = SSGI_WorldPos( wpd );
    float  z  = SSGI_LinearZ( wpd );
    float3 N  = SSGI_DecodeNormal( tex2Dlod( NormalBuffer, float4( uv, 0, 0 ) ).rg );
    float3 V  = normalize( g_EyePos - P );   // towards the camera

    float radiusPx    = clamp( g_Radius * g_ProjScale / z, g_MinRadiusPx, g_MaxRadiusPx );
    float worldRadius = radiusPx * z / g_ProjScale;
    float invRadius   = 1.0f / worldRadius;

    float2 bn = tex2Dlod( NoiseBuffer, float4( ( i.vPos + 0.5f ) * 0.015625f, 0, 0 ) ).rg;
    bn = frac( bn + g_Frame * float2( 0.7548776662f, 0.5698402909f ) );

    float3 giSum  = 0.0f;
    float  aoSum  = 0.0f;

    [loop]
    for ( int sl = 0; sl < SSGI_SLICES; sl++ )
    {
        float  phi = ( (float)sl + bn.x ) * ( SSGI_TWOPI / (float)SSGI_SLICES );
        float  sinPhi, cosPhi;
        sincos( phi, sinPhi, cosPhi );
        float2 dirUV = float2( cosPhi, sinPhi ) * g_InvRTSize;   // one trace pixel along the slice

        float4 m0 = 0.0f, m1 = 0.0f, m2 = 0.0f, m3 = 0.0f;

        [loop]
        for ( int st = 0; st < SSGI_STEPS; st++ )
        {
            // quadratic spacing, dense near the pixel
            float  t    = ( (float)st + bn.y ) * ( 1.0f / (float)SSGI_STEPS );
            float2 suv  = uv + dirUV * max( radiusPx * t * t, (float)st + 1.0f );
            if ( suv.x < 0.0f || suv.x > 1.0f || suv.y < 0.0f || suv.y > 1.0f ) break;

            float4 swpd = tex2Dlod( WPDepthBuffer, float4( suv, 0, 0 ) );

            float3 S    = SSGI_WorldPos( swpd );
            float3 d    = S - P;
            float  dist = length( d );
            float3 Vf   = d / max( dist, 1e-4f );

            float cF = dot( N, Vf );

            float valid = ( !SSGI_IS_SKY( swpd.a ) && dist > 1e-3f && cF > 0.02f ) ? 1.0f : 0.0f;

            // back of the occluder, pushed away from the camera
            float3 Vb = normalize( ( S - V * g_Thickness ) - P );
            float cB  = saturate( dot( N, Vb ) );
            cF = saturate( cF );

            float sF = 1.0f - cF * cF;
            float sB = 1.0f - cB * cB;
            float a  = min( sF, sB ) * SSGI_NSECT;
            float b  = max( sF, sB ) * SSGI_NSECT;

            float q     = saturate( dist * invRadius );
            float atten = ( 1.0f - q * q ) * valid;

            float4 o0 = saturate( min( b, kSect0 + 1.0f ) - max( a, kSect0 ) ) * atten;
            float4 o1 = saturate( min( b, kSect1 + 1.0f ) - max( a, kSect1 ) ) * atten;
            float4 o2 = saturate( min( b, kSect2 + 1.0f ) - max( a, kSect2 ) ) * atten;
            float4 o3 = saturate( min( b, kSect3 + 1.0f ) - max( a, kSect3 ) ) * atten;

            float newCov = dot( saturate( o0 - m0 ), 1.0f )
                         + dot( saturate( o1 - m1 ), 1.0f )
                         + dot( saturate( o2 - m2 ), 1.0f )
                         + dot( saturate( o3 - m3 ), 1.0f );

            m0 = max( m0, o0 );
            m1 = max( m1, o1 );
            m2 = max( m2, o2 );
            m3 = max( m3, o3 );

            [branch]
            if ( newCov > 0.0f )
            {
                float3 Nf = SSGI_DecodeNormal( tex2Dlod( NormalBuffer, float4( suv, 0, 0 ) ).rg );
                float  bounce = saturate( dot( Nf, -Vf ) );   // occluder faces us

                float3 c = tex2Dlod( ColorBuffer, float4( suv, 0, 0 ) ).rgb;
                c = lerp( c, SSGI_ToLinear( c ), g_Linearise );

                giSum += c * ( newCov * SSGI_INVNSECT * bounce );
            }
        }

        aoSum += ( dot( m0, 1.0f ) + dot( m1, 1.0f ) + dot( m2, 1.0f ) + dot( m3, 1.0f ) ) * SSGI_INVNSECT;
    }

    float invSlices = 1.0f / (float)SSGI_SLICES;
    return float4( giSum * invSlices, saturate( aoSum * invSlices ) );
}
