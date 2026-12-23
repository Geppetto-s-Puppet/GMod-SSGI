// Joint bilateral upsample, composite and debug views.
#include "ssgi_common.h"

sampler ColorBuffer   : register( s0 );   // _rt_FullFrameFB
sampler WPDepthBuffer : register( s1 );   // _rt_WPDepth
sampler NormalBuffer  : register( s2 );   // _rt_NormalsTangents
sampler SSGIBuffer    : register( s3 );   // denoised SSGI, trace resolution

const float4 C0 : register( c0 );   // xy = 1/fullSize   zw = 1/ssgiSize
const float4 C1 : register( c1 );   // x = giScale  y = aoScale  z = albedoBleed  w = debug
const float4 C2 : register( c2 );   // xy = ssgiSize   z = depthTol   w = normalPow
const float4 C3 : register( c3 );   // x = splitX  y = diffGain  z = aoLightBias  w = linearise

#define g_InvFullSize C0.xy
#define g_InvSSGISize C0.zw
#define g_GIScale     C1.x
#define g_AOScale     C1.y
#define g_AlbedoBleed C1.z
#define g_Debug       C1.w
#define g_SSGISize    C2.xy
#define g_DepthTol    C2.z
#define g_NormalPow   C2.w
#define g_Split       C3.x
#define g_DiffGain    C3.y
#define g_AOLightBias C3.z
#define g_Linearise   C3.w

#define DBG_IS( n ) ( abs( g_Debug - (n) ) < 0.5f )

struct PS_INPUT
{
    float2 vPos : VPOS;
    float2 uv   : TEXCOORD0;
};

