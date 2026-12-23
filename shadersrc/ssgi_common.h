// Shared helpers.
// screenspace_general: s0-s3 = $basetexture, $texture1-3. c0-c3 = $c0-$c3. c11 = $viewprojmat.
// _rt_WPDepth: rgb = 1/worldPos, a = 1/depth. _rt_NormalsTangents: rg = octahedral normal.
#ifndef SSGI_COMMON_H
#define SSGI_COMMON_H

#define SSGI_SKY 0.00025f

// sky is exactly 1/4000. equality, not <=: the float depth buffer goes past 1, so far geometry is smaller
#define SSGI_IS_SKY( a ) ( abs( (a) - SSGI_SKY ) < SSGI_SKY * 1e-4f || (a) <= 0.0f )

#define SSGI_TWOPI  6.28318531f

float3 SSGI_DecodeNormal( float2 f )
{
    f = f * 2.0f - 1.0f;
    float3 n = float3( f.x, f.y, 1.0f - abs( f.x ) - abs( f.y ) );
    float t = saturate( -n.z );
    n.xy += n.xy >= 0.0f ? -t : t;
    return normalize( n );
}

float3 SSGI_WorldPos( float4 wpd ) { return 1.0f / wpd.rgb; }
float  SSGI_LinearZ ( float4 wpd ) { return 1.0f / max( wpd.a, 1e-7f ); }

float SSGI_Luma( float3 c ) { return dot( c, float3( 0.2126f, 0.7152f, 0.0722f ) ); }

float3 SSGI_ToLinear  ( float3 c ) { return c * c; }
float3 SSGI_FromLinear( float3 c ) { return sqrt( max( c, 0.0f ) ); }

#endif // SSGI_COMMON_H
