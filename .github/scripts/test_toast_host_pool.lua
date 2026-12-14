#!/usr/bin/env lua5.1
--[[
    Toast host pool (Modules/NotificationManager*.lua, real files under wow_stub + a frame mock).

    Regression: every toast built a new host tree (host, layers, FX layers, textures, font
    strings, animation groups) and RemoveAlert parked it in the recycle bin. WoW never frees a
    frame, so each loot / collectible / try-count toast leaked a whole tree. Hosts are now pooled
    per layout kind ("compact", "full") and repainted on reuse.

    Checks:
      * once the pool is warm, another round of the same toasts creates no frame, texture,
        font string or animation group;
      * a reused host carries nothing from its previous toast: no stale region left visible,
        no stale per-toast field, mouse/level/strata/alpha back to a new host's state, header
        line back under its text group;
      * a dismiss request still queued for a removed toast cannot close the toast that reuses
        its host;
      * past the cap a host is parked in the recycle bin as before.

    Run from the repo root:  luajit .github/scripts/test_toast_host_pool.lua
]]

local SCRIPT_DIR = ".github/scripts"
local ROOT = os.getenv("WN_ROOT") or "."

local W = dofile(SCRIPT_DIR .. "/wow_stub.lua")

-- ---------- frame mock: enough state to tell a fresh tree from a reused one ----------
local counts = { frames = 0, textures = 0, fontstrings = 0, animgroups = 0 }
local allFrames = {}
local Obj = {}
local function noop() end
local objMT = {
    __index = function(_, k)
        -- Methods resolve (unknown ones are no-ops); data fields stay nil like on a real frame.
        if type(k) == "string" and k:match("^[A-Z]") then return Obj[k] or noop end
        return nil
    end,
}

