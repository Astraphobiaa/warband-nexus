#!/usr/bin/env lua
--[[
    Regression test: the expanded PvE detail (M+ / keystone / crest cards + Great Vault grid) and the
    Profession Info window re-bind their frames and regions instead of rebuilding them.

    1. PvEUI_PopulateExpandedCharacterDetail parked every card, icon and FontString of the expanded
       detail in the recycle bin and built new ones on each full paint and width change, and
       PaintPvEVaultGridOnCard did the same for the 3 vault rows / 9 slot Buttons and their texts,
       arrows, highlights and tooltip scripts. Frames are never freed in WoW, so each paint leaked.
       Both now draw from ordered per-role pools (ns.PvEUI.Detail*): a repaint must create nothing
       and must paint exactly what a fresh build of the same data paints (texts, anchors, colours,
       desaturation, mouse flags, scripts and tooltip contents), including after slot states change.
    2. ProfessionInfoWindow PopulateContent created every FontString / texture on the scroll child
       and parked the previous ones on each ShowProfessionInfo, resize end and data message. It now
       re-binds per-role region pools; a re-populate creates nothing and equals a fresh window.

    Loads the shipped Modules/UI/PvEUI_VaultGrid.lua, PvEUI.lua and ProfessionInfoWindow.lua with fake
    widgets that count every CreateFrame / CreateTexture / CreateFontString.
]]

