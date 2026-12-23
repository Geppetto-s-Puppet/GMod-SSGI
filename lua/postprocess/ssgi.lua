-- Screen space global illumination for Garry's Mod.
-- Needs the GShader library: _rt_WPDepth, _rt_NormalsTangents, pp_vs30.
-- trace -> temporal -> a-trous -> composite -> copyz, run from PostDrawReconstructionEffects.

if not CLIENT then return end

local NAME = "SSGI"

local cv = {}
local function Def( key, name, default, min, max, help )
    cv[key] = CreateClientConVar( name, tostring( default ), true, false, help or "", min, max )
    return cv[key]
end

local enabled = Def( "enable", "pp_ssgi", 0, 0, 1, "Enable screen space global illumination." )

Def( "quality",   "pp_ssgi_quality",      2,    1,    4, "1 low, 2 medium, 3 high, 4 ultra." )
Def( "scale",     "pp_ssgi_scale",        1,    0,    2, "Trace resolution. 0 full, 1 half, 2 quarter." )
Def( "radius",    "pp_ssgi_radius",     160,   16, 1024, "Gather radius in world units." )
Def( "maxradius", "pp_ssgi_maxradius", 0.25, 0.02,  0.5, "Gather radius cap, as a fraction of trace height." )
Def( "thickness", "pp_ssgi_thickness",   40,    1,  512, "Assumed occluder thickness in world units." )

Def( "gi",     "pp_ssgi_gi",     2.0, 0, 8, "Indirect light intensity." )
Def( "ao",     "pp_ssgi_ao",     1.5, 0, 4, "Occlusion intensity." )
Def( "albedo", "pp_ssgi_albedo", 0.5, 0, 1, "How much the bounce is tinted by the receiving surface." )

Def( "temporal",       "pp_ssgi_temporal",          1,     0,   1, "Accumulate over reprojected frames." )
Def( "temporal_alpha", "pp_ssgi_temporal_alpha", 0.08,  0.01,   1, "New frame weight. Lower is smoother and ghosts more." )
Def( "temporal_clamp", "pp_ssgi_temporal_clamp",  2.0,   0.5,   8, "History clamp width in neighbourhood std devs." )
Def( "temporal_tol",   "pp_ssgi_temporal_tol",   0.05, 0.005, 0.5, "Disocclusion depth tolerance, relative." )

Def( "denoise",      "pp_ssgi_denoise",        2,    0,   4, "A-trous iterations." )
Def( "denoise_wide", "pp_ssgi_denoise_wide",   0,    0,   1, "Use the 5x5 kernel instead of 3x3." )
Def( "denoise_z",    "pp_ssgi_denoise_z",    2.0,  0.1,  32, "Edge tolerance, % of depth. Shared by the denoise and the upsample." )
Def( "denoise_n",    "pp_ssgi_denoise_n",     32,    1, 256, "Normal tolerance exponent." )

Def( "viewmodel", "pp_ssgi_viewmodel", 0, 0, 1, "Let the first person weapon and hands occlude the world. Off keeps them out of the depth pass." )
Def( "ao_lightbias", "pp_ssgi_ao_lightbias", 0.6, 0,  4, "Fade occlusion out on brightly lit pixels. 0 occludes direct light too." )
Def( "split",        "pp_ssgi_split",        0.5, 0,  1, "Divider position for debug view 6." )
Def( "diffgain",     "pp_ssgi_diffgain",      12, 1, 64, "Amplification for debug view 7." )

local debugging = Def( "debug", "pp_ssgi_debug", 0, 0, 9,
    "0 off, 1 GI, 2 AO, 3 GI+AO, 4 normals, 5 depth rings (128u), 6 A/B split, 7 difference, 8 coverage, 9 world grid (64u)." )

-- menu
local function Slider( panel, label, key, integer )
    panel:AddControl( "Slider", {
        Label   = label,
        Command = cv[key]:GetName(),
        Min     = tostring( cv[key]:GetMin() ),
        Max     = tostring( cv[key]:GetMax() ),
        Type    = integer and "Integer" or "Float",
        Help    = false,
    } )
end