local function newObj(kind, parent)
    local o = setmetatable({
        _kind = kind, _shown = true, _alpha = 1, _w = 0, _h = 0, _points = {},
        _scripts = {}, _children = {}, _level = 0, _mouse = false,
    }, objMT)
    if parent then
        o._parent = parent
        parent._children[#parent._children + 1] = o
    end
    return o
end

function Obj:GetObjectType() return self._kind end
function Obj:IsObjectType(t) return self._kind == t end
function Obj:Show() self._shown = true end
function Obj:Hide() self._shown = false end
function Obj:IsShown() return self._shown end
function Obj:IsVisible()
    local o = self
    while o do
        if not o._shown then return false end
        o = o._parent
    end
    return true
end
function Obj:SetAlpha(a) self._alpha = a end
function Obj:GetAlpha() return self._alpha end
function Obj:SetScript(name, fn) self._scripts[name] = fn end
function Obj:GetScript(name) return self._scripts[name] end
function Obj:SetParent(p) self._parent = p end
function Obj:GetParent() return self._parent end
function Obj:SetSize(w, h) self._w, self._h = w or 0, h or 0 end
function Obj:SetWidth(w) self._w = w or 0 end
function Obj:SetHeight(h) self._h = h or 0 end
function Obj:GetWidth() return self._w end
function Obj:GetHeight() return self._h end
function Obj:SetFrameLevel(l) self._level = l end
function Obj:GetFrameLevel() return self._level end
function Obj:SetFrameStrata(s) self._strata = s end
function Obj:GetFrameStrata() return self._strata end
function Obj:EnableMouse(on) self._mouse = on and true or false end
function Obj:IsMouseEnabled() return self._mouse end
function Obj:SetScale(s) self._scale = s end
function Obj:ClearAllPoints() self._points = {} end
function Obj:SetPoint(point) self._points[point] = true end
function Obj:SetAllPoints() self._points = { ALL = true } end
function Obj:GetNumPoints()
    local n = 0
    for _ in pairs(self._points) do n = n + 1 end
    return n
end
function Obj:SetText(t) self._text = t end
function Obj:GetText() return self._text end
function Obj:GetStringHeight() return (self._text and self._text ~= "") and 12 or 0 end
function Obj:SetAtlas(a) self._atlas = a; self._texture = nil end
function Obj:SetTexture(t) self._texture = t; self._atlas = nil end
function Obj:CreateTexture()
    counts.textures = counts.textures + 1
    return newObj("Texture", self)
end
function Obj:CreateFontString()
    counts.fontstrings = counts.fontstrings + 1
    return newObj("FontString", self)
end
function Obj:CreateAnimationGroup()
    counts.animgroups = counts.animgroups + 1
    local ag = newObj("AnimationGroup", nil)
    ag._playing = false
    return ag
end
function Obj:CreateAnimation(kind) return newObj(kind, nil) end
function Obj:Play() self._playing = true end
function Obj:Stop() self._playing = false end
function Obj:IsPlaying() return self._playing end

_G.CreateFrame = function(_, _, parent)
    counts.frames = counts.frames + 1
    local f = newObj("Frame", parent)
    allFrames[#allFrames + 1] = f
    return f
end
_G.UIParent = newObj("Frame", nil)
UIParent._w, UIParent._h = 1920, 1080
_G.issecretvalue = function() return false end
_G.LibStub = function() return nil end
_G.GetLocale = function() return "enUS" end
_G.GetAchievementInfo = function() return 6, "Ach", 10 end
_G.SOUNDKIT = {}
_G.Mixin = function(o) return o end

local ns = {}
local WN = {}
ns.WarbandNexus = WN
WN.db = { profile = { notifications = {} }, global = {}, char = {} }
for _, m in ipairs({ "RegisterMessage", "UnregisterMessage", "RegisterEvent", "UnregisterEvent",
                     "SendMessage", "Print", "Debug", "ScheduleTimer", "CancelTimer" }) do
    WN[m] = function() end
end

local recycleBin = CreateFrame("Frame", "WarbandNexusRecycleBin", UIParent)
recycleBin:Hide()
counts.frames = 0
ns.UI_RecycleBin = recycleBin
ns.UI = { Factory = {} }
function ns.UI.Factory:CreateContainer(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(width or 100, height or 100)
    return f
end
ns.FontManager = {
    CreateFontString = function(_, parent, category, layer)
        local fs = parent:CreateFontString(nil, layer)
        fs._fontCategory = category
        return fs
    end,
    GetFontFace = function() return "font" end,
    GetFontSize = function() return 12 end,
    GetAAFlags = function() return "" end,
    ApplyReadableEdge = function() end,
}
ns.Utilities = { IsAtlasName = function(_, v) return type(v) == "string" and not v:find("\\", 1, true) end }
ns.UI_IsAddonMediaTexture = function() return false end
ns.UI_SetIcon = function() return true end
ns.UI_GetIconFile = function() return nil end
ns.UI_GetBorderThickness = function() return 1 end
ns.GetPixelScale = function() return 1 end
ns.UI_SetTextColorRole = function() end
ns.NotificationPresentation = {}
ns.NotificationChangelog = {}
ns.CHANGELOG = {}
ns.CollectionNotify = {}
ns.DebugPrint = function() end

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk, err = loadstring(src, "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

LoadFile("Locales/enUS.lua")
ns.L = ns.LOCALES and ns.LOCALES.enUS
LoadFile("Modules/Constants.lua")
LoadFile("Modules/UI/NotificationToastFactory.lua")
LoadFile("Modules/NotificationManager_ToastFx.lua")
LoadFile("Modules/NotificationManager_ToastChrome.lua")
LoadFile("Modules/NotificationManager_AlertStack.lua")
LoadFile("Modules/NotificationManager.lua")

local AS = ns.NotificationAlertStack

local failures = 0
local function check(cond, msg)
    if cond then
        print("  ok   " .. msg)
    else
        failures = failures + 1
        print("  FAIL " .. msg)
    end
end

-- Fake clock + OnUpdate driver: timers due in each 50 ms step run, then every shown frame's
-- OnUpdate gets the step (fade-in, slide, fade-out all run through OnUpdate).
local function tick(seconds)
    local steps = math.floor(seconds / 0.05 + 0.5)
    for _ = 1, steps do
        W.Advance(0.05)
        for i = 1, #allFrames do
            local f = allFrames[i]
            local fn = f._shown and f._scripts.OnUpdate
            if fn then fn(f, 0.05) end
        end
    end
end

local function snapshot()
    return { frames = counts.frames, textures = counts.textures,
             fontstrings = counts.fontstrings, animgroups = counts.animgroups }
end

local function show(config)
    local before = #WN.activeAlerts
    WN:ShowModalNotification(config)
    return WN.activeAlerts[before + 1]
end

local function compactItem(name)
    return { compact = true, notifType = "mount", itemName = name or "Swift Horse", action = "Obtained",
             icon = 132261, playSound = false, autoDismiss = 2 }
end
local function compactAchievement()
    return { compact = true, notifType = "achievement", itemName = "Ach", achievementID = 6,
             achievementPoints = 10, playSound = false, autoDismiss = 2 }
end
local function compactTry()
    return { compact = true, notifType = "tryCounter", itemName = "Mount", tryCount = 42,
             playSound = false, autoDismiss = 2 }
end
local function compactVault()
    return { compact = true, emphasizeAction = true, itemName = "Vault", action = "Unclaimed rewards",
             playSound = false, autoDismiss = 2 }
end
local function fullWithCategory()
    return { itemName = "Full One", category = "Renown", action = "Reached", icon = 236381,
             openTarget = "journal", playSound = false, autoDismiss = 2 }
end
local function fullPlain()
    return { itemName = "Full Two", playSound = false, autoDismiss = 2 }
end

local function round()
    show(compactItem()); tick(0.3)
    show(compactAchievement()); tick(0.3)
    show(compactTry()); tick(0.3)
    show(compactVault()); tick(0.3)
    show(fullWithCategory()); tick(0.3)
    show(fullPlain())
    tick(12)
end

local function visibleRegions(host)
    local n = 0
    local function walk(o)
        for i = 1, #o._children do
            local c = o._children[i]
            if c:IsVisible() and (c._kind == "Texture" or c._kind == "FontString") then n = n + 1 end
            walk(c)
        end
    end
    walk(host)
    return n
end

local function shownFontTexts(host)
    local texts = {}
    local function walk(o)
        for i = 1, #o._children do
            local c = o._children[i]
            if c._kind == "FontString" and c._shown then texts[#texts + 1] = c._text or "" end
            walk(c)
        end
    end
    walk(host)
    return texts
end

print("pool warms up, then no new objects per toast")
-- A host builds each optional part (sun burst, shield, try-count line, ...) the first time one
-- of its toasts needs it, so warm-up takes until every host has shown every variant: two
-- rounds here, since the free list hands hosts out in a different order the second time.
round()
check(#WN.activeAlerts == 0, "every toast of the first round dismissed (" .. #WN.activeAlerts .. " left)")
round()
local warm = snapshot()
for _ = 1, 3 do round() end
check(#WN.activeAlerts == 0, "every toast of three more rounds dismissed")
local after = snapshot()
for _, k in ipairs({ "frames", "textures", "fontstrings", "animgroups" }) do
    check(after[k] == warm[k], ("18 more toasts created no %s (%d -> %d)"):format(k, warm[k], after[k]))
end
check(#W.errors == 0, "no timer errors (" .. tostring(W.errors[1]) .. ")")

print("a reused host starts from a new host's state")
-- Achievement shield (+ points) on one toast, then a plain item toast on the same compact host.
local achHost = show(compactAchievement())
tick(4)
local itemHost = show(compactItem("Second"))
check(itemHost == achHost, "compact host reused (LIFO)")
local texts = shownFontTexts(itemHost)
local sawPoints = false
for i = 1, #texts do if texts[i] == "10" then sawPoints = true end end
check(not sawPoints, "achievement points string hidden on the item toast")
check(itemHost._toastFxIcon and itemHost._toastFxIcon._shown and itemHost._toastFxIcon._texture == 132261,
    "item icon texture shown with the new icon")
check(itemHost.achievementID == nil and itemHost.openTarget == nil, "no achievementID/openTarget left from the earlier toast")
check(itemHost._removed ~= true and itemHost.isClosing ~= true, "not marked removed/closing")
check(itemHost:IsMouseEnabled(), "mouse enabled again (BeginDismissToast disabled it)")
check(itemHost:GetFrameStrata() == "HIGH" and itemHost:GetFrameLevel() >= 1000, "strata HIGH, level back at the toast band")
check(itemHost:GetScript("OnEnter") == nil, "no hover script on a compact toast")
tick(4)

-- Try-count detail line, then a vault toast (single centered line) on the same host.
local tryHost = show(compactTry())
local tryShown = #shownFontTexts(tryHost)
tick(4)
local vaultHost = show(compactVault())
check(vaultHost == tryHost, "compact host reused again")
local vaultTexts = shownFontTexts(vaultHost)
check(#vaultTexts == 2, ("vault toast shows title + action only (%d shown, try toast had %d)"):format(#vaultTexts, tryShown))
tick(4)

-- Full toast with category, then one without: the category line must not linger.
local fullA = show(fullWithCategory())
local fullAVisible = visibleRegions(fullA)
tick(4)
local fullB = show(fullPlain())
check(fullB == fullA, "full host reused")
check(visibleRegions(fullB) == fullAVisible - 2,
    ("plain full toast drops category + subtitle (%d visible, was %d)"):format(visibleRegions(fullB), fullAVisible))
check(fullB.openTarget == nil, "openTarget cleared on the full host")
check(fullB:GetAlpha() < 1, "full toast fades in from alpha 0 again")
tick(4)

print("a stale queued dismiss cannot close the toast that reuses the host")
W.Reset()
-- D stays up, so each removal collapses the stack on timers and the dismiss queue is read
-- after C has already taken A's host.
local dCfg = compactItem("D"); dCfg.autoDismiss = 30
local d = show(dCfg); tick(0.4)
local a = show(compactItem("A")); tick(0.4)
local b = show(compactItem("B")); tick(0.4)
b:GetScript("OnMouseDown")(b, "RightButton")      -- B starts fading
tick(0.1)
a:GetScript("OnMouseDown")(a, "RightButton")      -- B closing: A queued for dismissal
tick(0.5)                                          -- B removed; A still queued
check(b._removed == true and not a.isClosing, "B removed, A waiting in the dismiss queue")
AS.RequestDismissToast(a)                          -- direct dismiss while A is still queued
tick(0.5)
check(a._removed == true, "A removed")
local c = show(compactItem("C"))
check(c == a, "C reuses A's host")
tick(1.2)
check(c.isClosing ~= true and c._removed ~= true, "C is not closed by A's stale dismiss request")
AS.RequestDismissToast(d)
tick(6)
check(#WN.activeAlerts == 0, "stack empty again")

print("past the cap a host is parked in the recycle bin")
check(AS.AcquireToastHost and AS.ReleaseToastHost, "pool API exported on ns.NotificationAlertStack")
if AS.AcquireToastHost and AS.ReleaseToastHost then
    local hosts = {}
    for i = 1, 10 do hosts[i] = AS.AcquireToastHost("compact", 100, 40) end
    local parked = 0
    for i = 1, 10 do
        hosts[i]:Hide()
        if not AS.ReleaseToastHost(hosts[i]) then
            hosts[i]:SetParent(recycleBin)
            parked = parked + 1
        end
    end
    check(parked == 2, "8 hosts pooled, 2 parked (" .. parked .. " parked)")
end
check(#W.errors == 0, "no timer errors (" .. tostring(W.errors[1]) .. ")")

print(string.format("\nFailures: %d", failures))
if failures > 0 then
    error("Toast host pool suite failed with " .. failures .. " failure(s).")
end
print("Toast host pool suite: ALL TESTS PASSED.")