float4 main( PS_INPUT i ) : COLOR0
{
    float2 uv = ( i.vPos + 0.5f ) * g_InvFullSize;

    float4 color = tex2Dlod( ColorBuffer, float4( uv, 0, 0 ) );
    float4 wpd   = tex2Dlod( WPDepthBuffer, float4( uv, 0, 0 ) );

    if ( DBG_IS( 4 ) )
        return float4( SSGI_DecodeNormal( tex2Dlod( NormalBuffer, float4( uv, 0, 0 ) ).rg ) * 0.5f + 0.5f, 1.0f );

    if ( SSGI_IS_SKY( wpd.a ) )
    {
        if ( DBG_IS( 1 ) ) return float4( 0.0f, 0.0f, 0.0f, 1.0f );   // no indirect light
        if ( DBG_IS( 2 ) ) return float4( 1.0f, 1.0f, 1.0f, 1.0f );   // no occlusion
        if ( DBG_IS( 3 ) ) return float4( 1.0f, 1.0f, 1.0f, 1.0f );
        if ( DBG_IS( 5 ) ) return float4( 1.0f, 1.0f, 1.0f, 1.0f );   // infinitely far
        if ( DBG_IS( 7 ) ) return float4( 0.0f, 0.0f, 0.0f, 1.0f );   // nothing changed
        if ( DBG_IS( 8 ) ) return float4( 1.0f, 0.0f, 1.0f, 1.0f );   // outside coverage
        if ( DBG_IS( 9 ) ) return float4( 0.0f, 0.0f, 0.0f, 1.0f );
        return color;
    }

    float  z = SSGI_LinearZ( wpd );
    float3 P = SSGI_WorldPos( wpd );
    float3 n = SSGI_DecodeNormal( tex2Dlod( NormalBuffer, float4( uv, 0, 0 ) ).rg );

    // 5: depth rings, one cycle per 128 units
    if ( DBG_IS( 5 ) )
        return float4( ( 0.5f + 0.5f * sin( z * ( SSGI_TWOPI / 128.0f ) ) ).xxx, 1.0f );

    // 9: world grid, 64 units
    if ( DBG_IS( 9 ) )
    {
        float3 fr = frac( P * ( 1.0f / 64.0f ) );
        float3 g  = min( fr, 1.0f - fr ) + abs( n ) * 4.0f;
        float  onGrid = ( min( g.x, min( g.y, g.z ) ) < 0.02f ) ? 1.0f : 0.0f;
        return float4( lerp( SSGI_Luma( color.rgb ).xxx * 0.35f, 1.0f.xxx, onGrid ), 1.0f );
    }

    // 8: G-buffer coverage
    if ( DBG_IS( 8 ) )
        return float4( SSGI_Luma( color.rgb ).xxx * 0.6f, 1.0f );

    // 2x2 low res taps, bilinear weights times edge weights
    float2 lowCoord = uv * g_SSGISize - 0.5f;
    float2 lowBase  = floor( lowCoord );
    float2 f        = lowCoord - lowBase;

    float4 bilin = float4( ( 1.0f - f.x ) * ( 1.0f - f.y ),
                                   f.x   * ( 1.0f - f.y ),
                           ( 1.0f - f.x ) *         f.y,
                                   f.x   *         f.y );

    const float2 kQuad[4] = { float2( 0, 0 ), float2( 1, 0 ), float2( 0, 1 ), float2( 1, 1 ) };

    float invZTol = 1.0f / max( g_DepthTol * z * 0.01f, 1e-3f );

    float4 ssgi = 0.0f;
    float  wsum = 0.0f;

    [unroll]
    for ( int t = 0; t < 4; t++ )
    {
        float2 suv = ( lowBase + kQuad[t] + 0.5f ) * g_InvSSGISize;

        float4 swpd = tex2Dlod( WPDepthBuffer, float4( suv, 0, 0 ) );
        float3 sP   = SSGI_WorldPos( swpd );
        float3 sn   = SSGI_DecodeNormal( tex2Dlod( NormalBuffer, float4( suv, 0, 0 ) ).rg );

        float wz = exp( -abs( dot( n, sP - P ) ) * invZTol );
        float wn = pow( max( dot( n, sn ), 1e-4f ), g_NormalPow );
        float w  = SSGI_IS_SKY( swpd.a ) ? 1e-5f : ( bilin[t] * wz * wn + 1e-5f );

        ssgi += tex2Dlod( SSGIBuffer, float4( suv, 0, 0 ) ) * w;
        wsum += w;
    }
    ssgi /= wsum;

    float3 gi = max( ssgi.rgb, 0.0f ) * g_GIScale;
    float  ao = saturate( ssgi.a * g_AOScale );

    if ( DBG_IS( 1 ) ) return float4( gi, 1.0f );                       // indirect only
    if ( DBG_IS( 2 ) ) return float4( ( 1.0f - ao ).xxx, 1.0f );        // occlusion only
    if ( DBG_IS( 3 ) ) return float4( gi + ( 1.0f - ao ).xxx, 1.0f );   // both, unlit

    float3 base = lerp( color.rgb, SSGI_ToLinear( color.rgb ), g_Linearise );

    // direct and indirect are already summed in the framebuffer: go easy on lit pixels
    ao *= saturate( 1.0f - SSGI_Luma( base ) * g_AOLightBias );

    float3 albedo = lerp( 1.0f.xxx, saturate( base * 2.0f ), g_AlbedoBleed );

    float3 result = base * ( 1.0f - ao ) + gi * albedo;
    result = lerp( result, SSGI_FromLinear( result ), g_Linearise );

    // 6: A/B split, 7: difference
    if ( DBG_IS( 6 ) )
    {
        if ( uv.x < g_Split - g_InvFullSize.x ) return color;
        if ( uv.x < g_Split + g_InvFullSize.x ) return float4( 1.0f, 0.0f, 1.0f, 1.0f );
    }

    if ( DBG_IS( 7 ) )
        return float4( abs( result - color.rgb ) * g_DiffGain, 1.0f );

    // dither against 8 bit banding in the dark ramps
    float  ign = frac( 52.9829189f * frac( dot( i.vPos, float2( 0.06711056f, 0.00583715f ) ) ) );
    float3 rs  = sqrt( max( result, 0.0f ) ) + ( ign - 0.5f ) * ( 1.0f / 255.0f );
    result = rs * rs;

    return float4( result, color.a );
}
