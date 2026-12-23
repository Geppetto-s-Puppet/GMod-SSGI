# SSGI for Garry's Mod

Screen space global illumination: ambient occlusion and one bounce of indirect light, traced against the depth buffer. Runs on top of [GShader Library](https://github.com/Akabenko/GShader-library).

<img src="https://github.com/user-attachments/assets/a62422d6-2c8e-4f54-85fa-57de13edda65" />

Top left is off. The rest are different AO / GI strengths on the same view.

## How it works

Four `ps_3_0` passes on GShader's G-buffer, run before translucents.

1. **Trace**, half resolution. Visibility bitmask ([Therrien et al. 2023](https://arxiv.org/pdf/2301.11376)): each slice keeps track of which sectors of the hemisphere are already blocked, so an occluder only sends light through the sectors it is first to cover. `ps_3_0` has no integers, so the mask is 16 floats holding partial coverage. Sectors are uniform in sin²θ, which makes every sector weigh the same under the cosine and removes `acos` from the loop. Steps are spaced quadratically and jittered with blue noise.
2. **Temporal**. `_rt_WPDepth` holds a world position per pixel, so last frame's screen position is one matrix multiply. No motion vectors. History is rejected on depth mismatch and clamped to the 3×3 neighbourhood.
3. **Denoise**. Edge avoiding à-trous ([Dammertz et al. 2010](https://jo.dreggn.org/home/2010_atrous.pdf)), weighted by normal and by distance from the tangent plane.
4. **Composite**. Joint bilateral upsample to full resolution, apply, dither.

## Requirements

- Garry's Mod on the `x86-64` branch. That is where it was written and tested.
- [GShader Library](https://github.com/Akabenko/GShader-library)
- [NikNaks](https://github.com/Nak2/NikNaks)
- HDR on. Options → Video → Advanced → High Dynamic Range: Full.

## Settings

| ConVar | Default | |
|---|---|---|
| `pp_ssgi_ao` | `1.5` | occlusion strength |
| `pp_ssgi_gi` | `2` | bounce strength |
| `pp_ssgi_radius` | `160` | gather radius, world units |
| `pp_ssgi_ao_lightbias` | `0.6` | how much lit pixels are spared from AO. 0 darkens lamps too |
| `pp_ssgi_quality` | `2` | 1 to 4. slices × steps: 4×4, 4×6, 6×8, 8×12 |
| `pp_ssgi_scale` | `1` | trace resolution. 0 full, 1 half, 2 quarter |
| `pp_ssgi_maxradius` | `0.25` | radius cap, fraction of screen height |
| `pp_ssgi_thickness` | `40` | assumed occluder thickness, world units |
| `pp_ssgi_albedo` | `0.5` | how much the bounce takes the colour of the surface it lands on |
| `pp_ssgi_temporal` | `1` | temporal accumulation |
| `pp_ssgi_temporal_alpha` | `0.08` | weight of the new frame |
| `pp_ssgi_temporal_clamp` | `2` | history clamp, std devs |
| `pp_ssgi_temporal_tol` | `0.05` | disocclusion tolerance |
| `pp_ssgi_denoise` | `2` | à-trous passes, 0 to 4 |
| `pp_ssgi_denoise_wide` | `0` | 5×5 kernel instead of 3×3 |
| `pp_ssgi_denoise_z` / `_n` | `2` / `32` | edge tolerance, used by the denoise and the upsample |
| `pp_ssgi_viewmodel` | `0` | 1 lets the weapon in your hands occlude the world |

## Debug

| `pp_ssgi_debug` | |
|---|---|
| 1 | GI only |
| 2 | AO only |
| 3 | GI + AO |
| 4 | normals |
| 5 | depth as rings, one cycle per 128 units |
| 6 | A/B split (`ssgi_ab` toggles it, `pp_ssgi_split` moves the line) |
| 7 | what the effect changed, ×`pp_ssgi_diffgain` |
| 8 | where the G-buffer has data |
| 9 | world grid, a line every 64 units |

- `ssgi_diagnose` prints the state of everything: branch, G-buffer, hooks, materials, render targets.
- `ssgi_preset <name>` applies a test setup. No argument lists them. `ssgi_preset default` puts everything back.
- `ssgi_sweep` screenshots the current view over a range of AO / GI values into `data/ssgi_sweep/`. Close the console after typing it, singleplayer pauses while it is open.

## Limits

- It only knows what is on screen. Walk right up to a corner and the result changes.
- Translucent things (glass, fences, some rails) are drawn after the effect and are not in the depth buffer. They get nothing and cast nothing. Same for every GShader effect.
- At eye level, the line where a far wall meets the floor is weak. The floor there is seen edge-on and a pixel covers more ground than the radius.
- In the GI-only view the seam of a corner is black. Normal, and invisible once AO is on top.
- Normals come from the depth buffer, so curved models are flat per polygon.

## Things I found out the hard way

**Depth and position**
- `_rt_WPDepth.a` is `1 / depth`, and depth is the distance to the camera *plane*, not to the camera. Strafe and it does not change, turn and it does. This is correct and everything assumes it.
- Sky is exactly `1/4000`. Test with `==`, not `<=`. With the float depth buffer, geometry past 4000 units stores a smaller value than the sky and `<=` throws all of it away.
- `_rt_WPDepth.rgb` is `1 / worldPos`. Debug view 9 draws the 64 unit grid from it, and it lines up with the map.
- If you are not sure the depth is fine, do not stare at a grey image. Draw `sin(depth)` (debug view 5). Banding, scale and precision are all visible at once.

**Colour space**
- `screenspace_general` reads every sampler as sRGB and writes sRGB by default. Only 16F textures are exempt. For anything that is data, set `$linearread_basetexture` / `$linearread_texture1..3` and `$linearwrite`.
- Exception: `_rt_NormalsTangents` in its default RGB888 format is written with sRGB on and has to be read with sRGB on. Do not put `$linearread` on that sampler.
- Under HDR anything you draw before the tonemapper gets exposed afterwards. A debug view that writes 0.7 grey can come out white.
- 8 bit output bands on long dark gradients no matter how smooth the maths is. Dither at the end.

**The trace**
- Even steps along the ray skip the contact. Once the radius is more than a few pixels the first step lands past the corner, and distant corners lose their occlusion. Space the steps quadratically.
- A `(1 - d/R)²` falloff leaves a hairline of AO at the edge and nothing else. `1 - (d/R)²` gives a band.
- Bilateral weights on depth *difference* reject every neighbour on a surface seen at a grazing angle, so the blur only runs sideways and noise turns into stripes. Use the distance from the pixel's tangent plane.

**Engine**
- The weapon and hands are in the depth pass, with their own FOV, a few units from the eye. The trace sees a giant object standing on the floor. Return `true` from `PreDrawViewModel` / `PreDrawPlayerHands` when `flags` has `STUDIO_SSAODEPTHTEXTURE`.
- `mat_antialias` 0 and 1 are both "off".
- ShaderCompile parks literal constants in the registers right after the ones you declare. If you count on an engine supplied register, declare it.
- `timer.Simple` does not run in singleplayer while the console is open.

## Building

`build.bat` compiles everything in `shadersrc/` into `shaders/fxc/`. The compiler in `bin/` is ficool2's ShaderCompile.

```
python bin/make_bluenoise_vtf.py materials/texture_samples/ssgi_bluenoise.vtf
```
regenerates the noise texture.

## Banding, before and after

<table>
<tr>
<td><img src="https://github.com/user-attachments/assets/787300b8-80d3-4072-976b-bac29c13203b" /></td>
<td><img src="https://github.com/user-attachments/assets/038e1867-356c-4643-8297-01cc88300527" /></td>
</tr>
</table>

## Thanks

- **Evgeny Akabenko** for GShader Library and for answering questions.
- **ficool2** for the shader compiler.
- **Meetric** for the world position reconstruction.
- **LVutner**