list.Set( "PostProcess", "Screen Space Global Illumination", {
    icon     = "gui/postprocess/icon.jpg",
    convar   = enabled:GetName(),
    category = "#shaders_pp",
    cpanel   = function( panel )
        panel:Help( "Indirect lighting and occlusion traced against the depth buffer.\nRequires the GShader library." )

        local defaults, names = {}, {}
        for _, c in pairs( cv ) do
            defaults[c:GetName()] = c:GetDefault()
            names[#names + 1] = c:GetName()
        end

        panel:AddControl( "ComboBox", {
            MenuButton = 1,
            Folder     = "ssgi",
            Options    = { ["#preset.default"] = defaults },
            CVars      = names,
        } )

        panel:AddControl( "CheckBox", { Label = "Enable", Command = enabled:GetName() } )

        local quality = panel:AddControl( "combobox", {
            Label   = "Quality",
            Command = cv.quality:GetName(),
            Options = {},
            CVars   = { cv.quality:GetName() },
            Help    = false,
        } )
        quality:AddChoice( "Low (4 slices, 4 steps)",    { [cv.quality:GetName()] = "1" } )
        quality:AddChoice( "Medium (4 slices, 6 steps)", { [cv.quality:GetName()] = "2" } )
        quality:AddChoice( "High (6 slices, 8 steps)",  { [cv.quality:GetName()] = "3" } )
        quality:AddChoice( "Ultra (8 slices, 12 steps)", { [cv.quality:GetName()] = "4" } )
        quality:SetSortItems( false )
        quality:ChooseOptionID( math.Clamp( cv.quality:GetInt(), 1, 4 ) )

        local scale = panel:AddControl( "combobox", {
            Label   = "Trace resolution",
            Command = cv.scale:GetName(),
            Options = {},
            CVars   = { cv.scale:GetName() },
            Help    = false,
        } )
        scale:AddChoice( "Full",    { [cv.scale:GetName()] = "0" } )
        scale:AddChoice( "Half",    { [cv.scale:GetName()] = "1" } )
        scale:AddChoice( "Quarter", { [cv.scale:GetName()] = "2" } )
        scale:SetSortItems( false )
        scale:ChooseOptionID( math.Clamp( cv.scale:GetInt(), 0, 2 ) + 1 )

        panel:Help( "Gather" )
        Slider( panel, "Radius (units)",     "radius" )
        Slider( panel, "Radius cap",         "maxradius" )
        Slider( panel, "Occluder thickness", "thickness" )

        panel:Help( "Look" )
        Slider( panel, "GI intensity", "gi" )
        Slider( panel, "AO intensity", "ao" )
        Slider( panel, "Spare lit pixels from AO", "ao_lightbias" )
        Slider( panel, "Colour bleed", "albedo" )

        panel:Help( "Temporal" )
        panel:AddControl( "CheckBox", { Label = "Temporal accumulation", Command = cv.temporal:GetName() } )
        Slider( panel, "New frame weight",        "temporal_alpha" )
        Slider( panel, "History clamp",           "temporal_clamp" )
        Slider( panel, "Disocclusion tolerance",  "temporal_tol" )

        panel:Help( "Denoise" )
        Slider( panel, "A-trous iterations", "denoise", true )
        panel:AddControl( "CheckBox", { Label = "Wide (5x5) kernel", Command = cv.denoise_wide:GetName() } )
        Slider( panel, "Edge tolerance",      "denoise_z" )
        Slider( panel, "Normal tolerance",    "denoise_n" )

        panel:Help( "Debug" )
        local dbg = panel:AddControl( "combobox", {
            Label   = "View",
            Command = debugging:GetName(),
            Options = {},
            CVars   = { debugging:GetName() },
            Help    = false,
        } )
        local views = { "Off", "Indirect light", "Occlusion", "Indirect light + occlusion",
                        "World normals", "Depth rings (128 units)", "A/B split", "Difference (amplified)",
                        "G-buffer coverage", "World grid (64 units)" }
        for i, label in ipairs( views ) do
            dbg:AddChoice( label, { [debugging:GetName()] = tostring( i - 1 ) } )
        end
        dbg:SetSortItems( false )
        dbg:ChooseOptionID( math.Clamp( debugging:GetInt(), 0, 9 ) + 1 )

        Slider( panel, "Split position", "split" )
        Slider( panel, "Difference gain", "diffgain" )
    end,
} )

-- state
local mats, rt = {}, {}
local traceMats, atrousMats = {}, {}

local rtW, rtH = 0, 0
local histIndex = 0
local frameIndex = 0
local prevViewProj
local pendingClear = false

local diag = { draws = 0, lastDraw = 0, setup = false, enabled = false, bail = "Draw has never run" }

local RT_FLAGS = bit.bor( 4, 8, 256, 512, 32768, 8388608 )

local function BuildRenderTargets()
    local div = 2 ^ math.Clamp( cv.scale:GetInt(), 0, 2 )
    rtW = math.max( math.floor( ScrW() / div ), 16 )
    rtH = math.max( math.floor( ScrH() / div ), 16 )

    local tag = "_" .. rtW .. "x" .. rtH

    -- size goes in the name: GetRenderTargetEx returns the existing RT for a known name
    local function Make( name, format )
        return GetRenderTargetEx( name .. tag, rtW, rtH, RT_SIZE_LITERAL,
            MATERIAL_RT_DEPTH_NONE, RT_FLAGS, 0, format )
    end

    rt.raw   = Make( "_rt_ssgi_raw",   IMAGE_FORMAT_RGBA16161616F )
    rt.hist0 = Make( "_rt_ssgi_hist0", IMAGE_FORMAT_RGBA16161616F )
    rt.hist1 = Make( "_rt_ssgi_hist1", IMAGE_FORMAT_RGBA16161616F )
    rt.blur  = Make( "_rt_ssgi_blur",  IMAGE_FORMAT_RGBA16161616F )
    rt.prevz = Make( "_rt_ssgi_prevz", IMAGE_FORMAT_R32F )

    pendingClear = true
    prevViewProj = nil
end

local function LoadMaterials()
    traceMats = {
        Material( "pp/ssgi_trace_low" ),
        Material( "pp/ssgi_trace_medium" ),
        Material( "pp/ssgi_trace_high" ),
        Material( "pp/ssgi_trace_ultra" ),
    }
    atrousMats = {
        [0] = Material( "pp/ssgi_atrous_fast" ),
        [1] = Material( "pp/ssgi_atrous_wide" ),
    }

    mats.temporal  = Material( "pp/ssgi_temporal" )
    mats.copyz     = Material( "pp/ssgi_copyz" )
    mats.composite = Material( "pp/ssgi_composite" )
end

local function SetVec4( mat, reg, x, y, z, w )
    mat:SetFloat( "$c" .. reg .. "_x", x or 0 )
    mat:SetFloat( "$c" .. reg .. "_y", y or 0 )
    mat:SetFloat( "$c" .. reg .. "_z", z or 0 )
    mat:SetFloat( "$c" .. reg .. "_w", w or 0 )
end

local function Pass( target, mat )
    render.PushRenderTarget( target )
        render.SetMaterial( mat )
        render.DrawScreenQuad()
    render.PopRenderTarget()
end

local function Draw( viewSetup )
    if not shaderlib then                       diag.bail = "shaderlib global is nil"   return end
    if not shaderlib.CanDrawEffects then        diag.bail = "shaderlib.CanDrawEffects missing (reconstruction never initialised)" return end
    if not shaderlib.CanDrawEffects() then      diag.bail = "shaderlib.CanDrawEffects() returned false" return end
    if hook.Run( "ShouldDrawSSGI" ) == false then diag.bail = "a ShouldDrawSSGI hook returned false" return end
    if not rt.raw then                          diag.bail = "render targets not built"  return end

    diag.bail = nil
    diag.draws = diag.draws + 1
    diag.lastDraw = RealTime()

    viewSetup = viewSetup or render.GetViewSetup()
    local eye = EyePos()

    if pendingClear then
        pendingClear = false
        for _, t in pairs( rt ) do
            render.PushRenderTarget( t )
            render.Clear( 0, 0, 0, 0 )
            render.PopRenderTarget()
        end
    end

    local invW, invH = 1 / rtW, 1 / rtH
    local scrW, scrH = ScrW(), ScrH()

    frameIndex = ( frameIndex + 1 ) % 64

    local linearise = render.GetHDREnabled() and 0 or 1

    render.UpdateScreenEffectTexture()
    local screen = render.GetScreenEffectTexture()

    -- trace
    local trace  = traceMats[ math.Clamp( cv.quality:GetInt(), 1, 4 ) ]
    local radius = cv.radius:GetFloat()
    local projScale = 0.5 * rtW / math.tan( math.rad( viewSetup.fov ) * 0.5 )

    trace:SetTexture( "$basetexture", screen )
    SetVec4( trace, 0, invW, invH, rtW, rtH )
    SetVec4( trace, 1, radius, projScale, cv.thickness:GetFloat(), 4 )
    SetVec4( trace, 2, frameIndex, math.max( rtH * cv.maxradius:GetFloat(), 4 ), 0, 0 )
    SetVec4( trace, 3, eye.x, eye.y, eye.z, linearise )

    Pass( rt.raw, trace )

    local current = rt.raw

    -- temporal
    local viewProj = shaderlib.GetViewProjMatrix( viewSetup )

    if cv.temporal:GetBool() and prevViewProj then
        local prevHist = histIndex == 0 and rt.hist0 or rt.hist1
        local newHist  = histIndex == 0 and rt.hist1 or rt.hist0

        mats.temporal:SetTexture( "$basetexture", rt.raw )
        mats.temporal:SetTexture( "$texture2", prevHist )
        mats.temporal:SetTexture( "$texture3", rt.prevz )
        mats.temporal:SetMatrix( "$viewprojmat", prevViewProj )
        SetVec4( mats.temporal, 0, invW, invH, rtW, rtH )
        SetVec4( mats.temporal, 1, cv.temporal_alpha:GetFloat(),
                 cv.temporal_clamp:GetFloat(), cv.temporal_tol:GetFloat(), 0 )

        Pass( newHist, mats.temporal )

        histIndex = 1 - histIndex
        current = newHist
    end

    -- a-trous, ping-pong between blur and raw
    local iterations = cv.denoise:GetInt()
    if iterations > 0 then
        local atrous = atrousMats[ cv.denoise_wide:GetInt() ]
        local pool, slot = { rt.blur, rt.raw }, 1

        for i = 1, iterations do
            if pool[slot] == current then slot = 3 - slot end
            local dst = pool[slot]

            atrous:SetTexture( "$basetexture", current )
            SetVec4( atrous, 0, invW, invH, rtW, rtH )
            SetVec4( atrous, 1, 2 ^ ( i - 1 ), cv.denoise_z:GetFloat(),
                     cv.denoise_n:GetFloat(), 0 )

            Pass( dst, atrous )

            current = dst
            slot = 3 - slot
        end
    end

    -- composite
    mats.composite:SetTexture( "$basetexture", screen )
    mats.composite:SetTexture( "$texture3", current )
    SetVec4( mats.composite, 0, 1 / scrW, 1 / scrH, invW, invH )
    SetVec4( mats.composite, 1, cv.gi:GetFloat(), cv.ao:GetFloat(),
             cv.albedo:GetFloat(), debugging:GetInt() )
    SetVec4( mats.composite, 2, rtW, rtH, cv.denoise_z:GetFloat() * 0.5, cv.denoise_n:GetFloat() )
    SetVec4( mats.composite, 3, cv.split:GetFloat(), cv.diffgain:GetFloat(),
             cv.ao_lightbias:GetFloat(), linearise )

    -- screenspace_general writes depth
    render.OverrideDepthEnable( true, false )
        render.SetMaterial( mats.composite )
        render.DrawScreenQuad()
    render.OverrideDepthEnable( false, false )

    if cv.temporal:GetBool() then
        SetVec4( mats.copyz, 0, invW, invH, rtW, rtH )
        Pass( rt.prevz, mats.copyz )
    end

    prevViewProj = viewProj
end

local function Enable()
    if not shaderlib then
        MsgN( "[SSGI] GShader library not found. Subscribe to it and make sure it is enabled, then run ssgi_diagnose." )
        return
    end

    if not GetConVar( "r_shaderlib" ):GetBool() then RunConsoleCommand( "r_shaderlib", "1" ) end
    if not GetConVar( "r_shaderlib_depthbuffer" ):GetBool() then RunConsoleCommand( "r_shaderlib_depthbuffer", "1" ) end

    BuildRenderTargets()
    hook.Add( "PostDrawReconstructionEffects", NAME, Draw )

    -- keep the weapon and hands out of the depth pass
    local function SkipInDepthPass( flags )
        if cv.viewmodel:GetBool() then return end
        if flags and bit.band( flags, STUDIO_SSAODEPTHTEXTURE ) ~= 0 then return true end
    end
    hook.Add( "PreDrawViewModel",   NAME, function( _, _, _, flags ) return SkipInDepthPass( flags ) end )
    hook.Add( "PreDrawPlayerHands", NAME, function( _, _, _, _, flags ) return SkipInDepthPass( flags ) end )
    diag.enabled = true
    MsgN( "[SSGI] enabled at " .. rtW .. "x" .. rtH )
end

local function Disable()
    hook.Remove( "PostDrawReconstructionEffects", NAME )
    hook.Remove( "PreDrawViewModel", NAME )
    hook.Remove( "PreDrawPlayerHands", NAME )
    diag.enabled = false
end

local function Setup()
    if diag.setup then return end

    LoadMaterials()

    cvars.AddChangeCallback( enabled:GetName(), function( _, _, new )
        if tobool( new ) then Enable() else Disable() end
    end, NAME )

    local function Rebuild()
        if enabled:GetBool() then BuildRenderTargets() end
    end
    cvars.AddChangeCallback( cv.scale:GetName(), Rebuild, NAME )
    hook.Add( "OnScreenSizeChanged", NAME, Rebuild )

    diag.setup = true
    INITED_SSGI = true

    if enabled:GetBool() then Enable() end
end

if INITED_SSGI then Setup() end

hook.Add( "InitPostShaderlib", NAME, function()
    timer.Simple( 1, Setup )
end )

timer.Simple( 5, Setup )

-- diagnostics
concommand.Add( "ssgi_diagnose", function()
    local function line( k, v ) MsgN( string.format( "  %-28s %s", k, tostring( v ) ) ) end

    MsgN( "" )
    MsgN( "===== SSGI diagnose =====" )

    line( "BRANCH", BRANCH )
    line( "DX level", render.GetDXLevel() )
    line( "screen", ScrW() .. "x" .. ScrH() )
    line( "mat_antialias", GetConVar( "mat_antialias" ):GetInt() ..
        ( GetConVar( "mat_antialias" ):GetInt() <= 1 and "  (off)"
          or "  (MSAA on, recommended off - MRT and MSAA can conflict. Set it in Options > Video, not the console: it is not archived to a cfg and resets every launch)" ) )
    line( "mat_viewportscale", GetConVar( "mat_viewportscale" ):GetFloat() .. "  (must be 1)" )
    line( "HDR enabled", tostring( render.GetHDREnabled() ) .. "  (mat_hdr_level " .. GetConVar( "mat_hdr_level" ):GetInt() .. ")" )

    MsgN( "-- GShader library --" )
    line( "shaderlib global", shaderlib and "present" or "MISSING - addon not installed/enabled" )
    if shaderlib then
        line( "CanDrawEffects", shaderlib.CanDrawEffects and "present" or "MISSING" )
        line( "GetViewProjMatrix", shaderlib.GetViewProjMatrix and "present" or "MISSING" )
        line( "rt_WPDepth", shaderlib.rt_WPDepth and
            ( shaderlib.rt_WPDepth:GetName() .. " " .. shaderlib.rt_WPDepth:Width() .. "x" .. shaderlib.rt_WPDepth:Height() ) or "MISSING" )
        line( "rt_NormalsTangents", shaderlib.rt_NormalsTangents and shaderlib.rt_NormalsTangents:GetName() or "MISSING" )
    end
    for _, name in ipairs( { "r_shaderlib", "r_shaderlib_depthbuffer", "r_shaderlib_wn_format",
                             "r_shaderlib_wn_reconsruction", "r_shaderlib_3dskybox" } ) do
        local c = GetConVar( name )
        line( name, c and c:GetString() or "CONVAR MISSING" )
    end
    line( "reconstruction hook", hook.GetTable()["PreDrawTranslucentRenderables"]
        and hook.GetTable()["PreDrawTranslucentRenderables"]["shaderlib"] and "installed" or "NOT INSTALLED" )

    MsgN( "-- SSGI --" )
    line( "setup ran", diag.setup )
    line( "enabled", diag.enabled )
    line( "pp_ssgi", enabled:GetInt() )
    line( "draw hook", hook.GetTable()["PostDrawReconstructionEffects"]
        and hook.GetTable()["PostDrawReconstructionEffects"][NAME] and "installed" or "NOT INSTALLED" )
    line( "Draw calls", diag.draws )
    line( "last Draw", diag.draws > 0 and string.format( "%.2fs ago", RealTime() - diag.lastDraw ) or "never" )
    line( "bailed because", diag.bail or "not bailing" )
    line( "trace resolution", rtW .. "x" .. rtH )

    MsgN( "-- materials --" )
    local all = { composite = mats.composite, temporal = mats.temporal, copyz = mats.copyz,
                  atrous_fast = atrousMats[0], atrous_wide = atrousMats[1] }
    for i, q in ipairs( { "low", "medium", "high", "ultra" } ) do all["trace_" .. q] = traceMats[i] end
    for name, m in SortedPairs( all ) do
        line( name, not m and "NOT LOADED" or ( m:IsError() and "ERROR - vmt or vcs missing" or "ok" ) )
    end

    MsgN( "-- render targets --" )
    for name, t in SortedPairs( rt ) do
        line( name, t and ( t:GetName() .. " " .. t:Width() .. "x" .. t:Height() ) or "nil" )
    end

    MsgN( "=========================" )
    MsgN( "" )
end, nil, "Print SSGI pipeline state to the console." )

-- test presets, see VALIDATION.md
local presets = {}

presets["default"] = { desc = "Ship defaults." }

presets["reference"] = {
    desc = "Converged ground truth. Full res, ultra, no spatial denoise, sticky history.\nStand still ~3 seconds before judging. Slow on purpose - this is the target.",
    pp_ssgi_scale = 0, pp_ssgi_quality = 4,
    pp_ssgi_denoise = 0,
    pp_ssgi_temporal = 1, pp_ssgi_temporal_alpha = 0.02, pp_ssgi_temporal_clamp = 8,
    pp_ssgi_debug = 0,
}

presets["ao"] = {
    desc = "Occlusion only, cranked, shown raw.\nCorners and contacts darken; flat open ground stays white.",
    pp_ssgi_gi = 0, pp_ssgi_ao = 2.5, pp_ssgi_ao_lightbias = 0,
    pp_ssgi_radius = 220, pp_ssgi_quality = 3, pp_ssgi_debug = 2,
}

presets["gi"] = {
    desc = "Colour bleed only, cranked. Stand close to a saturated wall.\nThe floor should pick up its hue and lose it as you back away.",
    pp_ssgi_ao = 0, pp_ssgi_gi = 4, pp_ssgi_albedo = 1,
    pp_ssgi_radius = 260, pp_ssgi_quality = 3, pp_ssgi_debug = 0,
}

presets["noise"] = {
    desc = "Worst case: quarter res, low quality, no temporal, no denoise.\nThis is the raw trace. Screenshot it, then run 'clean' from the same spot.",
    pp_ssgi_scale = 2, pp_ssgi_quality = 1,
    pp_ssgi_temporal = 0, pp_ssgi_denoise = 0, pp_ssgi_debug = 3,
}

presets["clean"] = {
    desc = "Same trace as 'noise' with the full denoise chain on.\nThe difference between the two screenshots is the denoiser's entire job.",
    pp_ssgi_scale = 2, pp_ssgi_quality = 1,
    pp_ssgi_temporal = 1, pp_ssgi_denoise = 3, pp_ssgi_denoise_wide = 1, pp_ssgi_debug = 3,
}

presets["ghost"] = {
    desc = "Temporal pushed until it fails. Strafe past a prop and watch for smears.\nSome trailing is expected; an imprint that never fades is a bug.",
    pp_ssgi_temporal = 1, pp_ssgi_temporal_alpha = 0.02, pp_ssgi_temporal_clamp = 8,
    pp_ssgi_temporal_tol = 0.5, pp_ssgi_debug = 3,
}

presets["halo"] = {
    desc = "Upsample guard rails removed at quarter res.\nBlocky haloes on silhouettes are the expected failure. 'default' should kill them.",
    pp_ssgi_scale = 2, pp_ssgi_denoise_z = 32, pp_ssgi_denoise_n = 1,
    pp_ssgi_ao = 2, pp_ssgi_ao_lightbias = 0, pp_ssgi_debug = 2,
}

presets["diff"] = {
    desc = "Amplified difference. Shows exactly which pixels the effect changed.",
    pp_ssgi_debug = 7, pp_ssgi_diffgain = 12,
}

presets["coverage"] = {
    desc = "Where SSGI can reach at all. Magenta means no G-buffer behind the pixel:\nreal sky, the 3D skybox, and anything past the reconstruction range.",
    pp_ssgi_debug = 8,
}

presets["ab"] = {
    desc = "A/B split. Left of the magenta line is untouched, right is the effect.",
    pp_ssgi_debug = 6, pp_ssgi_split = 0.5,
}

local function ApplyPreset( name )
    local p = presets[name]
    if not p then return false end

    for _, c in pairs( cv ) do
        if c ~= enabled then RunConsoleCommand( c:GetName(), c:GetDefault() ) end
    end
    for k, v in pairs( p ) do
        if k ~= "desc" then RunConsoleCommand( k, tostring( v ) ) end
    end

    MsgN( "" )
    MsgN( "[SSGI] preset: " .. name )
    for text in string.gmatch( p.desc, "[^\n]+" ) do MsgN( "       " .. text ) end
    MsgN( "" )
    return true
end

concommand.Add( "ssgi_preset", function( _, _, args )
    local name = string.lower( args[1] or "" )

    if not ApplyPreset( name ) then
        MsgN( "" )
        MsgN( "[SSGI] usage: ssgi_preset <name>" )
        for key in SortedPairs( presets ) do
            MsgN( string.format( "  %-10s %s", key, string.match( presets[key].desc, "^[^\n]*" ) ) )
        end
        MsgN( "" )
    end
end, function( _, argStr )
    local out = {}
    local partial = string.Trim( string.lower( argStr ) )
    for key in SortedPairs( presets ) do
        if string.find( key, partial, 1, true ) == 1 then out[#out + 1] = "ssgi_preset " .. key end
    end
    return out
end, "Apply a validation preset. Run with no argument to list them." )

-- ssgi_sweep: screenshots of the current view over a range of settings, into data/ssgi_sweep
local sweeping = false

concommand.Add( "ssgi_sweep", function()
    if sweeping then return end
    if not enabled:GetBool() then MsgN( "[SSGI] turn pp_ssgi on first." ) return end
    sweeping = true

    local saved = {}
    for _, c in pairs( cv ) do saved[c:GetName()] = c:GetString() end
    for _, name in ipairs( { "cl_drawhud", "r_drawviewmodel" } ) do saved[name] = GetConVar( name ):GetString() end

    local shots = { { name = "00_off", ao = 0, lb = 0, gi = 0 } }
    for _, ao in ipairs( { 1, 2, 3 } ) do
        for _, lb in ipairs( { 0, 0.6 } ) do
            shots[#shots + 1] = { name = string.format( "ao%d_lb%02d_gi0", ao, lb * 10 ), ao = ao, lb = lb, gi = 0 }
        end
    end
    for _, gi in ipairs( { 1, 2, 4 } ) do
        shots[#shots + 1] = { name = string.format( "ao0_lb00_gi%d", gi ), ao = 0, lb = 0, gi = gi }
    end
    shots[#shots + 1] = { name = "zz_ao2_lb03_gi1", ao = 2, lb = 0.3, gi = 1 }
    shots[#shots + 1] = { name = "zz_ao2_lb03_gi2", ao = 2, lb = 0.3, gi = 2 }

    file.CreateDir( "ssgi_sweep" )
    for _, c in pairs( cv ) do
        if c ~= enabled then RunConsoleCommand( c:GetName(), c:GetDefault() ) end
    end
    RunConsoleCommand( "cl_drawhud", "0" )
    RunConsoleCommand( "r_drawviewmodel", "0" )

    local i = 0
    local function Next()
        i = i + 1
        local shot = shots[i]
        if not shot then
            for name, value in pairs( saved ) do RunConsoleCommand( name, value ) end
            sweeping = false
            MsgN( "[SSGI] sweep done: " .. #shots .. " images in garrysmod/data/ssgi_sweep/" )
            return
        end

        RunConsoleCommand( "pp_ssgi_ao", tostring( shot.ao ) )
        RunConsoleCommand( "pp_ssgi_ao_lightbias", tostring( shot.lb ) )
        RunConsoleCommand( "pp_ssgi_gi", tostring( shot.gi ) )
        MsgN( "[SSGI] sweep " .. i .. "/" .. #shots .. "  " .. shot.name )

        timer.Simple( 2.5, function()
            hook.Add( "PostRender", NAME .. "_sweep", function()
                hook.Remove( "PostRender", NAME .. "_sweep" )
                local data = render.Capture( { format = "png", x = 0, y = 0, w = ScrW(), h = ScrH(), alpha = false } )
                if data then file.Write( "ssgi_sweep/" .. shot.name .. ".png", data ) end
                Next()
            end )
        end )
    end
    Next()
end, nil, "Photograph the current view under a range of AO/GI settings. Stand still while it runs." )

concommand.Add( "ssgi_ab", function()
    RunConsoleCommand( "pp_ssgi_debug", debugging:GetInt() == 6 and "0" or "6" )
end, nil, "Toggle the A/B split view." )
