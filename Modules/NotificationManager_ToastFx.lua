--[[
    Warband Nexus — toast FX tier + entrance accents (motion stays in NotificationManager slide-in).
    Every toast gets an entrance accent; intensity scales with tier (minimal < standard < celebration).
]]

local ADDON_NAME, ns = ...

local ToastFx = {}
ns.NotificationToastFx = ToastFx

-- "You earned/obtained something permanent" moments read as achievements: these get the full
-- celebration (radial sun burst + sheen sweep) even in the compact toast layout. Everything
-- else (currency, reputation, plan/vault progress, reminders, criteria) stays quiet.
local CELEBRATION_NOTIF_TYPES = {
    achievement = true,
    title = true,
    mount = true,
    pet = true,
    toy = true,
    illusion = true,
    tryCounter = true,
}

---@param notifType string|nil
---@return boolean
function ToastFx.IsCelebrationNotif(notifType)
    return type(notifType) == "string" and CELEBRATION_NOTIF_TYPES[notifType] == true
end

---@param config table ShowModalNotification config
---@return string tier minimal | celebration | standard
function ToastFx.InferTier(config)
    if not config then return "minimal" end
    if config.toastFxTier then return config.toastFxTier end
    if config.planReminderToast then return "minimal" end
    -- Earned/obtained collectibles + achievements celebrate even in the compact layout.
    if ToastFx.IsCelebrationNotif(config.notifType) then return "celebration" end
    if config.compact then return "minimal" end
    -- Full earned / loot panel: one soft sheen pass (no star burst).
    return "standard"
end

---Reserved; prior icon/border pulses removed (too noisy).
function ToastFx.PlayAccentEffects(_toastHost, _tier)
end

-- Entrance accents layered on top of the sheen / sun burst. One shot each per toast; the
-- layers, textures and animation groups are built once per host and replayed, because toast
-- hosts are pooled (NotificationManager_AlertStack) and a host keeps its children for life.
local WHITE_TEX = "Interface\\BUTTONS\\WHITE8X8"
local EDGE_CORE_PX = 2      -- bright rim, in physical pixels
local EDGE_SOFT_PX = 7      -- soft inner falloff band, in physical pixels
local EDGE_SOFT_ALPHA = 0.32

