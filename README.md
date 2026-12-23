# SSGI for Garry's Mod

This shader adds ambient occlusion and one bounce of indirect light!
[Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?edit=true&id=3861745463)

It only sees what is on screen. Translucent objects are skipped, and normals are per polygon because GShader rebuilds them from depth.

1. The trace runs at half resolution and uses a visibility bitmask ([Therrien et al. 2023](https://arxiv.org/pdf/2301.11376)). The mask is 16 floats because `ps_3_0` has no integers. Sectors are uniform in sin²θ, so each has the same cosine weight. Steps are jittered with blue noise.
2. The result is reprojected with the world position from `_rt_WPDepth`, so no motion vectors are needed. History is dropped on depth mismatch and clamped to the 3×3 neighbourhood.
3. It is denoised with an edge avoiding à-trous filter ([Dammertz et al. 2010](https://jo.dreggn.org/home/2010_atrous.pdf)), then upsampled, applied and dithered.

<img src="https://github.com/user-attachments/assets/a62422d6-2c8e-4f54-85fa-57de13edda65" />

## Requirements

- Garry's Mod on the `x86-64` branch
- [GShader Library](https://github.com/Akabenko/GShader-library)
- [NikNaks](https://github.com/Nak2/NikNaks)
- HDR set to Full in Options → Video → Advanced

## Settings

| ConVar | Default | |
|---|---|---|
| `pp_ssgi_ao` | `1.5` | AO strength |
| `pp_ssgi_gi` | `2` | GI strength |
| `pp_ssgi_radius` | `160` | radius in world units |
| `pp_ssgi_ao_lightbias` | `0.6` | less AO on bright pixels |
| `pp_ssgi_quality` | `2` | 1 to 4. Slices × steps: 4×4, 4×6, 6×8, 8×12 |
| `pp_ssgi_scale` | `1` | trace resolution. 0 full, 1 half, 2 quarter |

| `pp_ssgi_debug` | |
|---|---|
| 1 | GI only |
| 2 | AO only |
| 3 | GI and AO |
| 4 | normals |
| 5 | depth rings, 128 units per cycle |
| 6 | A/B split (`ssgi_ab`, `pp_ssgi_split`) |
| 7 | difference × `pp_ssgi_diffgain` |
| 8 | G-buffer coverage |
| 9 | world grid, 64 units |

- `ssgi_diagnose` prints the state of the pipeline.
- `ssgi_preset <name>` applies a test setup. `ssgi_preset` lists them.
- `ssgi_sweep` saves screenshots over a range of AO and GI values to `data/ssgi_sweep/`. Close the console first, singleplayer pauses while it is open.

## Notes

Depth

- `_rt_WPDepth.a` is `1 / depth`. Depth is the distance to the camera plane, not to the camera.
- Sky is exactly `1/4000`. Use `==`, not `<=`: past 4000 units, geometry is smaller than the sky value.
- `_rt_WPDepth.rgb` is `1 / worldPos`.

Colour space

- `screenspace_general` reads and writes sRGB by default, except for 16F textures. For data, set `$linearread_basetexture`, `$linearread_texture1` to `3` and `$linearwrite`.
- Don't set `$linearread` for `_rt_NormalsTangents`. It is RGB888 by default and GShader writes it as sRGB.
- With HDR, tonemapping runs after the shader. A debug view that writes 0.7 can look white.

Trace

- Evenly spaced steps jump over the corner when the radius is large, and far corners lose AO. Quadratic spacing fixes it.
- `(1 - d/R)²` falloff leaves only a thin line of AO. `1 - (d/R)²` gives a band.
- Bilateral weights on depth difference reject every neighbour on a surface seen at a low angle, and the noise turns into stripes. Use the distance from the tangent plane.

Engine

- The weapon and hands are in the depth pass, close to the eye and with their own FOV. Return `true` from `PreDrawViewModel` and `PreDrawPlayerHands` when `flags` has `STUDIO_SSAODEPTHTEXTURE`.
- `mat_antialias` 0 and 1 are both off.
- ShaderCompile puts literal constants in the registers after the ones you declare.

Build

- `build.bat` compiles `shadersrc/` into `shaders/fxc/`.
- `python bin/make_bluenoise_vtf.py materials/texture_samples/ssgi_bluenoise.vtf` rebuilds the noise texture.

8 bit output bands on dark gradients. Left is before dithering, right is after.

<p>
<img src="https://github.com/user-attachments/assets/787300b8-80d3-4072-976b-bac29c13203b" width="46%" />
<img src="https://github.com/user-attachments/assets/038e1867-356c-4643-8297-01cc88300527" width="52%" />
</p>

## Special thanks

- **Evgeny Akabenko** for GShader Library, the G-buffer this runs on, and for most of what I know about Source shaders
- **LVutner** for the velocity encoding and the DX10/DX11 to DX9 upsampling work
- **ficool2** for the Source Shader SDK and the compiler in `bin/`
- **Meetric** for the world position reconstruction