local passed, failed = 0, 0
local function assert_eq(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        local a, e = tostring(actual), tostring(expected)
        if #a > 200 or #e > 200 then
            local at = 1
            while at <= #a and a:sub(at, at) == e:sub(at, at) do at = at + 1 end
            a, e = "..." .. a:sub(math.max(1, at - 80), at + 80), "..." .. e:sub(math.max(1, at - 80), at + 80)
        end
        print(string.format("  FAIL %s: expected %s, got %s", msg, e, a))
    end
end

local ROOT = os.getenv("WN_ROOT") or "."

-- ---------- fake widgets ----------
local counts = { frames = 0, textures = 0, fontstrings = 0 }
local function Created() return counts.frames + counts.textures + counts.fontstrings end
local Obj = {}
local ObjMT = { __index = function(_, k)
    local v = Obj[k]
    if v ~= nil then return v end
    if type(k) == "string" and k:match("^[A-Z]") then return function() end end
    return nil
end }
local function NewObj(kind, parent, extra)
    local o = setmetatable({ _kind = kind, _children = {}, _regions = {}, _shown = true, _scripts = {},
        _points = {}, _h = 0, _w = 0, _alpha = 1, _mouse = false, _wheel = false, _desat = false }, ObjMT)
    if extra then for k, v in pairs(extra) do o[k] = v end end
    if kind == "frame" or kind == "button" then
        counts.frames = counts.frames + 1
        if parent then o:SetParent(parent) end
    else
        if kind == "texture" then counts.textures = counts.textures + 1 else counts.fontstrings = counts.fontstrings + 1 end
        o._parent = parent
        if parent then parent._regions[#parent._regions + 1] = o end
    end
    return o
end
function Obj:SetParent(p)
    local old = self._parent
    if old then
        local list = (self._kind == "frame" or self._kind == "button") and old._children or old._regions
        for i = #list, 1, -1 do if list[i] == self then table.remove(list, i) end end
    end
    self._parent = p
    if p then
        local list = (self._kind == "frame" or self._kind == "button") and p._children or p._regions
        list[#list + 1] = self
    end
end
function Obj:GetParent() return self._parent end
function Obj:GetChildren() return unpack(self._children) end
function Obj:GetRegions() return unpack(self._regions) end
function Obj:Show() self._shown = true end
function Obj:Hide() self._shown = false end
function Obj:IsShown() return self._shown end
function Obj:SetHeight(h) self._h = h end
function Obj:GetHeight() return self._h end
function Obj:SetWidth(w) self._w = w end
function Obj:GetWidth() return self._w end
function Obj:SetSize(w, h) self._w, self._h = w, h end
function Obj:SetScript(name, fn) self._scripts[name] = fn end
function Obj:GetScript(name) return self._scripts[name] end
function Obj:GetFrameLevel() return 1 end
function Obj:ClearAllPoints() self._points = {} end
function Obj:SetAllPoints() self:SetPoint("ALL") end
function Obj:SetPoint(a, b, c, d, e)
    local parts = {}
    for _, v in ipairs({ a, b, c, d, e }) do
        if type(v) == "table" then parts[#parts + 1] = "<" .. tostring(v._kind) .. ">" else parts[#parts + 1] = tostring(v) end
    end
    local entry = table.concat(parts, ",")
    for i = 1, #self._points do
        if self._points[i]:match("^[^,]+") == a then self._points[i] = entry; return end
    end
    self._points[#self._points + 1] = entry
end
function Obj:SetText(t) self._text = t end
function Obj:GetText() return self._text end
function Obj:SetTexture(t) self._tex = tostring(t) end
function Obj:SetTexCoord(...) self._coord = table.concat({ ... }, ",") end
function Obj:SetColorTexture(r, g, b, a) self._color = string.format("%.3f,%.3f,%.3f,%.3f", r, g, b, a or 1) end
function Obj:SetVertexColor(r, g, b, a) self._vertex = string.format("%.3f,%.3f,%.3f,%.3f", r, g, b, a or 1) end
function Obj:SetDesaturated(d) self._desat = d and true or false end
function Obj:SetAlpha(a) self._alpha = a end
function Obj:EnableMouse(b) self._mouse = b and true or false end
function Obj:IsMouseEnabled() return self._mouse end
function Obj:EnableMouseWheel(b) self._wheel = b and true or false end
function Obj:IsMouseWheelEnabled() return self._wheel end
function Obj:SetWordWrap(b) self._wrap = b end
function Obj:SetMaxLines(n) self._maxLines = n end
function Obj:SetJustifyH(j) self._justify = j end
function Obj:SetHighlightTexture(t) self._hlTex = t end
function Obj:SetBlendMode(m) self._blend = m end
function Obj:GetLeft() return nil end
function Obj:GetRight() return nil end
function Obj:CreateTexture(_, layer, _, sub)
    return NewObj("texture", self, { _layer = tostring(layer) .. ":" .. tostring(sub) })
end
local function NewFontString(parent, category)
    return NewObj("fontstring", parent, { _layer = "font:" .. tostring(category) })
end
_G.CreateFrame = function(kind, _, parent)
    local isButton = kind == "Button"
    local f = NewObj(isButton and "button" or "frame", parent)
    f._mouse = isButton   -- WoW Buttons come mouse-enabled; plain frames do not
    return f
end
_G.InCombatLockdown = function() return false end
_G.issecretvalue = function() return false end
_G.time = os.time
_G.RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } }
_G.UIParent = NewObj("frame", nil)

-- Tooltip capture: invoking OnEnter serialises what the tooltip would show.
local lastTooltip
local function TooltipSig(o)
    lastTooltip = nil
    o._scripts.OnEnter(o)
    local t = lastTooltip
    if not t then return "tip:none" end
    local parts = { tostring(t.title), tostring(t.icon), tostring(t.type), tostring(t.currencyID), tostring(t.description) }
    for i = 1, #(t.lines or {}) do parts[#parts + 1] = tostring(t.lines[i].text) end
    return "tip:" .. table.concat(parts, "~")
end

-- Effective-visibility signature of a widget tree (order-insensitive among siblings).
local function Sig(o)
    if not o._shown then return nil end
    local own = { o._kind, tostring(o._layer), tostring(o._text), tostring(o._tex), tostring(o._coord), tostring(o._color),
        tostring(o._vertex), tostring(o._desat), tostring(o._alpha), tostring(o._atlas), tostring(o._visual),
        table.concat(o._points, ";"), tostring(o._w), tostring(o._h), tostring(o._wrap), tostring(o._maxLines),
        tostring(o._justify), tostring(o._blend), tostring(o._mouse), tostring(o._wheel), tostring(o._binding),
        o._scripts.OnClick and "click" or "-", o._scripts.OnMouseDown and "down" or "-",
        o._scripts.OnMouseWheel and "wheel" or "-", o._scripts.OnLeave and "leave" or "-",
        o._scripts.OnEnter and TooltipSig(o) or "-" }
    local parts = {}
    for i = 1, #o._regions do local s = Sig(o._regions[i]); if s then parts[#parts + 1] = s end end
    for i = 1, #o._children do local s = Sig(o._children[i]); if s then parts[#parts + 1] = s end end
    table.sort(parts)
    return "{" .. table.concat(own, "|") .. "[" .. table.concat(parts, "") .. "]}"
end

-- ---------- ns ----------
local ns = {}
local WN = { db = { global = { characters = {} }, profile = {} } }
local messages = {}
WN.RegisterMessage = function(_, ev, fn) messages[ev] = fn end
ns.WarbandNexus = WN
ns.L = {}
ns.Constants = { EVENTS = setmetatable({}, { __index = function(_, k) return "WN_" .. k end }) }
ns.UI_HEX = setmetatable({}, { __index = function(_, k) return "|c" .. tostring(k) .. "|" end })
ns.UI_COLORS = { accent = { 0.5, 0.4, 0.9 }, accentDark = { 0.2, 0.1, 0.3 }, border = { 0.2, 0.2, 0.24, 0.6 },
    gold = { 1, 0.82, 0 }, bg = { 0.05, 0.05, 0.05, 1 }, bgCard = { 0.1, 0.1, 0.1, 1 } }
ns.UI_RecycleBin = NewObj("frame", nil)
ns.UI_GetIconMarkup = function(k) return "<" .. tostring(k) .. ">" end
ns.UI_GetIconFile = function(k) return "media/" .. tostring(k) end
ns.UI_ShowTooltip = function(_, data) lastTooltip = data end
ns.UI_HideTooltip = function() end
ns.UI_ForwardMouseWheelToScrollAncestor = function() end
ns.UI_ShouldUseBlizzardChrome = function() return false end
ns.UI_IsLightMode = function() return false end
ns.UI_SetRuleThickness = function(t, _, px) t:SetHeight(px) end
ns.UI_SetIcon = function(tex, key) tex._atlas = "icon:" .. tostring(key); return true end
ns.UI_SetTextColorRole = function(fs, role) fs._colorRole = role end
ns.UI_FormatNumber = function(n) return tostring(n) end
ns.UI_GetThemedGreyHex = function(hex) return hex end
ns.UI_ApplyVisuals = function(frame, bg, border)
    local function c(t) return t and string.format("%.2f,%.2f,%.2f,%.2f", t[1], t[2], t[3], t[4] or 1) or "-" end
    frame._visual = c(bg) .. "/" .. c(border)
end
ns.UI_BindSeasonProgressAmount = function(fs, entry)
    fs._binding = entry and (tostring(entry.quantity) .. "/" .. tostring(entry.maxQuantity)) or "nil"
    fs:SetText("amt:" .. fs._binding)
end
ns.UI_UnbindSeasonProgressAmount = function(fs) fs._binding = nil end
ns.FontManager = { CreateFontString = function(_, parent, category) return NewFontString(parent, category) end,
    GetFontRole = function(_, r) return r end }
ns.UI = { Factory = {
    CreateContainer = function(_, parent, w, h) local f = NewObj("frame", parent); f:SetSize(w or 100, h or 100); return f end,
} }
-- Mirrors SharedWidgets CreateCard / CreateIcon: hidden until the caller shows them.
ns.UI_CreateCard = function(parent, height)
    local f = NewObj("frame", parent); f:Hide(); f:SetHeight(height or 100); ns.UI_ApplyVisuals(f, ns.UI_COLORS.bgCard, { 1, 1, 1, 0.7 })
    return f
end
local function ApplyIconTexture(tex, texture)
    if not texture then return end
    tex:SetTexture(texture)
    tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
end
ns.UI_CreateIcon = function(parent, texture, size)
    local f = NewObj("frame", parent); f:Hide(); f:SetSize(size or 32, size or 32)
    ns.UI_ApplyVisuals(f, { 0.05, 0.05, 0.07, 0.95 }, { 0.5, 0.4, 0.9, 0.6 })
    for _, edge in ipairs({ "BorderTop", "BorderBottom", "BorderLeft", "BorderRight" }) do
        f[edge] = f:CreateTexture(nil, "BORDER")
        f[edge]:SetVertexColor(0.5, 0.4, 0.9, 0.6)
    end
    local tex = f:CreateTexture(nil, "ARTWORK")
    tex:SetPoint("TOPLEFT", 2, -2); tex:SetPoint("BOTTOMRIGHT", -2, 2)
    ApplyIconTexture(tex, texture)
    tex:SetVertexColor(1, 1, 1, 1)
    f.texture = tex
    return f
end
ns.UI_RetextureIcon = function(icon, texture) if icon and icon.texture then ApplyIconTexture(icon.texture, texture) end end

-- PvEUI.lua reads many shared helpers at load; anything not stubbed above resolves to an inert value.
local Inert
Inert = setmetatable({}, { __index = function() return Inert end, __call = function() return nil end })
setmetatable(ns, { __index = function(_, k)
    if type(k) == "string" and (k:match("^UI_") or k:match("^PvE") or k == "Utilities" or k == "ColumnOrder") then return nil end
    return nil
end })

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    local chunk, err = loadstring((src:gsub("^\239\187\191", "")), "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end
LoadFile("Modules/UI/PvEUI_VaultGrid.lua")
LoadFile("Modules/UI/PvEUI.lua")
LoadFile("Modules/UI/ProfessionInfoWindow.lua")
-- The window reads its values through the Professions tab readers.
ns.ProfessionsUI = {
    IsMidnightSkillLineID = function(id) return id == 2906 end,
    GetSkillLineIDForFilter = function() return 2906 end,
}
LoadFile("Modules/UI/ProfessionsUI_Readers.lua")
LoadFile("Modules/UI/ProfessionsUI_Tooltips.lua")

-- ---------- PvE data ----------
_G.Enum = { WeeklyRewardChestThresholdType = { Raid = 3, Activities = 1, RankedPvP = 2, World = 6 } }
_G.C_ChallengeMode = { GetMapUIInfo = function(mapID) return "Map" .. mapID, nil, 1800, 5000 + mapID end }
local crests = {}
WN.GetCurrencyData = function(_, id) return crests[id] end
local affixes = {}
WN.GetPvEData = function() return { currentAffixes = affixes } end
ns.Constants.DAWNCREST_UI = { COLUMN_IDS = { 3383, 3341, 3343 } }

local function Act(t, index, threshold, progress, extra)
    local a = { type = t, index = index, threshold = threshold, progress = progress, level = 0 }
    for k, v in pairs(extra or {}) do a[k] = v end
    return a
end
-- Shape A: complete / in-progress / empty slots, arrows and item levels, 3 dungeons (2 done).
local function PveA()
    return {
        mythicPlus = { overallScore = 2100, dungeons = {
            { name = "D1", texture = 101, bestLevel = 12, score = 260 },
            { name = "D2", texture = 102, bestLevel = 0, score = 0 },
            { name = "D3", texture = 103, bestLevel = 8, score = 190 },
        } },
        vaultActivities = {
            raids = { Act(3, 1, 2, 3, { level = 15, rewardItemLevel = 610 }), Act(3, 2, 4, 3), Act(3, 3, 6, 0) },
            mythicPlus = { Act(1, 1, 1, 4, { level = 10, rewardItemLevel = 620 }), Act(1, 2, 4, 4, { level = 10 }), Act(1, 3, 8, 4) },
            world = { Act(6, 1, 3, 3, { level = 8, rewardItemLevel = 600 }), Act(6, 2, 0, 0), Act(6, 3, 3, 1) },
        },
    }
end
-- Shape B: every state flipped, fewer dungeons (none done), no reward item levels.
local function PveB()
    return {
        mythicPlus = { overallScore = 400, dungeons = {
            { name = "D9", texture = 109, bestLevel = 0, score = 0 },
            { name = "D8", bestLevel = 0, score = 0 },
        } },
        vaultActivities = {
            raids = { Act(3, 1, 2, 0), Act(3, 2, 4, 4, { level = 16 }), Act(3, 3, 6, 6, { level = 16, rewardItemLevel = 630 }) },
            mythicPlus = { Act(1, 1, 1, 0), Act(1, 2, 4, 1), Act(1, 3, 8, 8, { level = 12, rewardItemLevel = 640 }) },
            world = { Act(6, 1, 3, 0), Act(6, 2, 3, 3, { level = 8 }), Act(6, 3, 3, 3, { level = 8 }) },
        },
    }
end

local function NewHost(width)
    local host = NewObj("frame", nil)
    host:SetWidth(width)
    return host
end
local function Populate(host, pve, pveData, isCurrent, width)
    host:SetWidth(width)
    if pve == "none" then pve = { mythicPlus = { overallScore = 0, dungeons = {} } } end
    ns.PvEUI_PopulateExpandedCharacterDetail(WN, nil, host, "pve-char-k1", "k1", pve, pveData, isCurrent)
    _G.C_Timer = nil   -- deferred grid paints inline (finishDeferredVaultGrid runs synchronously)
end
_G.C_Timer = nil
local function KeyData(level) return level and { keystone = { level = level, mapID = 7 } } or {} end

-- ---------- Phase 1: vault grid on its own ----------
print("Phase 1: PaintPvEVaultGridOnCard re-binds rows and slots")
local function GridOpt(pve, isCurrent, width)
    local byType = { Raid = pve.vaultActivities.raids, ["M+"] = pve.vaultActivities.mythicPlus, World = pve.vaultActivities.world }
    return { baseCardWidth = width, baseCardHeight = 200, vaultByType = byType, pve = pve,
        vaultActivitiesData = pve.vaultActivities, isCurrentChar = isCurrent }
end
local card = NewObj("frame", nil)
WN:PaintPvEVaultGridOnCard(card, GridOpt(PveA(), true, 400))
local c0 = Created()
WN:PaintPvEVaultGridOnCard(card, GridOpt(PveA(), true, 400))
assert_eq(Created() - c0, 0, "unchanged grid repaint creates nothing")
local fresh = NewObj("frame", nil)
WN:PaintPvEVaultGridOnCard(fresh, GridOpt(PveA(), true, 400))
assert_eq(Sig(card), Sig(fresh), "grid repaint equals a fresh grid (texts, arrows, tooltips)")

WN:PaintPvEVaultGridOnCard(card, GridOpt(PveB(), true, 460))
local freshB = NewObj("frame", nil)
WN:PaintPvEVaultGridOnCard(freshB, GridOpt(PveB(), true, 460))
assert_eq(Sig(card), Sig(freshB), "slot states flipped + wider card: re-bound grid equals a fresh grid")
c0 = Created()
WN:PaintPvEVaultGridOnCard(card, GridOpt(PveA(), true, 400))
assert_eq(Created() - c0, 0, "flipping back creates nothing")
assert_eq(Sig(card), Sig(fresh), "flipping back equals the fresh shape-A grid")
local bin = ns.UI_RecycleBin
local binBefore = #bin._children
WN:PaintPvEVaultGridOnCard(card, GridOpt(PveA(), false, 400))
local freshOff = NewObj("frame", nil)
WN:PaintPvEVaultGridOnCard(freshOff, GridOpt(PveA(), false, 400))
assert_eq(Sig(card), Sig(freshOff), "slot interaction off (layout key change) equals a fresh non-interactive grid")
assert_eq(#bin._children - binBefore, 3, "layout key change retires the 3 old rows once")

-- ---------- Phase 2: whole expanded detail ----------
print("Phase 2: expanded PvE detail re-binds cards, icons and texts")
crests = { [3383] = { icon = 11, quantity = 5, maxQuantity = 90, name = "C1" }, [3341] = { icon = 12, quantity = 90, maxQuantity = 90, name = "C2" } }
affixes = { { name = "A1", description = "d1", icon = 201 }, { name = "A2", description = "d2", icon = 202 }, { name = "A3", icon = nil } }
local host = NewHost(900)
Populate(host, PveA(), KeyData(12), true, 900)
local h0 = Created()
host._wnPopulateKey = nil   -- what BodyPaint does on a full paint (data / columns / roster changed)
Populate(host, PveA(), KeyData(12), true, 900)
assert_eq(Created() - h0, 0, "full repaint of the same data creates nothing")
local freshHost = NewHost(900)
Populate(freshHost, PveA(), KeyData(12), true, 900)
assert_eq(Sig(host), Sig(freshHost), "full repaint equals a fresh detail")

h0 = Created()
Populate(host, PveA(), KeyData(12), true, 980)   -- width change >= 4 px
assert_eq(Created() - h0, 0, "width change creates nothing")
local freshWide = NewHost(980)
Populate(freshWide, PveA(), KeyData(12), true, 980)
assert_eq(Sig(host), Sig(freshWide), "width change re-lays out like a fresh detail")

crests = { [3383] = { icon = 21, quantity = 1, maxQuantity = 0, name = "C1b" } }
affixes = {}
host._wnPopulateKey = nil
Populate(host, PveB(), KeyData(nil), true, 900)
local freshB2 = NewHost(900)
Populate(freshB2, PveB(), KeyData(nil), true, 900)
assert_eq(Sig(host), Sig(freshB2), "no key, no affixes, undone dungeons, flipped vault: equals a fresh detail")

host._wnPopulateKey = nil
h0 = Created()
Populate(host, "none", KeyData(nil), true, 900)
local freshNone = NewHost(900)
Populate(freshNone, "none", KeyData(nil), true, 900)
assert_eq(Sig(host), Sig(freshNone), "no M+ / no vault data: stale grid rows and icons hidden, equals a fresh detail")

host._wnPopulateKey = nil
crests = { [3383] = { icon = 11, quantity = 5, maxQuantity = 90, name = "C1" }, [3341] = { icon = 12, quantity = 90, maxQuantity = 90, name = "C2" } }
affixes = { { name = "A1", description = "d1", icon = 201 }, { name = "A2", description = "d2", icon = 202 }, { name = "A3", icon = nil } }
h0 = Created()
Populate(host, PveA(), KeyData(12), true, 900)
assert_eq(Created() - h0, 0, "back to the first shape creates nothing")
assert_eq(Sig(host), Sig(freshHost), "back to the first shape equals the first fresh detail")

local lightMode = true
ns.UI_IsLightMode = function() return lightMode end
host._wnPopulateKey = nil
Populate(host, PveA(), KeyData(12), true, 900)
assert_eq(host._wnDetailChromeKey, "modern-light", "theme change rebuilds the chrome-baked surface once")
h0 = Created()
host._wnPopulateKey = nil
Populate(host, PveA(), KeyData(12), true, 900)
assert_eq(Created() - h0, 0, "after the theme rebuild a repaint creates nothing again")

-- ---------- Phase 3: Profession Info window ----------
print("Phase 3: Profession Info PopulateContent re-binds its region pools")
_G.CreateFrame = function(kind, _, parent)
    local f = NewObj(kind == "Button" and "button" or "frame", parent)
    f._mouse = kind == "Button"
    return f
end
ns.UI.Factory.CreateScrollFrame = function(_, parent)
    local sf = NewObj("frame", parent); sf:SetWidth(400)
    sf.SetScrollChild = function(self, c) self._scrollChild = c; c:SetParent(self) end
    return sf
end
ns.UI.Factory.UpdateScrollBarVisibility = function() end
ns.UI.Factory.CreateBareScrollBarColumn = function(_, parent) return NewObj("frame", parent) end
ns.UI_CreateButton = function(parent, w, h) local b = NewObj("button", parent); b:SetSize(w, h); return b end
ns.CharDisplayName = function(c) return c.name end
ns.UI_ResolveSurfaceTierColor = function() return { 0.1, 0.1, 0.1, 1 } end
-- ProfessionInfoWindow binds ns.UI_CreateButton at load: reload it now that the button stub exists.
messages = {}
LoadFile("Modules/UI/ProfessionInfoWindow.lua")

local function ProfChar(variant)
    local c = { name = "Alt", classFile = "MAGE", professionData = { lastUpdate = os.time() - 7200 } }
    c.professionExpansions = { Alchemy = { { name = "Midnight Alchemy", skillLineID = 2906, skillLevel = variant and 50 or 100, maxSkillLevel = 100 } } }
    c.knowledgeData = { [2906] = { spentPoints = variant and 10 or 0, unspentPoints = variant and 0 or 3, maxPoints = 40,
        specTabs = { { name = "Tab1", state = "1", allocatedNodes = 2, totalRanks = 30, spentRanks = 15, totalNodes = 8 },
            variant and { name = "Tab2", state = "0" } or nil } } }
    local list = {}
    for i = 1, (variant and 3 or 6) do list[i] = { recipeID = i, name = "R" .. i, learned = (i % 2 == 0), icon = 300 + i } end
    c.recipes = { [2906] = { knownCount = 3, totalCount = 6, recipeList = list } }
    return c
end
WN.db.global.characters.k1 = ProfChar(false)
WN:ShowProfessionInfo("k1", "Alchemy", { icon = 99 })
local frame
for i = #_G.UIParent._children, 1, -1 do
    if _G.UIParent._children[i].scrollChild then frame = _G.UIParent._children[i]; break end
end
assert_eq(frame ~= nil, true, "info window built")
local sc = frame and frame.scrollChild
local p0 = Created()
WN:ShowProfessionInfo("k1", "Alchemy", { icon = 99 })
assert_eq(Created() - p0, 0, "re-show with the same data creates nothing")
local firstSig = Sig(sc)

_G.C_Timer = { After = function(_, fn) fn() end } -- the window repaints in the next frame
WN.db.global.characters.k1 = ProfChar(true)
messages["WN_PROFESSION_DATA_UPDATED"](nil, "k1")
local changedSig = Sig(sc)
WN.db.global.characters.k1 = ProfChar(false)
p0 = Created()
messages["WN_PROFESSION_DATA_UPDATED"](nil, "k1")
assert_eq(Created() - p0, 0, "data message repaint creates nothing")
assert_eq(Sig(sc), firstSig, "repaint after a shorter / different paint equals the first paint (extras hidden)")
assert_eq(changedSig ~= firstSig, true, "changed data really painted differently")
assert_eq(#sc._children, 0, "nothing parented to the scroll child but pooled regions")

-- The changed shape equals what a brand-new window paints for it.
WN.db.global.characters.k1 = ProfChar(true)
messages["WN_PROFESSION_DATA_UPDATED"](nil, "k1")
local reboundChanged = Sig(sc)
LoadFile("Modules/UI/ProfessionInfoWindow.lua")   -- fresh module = fresh window
WN:ShowProfessionInfo("k1", "Alchemy", { icon = 99 })
local frame2
for i = #_G.UIParent._children, 1, -1 do
    if _G.UIParent._children[i].scrollChild then frame2 = _G.UIParent._children[i]; break end
end
assert_eq(frame2 ~= frame, true, "second module built its own window")
assert_eq(reboundChanged, Sig(frame2.scrollChild), "re-bound changed paint equals a fresh window's paint")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then os.exit(1) end