---Remember an animation group (and the FX layer it drives, if any) so a removed toast can stop it.
---@param toastHost Frame
---@param ag AnimationGroup
---@param layer Frame|nil hidden on stop; nil for groups on a layer the toast paint owns
function ToastFx.TrackHostFx(toastHost, ag, layer)
    if not toastHost or not ag then return end
    local list = toastHost._wnFx
    if not list then
        list = {}
        toastHost._wnFx = list
    end
    list[#list + 1] = { ag = ag, layer = layer }
end

---Stop every tracked animation on a removed toast and hide its FX layers.
---@param toastHost Frame
function ToastFx.StopHostFx(toastHost)
    local list = toastHost and toastHost._wnFx
    if not list then return end
    for i = 1, #list do
        local entry = list[i]
        entry.ag:Stop()
        if entry.layer then entry.layer:Hide() end
    end
end

local function CreateFxLayer(toastHost, w, h, frameLevel)
    local TF = ns.NotificationToastFactory
    if not (TF and TF.CreateToastLayer) then return nil end
    local layer = TF:CreateToastLayer(toastHost, w, h)
    layer:SetAllPoints(toastHost)
    layer:SetFrameLevel(frameLevel)
    layer:SetClipsChildren(true)
    layer:EnableMouse(false)
    if layer.SetIgnoreParentAlpha then layer:SetIgnoreParentAlpha(true) end
    return layer
end

---Reuse a host's FX layer before a replay: stop the previous run and show it again.
local function RewindFxLayer(fx, w, h, frameLevel)
    fx.ag:Stop()
    fx.layer:SetSize(w, h)
    fx.layer:SetFrameLevel(frameLevel)
    fx.layer:Show()
end

local function AddEdgeBand(layer, side)
    local t = layer:CreateTexture(nil, "ARTWORK")
    t:SetTexture(WHITE_TEX)
    t:SetBlendMode("ADD")
    if side == "TOP" or side == "BOTTOM" then
        t:SetPoint(side .. "LEFT", layer, side .. "LEFT", 0, 0)
        t:SetPoint(side .. "RIGHT", layer, side .. "RIGHT", 0, 0)
    else
        t:SetPoint("TOP" .. side, layer, "TOP" .. side, 0, 0)
        t:SetPoint("BOTTOM" .. side, layer, "BOTTOM" .. side, 0, 0)
    end
    return t
end

local function PaintEdgeBand(t, side, thickness, r, g, b, a)
    t:SetVertexColor(r, g, b, a)
    if side == "TOP" or side == "BOTTOM" then
        t:SetHeight(thickness)
    else
        t:SetWidth(thickness)
    end
end

local EDGE_SIDES = { "TOP", "BOTTOM", "LEFT", "RIGHT" }

---Accent-colored rim flare: the toast border lights up, holds briefly, then fades.
---@param toastHost Frame
---@param w number
---@param h number
---@param peak number 0..1 overall intensity
function ToastFx.PlayEdgeGlow(toastHost, w, h, peak)
    if not toastHost or not w or not h or not peak or peak <= 0 then return end
    local fx = toastHost._wnEdgeFx
    if fx then
        RewindFxLayer(fx, w, h, 5)
    else
        local layer = CreateFxLayer(toastHost, w, h, 5)
        if not layer then return end
        fx = { layer = layer, core = {}, soft = {} }
        for i = 1, #EDGE_SIDES do
            local side = EDGE_SIDES[i]
            fx.core[i] = AddEdgeBand(layer, side)
            fx.soft[i] = AddEdgeBand(layer, side)
        end
        local ag = layer:CreateAnimationGroup()
        ag:SetScript("OnFinished", function() layer:Hide() end)
        fx.ag = ag
        fx.fadeIn = ag:CreateAnimation("Alpha")
        fx.fadeIn:SetFromAlpha(0)
        fx.fadeIn:SetDuration(0.12)
        fx.fadeIn:SetSmoothing("OUT")
        fx.fadeOut = ag:CreateAnimation("Alpha")
        fx.fadeOut:SetToAlpha(0)
        fx.fadeOut:SetDuration(0.65)
        fx.fadeOut:SetStartDelay(0.22)
        fx.fadeOut:SetSmoothing("IN")
        toastHost._wnEdgeFx = fx
        ToastFx.TrackHostFx(toastHost, ag, layer)
    end
    local layer = fx.layer
    local accent = toastHost._toastFxAccent
    local r = (accent and accent[1]) or 1
    local g = (accent and accent[2]) or 0.82
    local b = (accent and accent[3]) or 0.3
    local px = (ns.GetPixelScale and ns.GetPixelScale(layer)) or 1
    for i = 1, #EDGE_SIDES do
        local side = EDGE_SIDES[i]
        PaintEdgeBand(fx.core[i], side, EDGE_CORE_PX * px, r, g, b, 1)
        PaintEdgeBand(fx.soft[i], side, EDGE_SOFT_PX * px, r, g, b, EDGE_SOFT_ALPHA)
    end
    layer:SetAlpha(0)
    fx.fadeIn:SetToAlpha(peak)
    fx.fadeOut:SetFromAlpha(peak)
    fx.ag:Play()
end

---White additive flash over the toast icon.
---@param toastHost Frame
---@param peak number 0..1
function ToastFx.PlayIconFlash(toastHost, peak)
    local icon = toastHost and toastHost._toastFxIcon
    if not icon or not peak or peak <= 0 or not icon.GetWidth then return end
    local iw, ih = icon:GetWidth() or 0, icon:GetHeight() or 0
    if iw < 1 or ih < 1 then return end
    local w, h = toastHost:GetWidth() or 0, toastHost:GetHeight() or 0
    if w < 1 or h < 1 then return end
    local fx = toastHost._wnFlashFx
    if fx then
        RewindFxLayer(fx, w, h, 6)
    else
        local layer = CreateFxLayer(toastHost, w, h, 6)
        if not layer then return end
        fx = { layer = layer }
        local flash = layer:CreateTexture(nil, "OVERLAY")
        flash:SetTexture(WHITE_TEX)
        flash:SetBlendMode("ADD")
        flash:SetVertexColor(1, 1, 1, 1)
        fx.flash = flash
        local ag = layer:CreateAnimationGroup()
        ag:SetScript("OnFinished", function() layer:Hide() end)
        fx.ag = ag
        fx.fadeIn = ag:CreateAnimation("Alpha")
        fx.fadeIn:SetFromAlpha(0)
        fx.fadeIn:SetDuration(0.06)
        fx.fadeIn:SetStartDelay(0.08)
        fx.fadeIn:SetSmoothing("OUT")
        fx.fadeOut = ag:CreateAnimation("Alpha")
        fx.fadeOut:SetToAlpha(0)
        fx.fadeOut:SetDuration(0.4)
        fx.fadeOut:SetStartDelay(0.14)
        fx.fadeOut:SetSmoothing("IN")
        toastHost._wnFlashFx = fx
        ToastFx.TrackHostFx(toastHost, ag, layer)
    end
    -- The icon differs per toast (texture or achievement shield), so re-anchor every play.
    fx.flash:ClearAllPoints()
    fx.flash:SetAllPoints(icon)
    fx.layer:SetAlpha(0)
    fx.fadeIn:SetToAlpha(peak)
    fx.fadeOut:SetFromAlpha(peak)
    fx.ag:Play()
end
