#!/usr/bin/env lua5.1
--[[
    Tooltip double lines: the left label and the right value sit on the same y.

    TooltipFactory.LayoutLines anchored the left text to the previous element while the right value
    used the running absolute yOffset. A divider / spacer advances yOffset by more than its own
    height, so after one the left label drifted above its value (Professions skill-up list,
    "Smelt Copper ... grey at 70", 2026-12-07).

    Loads the shipped Modules/UI/TooltipFactory.lua over recording frame stubs, runs the real
    LayoutLines and compares the y offsets both halves were anchored to.
]]

local passed, failed = 0, 0
local function check(cond, msg, detail)
    if cond then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print("  FAIL " .. msg .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
    end
end

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load

-- Region stub: records SetPoint calls; every other method is a no-op returning sane numbers.
local NUMERIC = { GetHeight = 12, GetStringHeight = 12, GetWidth = 50, GetStringWidth = 50,
    GetFrameLevel = 1, GetNumLines = 1, GetEffectiveScale = 1, GetScale = 1, GetLeft = 0, GetTop = 0 }
local function NewRegion()
    local r = { _points = {}, _shown = true, _text = "" }
    return setmetatable(r, { __index = function(t, k)
        if k == "SetPoint" then
            return function(self, point, rel, relPoint, x, y)
                self._points[#self._points + 1] = { point = point, rel = rel, relPoint = relPoint, x = x, y = y }
            end
        elseif k == "ClearAllPoints" then
            return function(self) self._points = {} end
        elseif k == "Show" then return function(self) self._shown = true end
        elseif k == "Hide" then return function(self) self._shown = false end
        elseif k == "IsShown" then return function(self) return self._shown end
        elseif k == "SetText" then return function(self, s) self._text = s or "" end
        elseif k == "GetText" then return function(self) return self._text end
        elseif NUMERIC[k] then
            local v = NUMERIC[k]
            return function() return v end
        elseif k == "CreateTexture" or k == "CreateFontString" then
            return function() return NewRegion() end
        end
        -- Only WoW-style methods (Capitalised) are stubbed; plain fields stay nil until assigned.
        if type(k) == "string" and k:match("^%u") then return function() return nil end end
        return nil
    end })
end

CreateFrame = function() return NewRegion() end
UIParent = NewRegion()
C_Timer = { After = function(_, fn) fn() end }
GetScreenWidth = function() return 1920 end
GetScreenHeight = function() return 1080 end
issecretvalue = function() return false end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
table.wipe = wipe

local ns = {
    UI = {},
    FontManager = { CreateFontString = function() return NewRegion() end },
    UI_SetTextColorRole = function() end,
}
local rel = "Modules/UI/TooltipFactory.lua"
local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
local src = fh:read("*a"):gsub("^\239\187\191", "")
fh:close()
local chunk = assert(loadstring(src, "@" .. rel))
local ok, err = pcall(chunk, "WarbandNexus", ns)
assert(ok, "load failed: " .. tostring(err))

local made, tip = pcall(ns.UI.TooltipFactory.CreateTooltipFrame, ns.UI.TooltipFactory)
assert(made and tip, "tooltip frame not created: " .. tostring(tip))

local function TopY(region)
    for i = 1, #region._points do
        local p = region._points[i]
        if p.point == "TOPLEFT" or p.point == "TOPRIGHT" then
            if p.rel == tip and p.relPoint == p.point then return p.y end
            return "relative:" .. tostring(p.relPoint)
        end
    end
    return nil
end

tip:Clear()
tip:AddDoubleLine("Skill", "28 / 75", 1, 1, 1, 1, 1, 1)
tip:AddDoubleLine("Recipes", "2 / 18", 1, 1, 1, 1, 1, 1)
tip:AddBodyDivider()
tip:AddDoubleLine("  Smelt Copper", "grey at 70", 1, 1, 0, 1, 1, 1)
tip:AddSpacer(8)
tip:AddDoubleLine("After spacer", "value", 1, 1, 1, 1, 1, 1)
local laid, lerr = pcall(tip.LayoutLines, tip)
check(laid, "LayoutLines runs over the stubs", lerr)

local doubles = {}
for i = 1, #tip.allLines do
    if tip.allLines[i].type == "double" then doubles[#doubles + 1] = tip.allLines[i].element end
end
check(#doubles == 4, "four double lines laid out", #doubles)
local names = { "first line", "second line", "line after divider", "line after spacer" }
for i = 1, #doubles do
    local ly, ry = TopY(doubles[i].left), TopY(doubles[i].right)
    check(type(ly) == "number" and ly == ry, names[i] .. ": label and value on the same y",
        tostring(ly) .. " vs " .. tostring(ry))
end

print(string.format("\ntest_tooltip_double_line_anchor: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
