#!/usr/bin/env lua5.1
--[[
    Source links (Modules/UI/SourceLinks.lua): which source names become a link and what a click opens,
    and pooled To-Do cards whose hidden summary lines must not move the visible one.
    Run from the repo root:  luajit .github/scripts/test_source_links.lua
]]
dofile(".github/scripts/wow_stub.lua")
local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg
        .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end

local opened, printed, combat = {}, 0, false
_G.BATTLE_PET_SOURCE_1, _G.BATTLE_PET_SOURCE_6 = "Drop", "Achievement" -- enUS global strings
_G.InCombatLockdown = function() return combat end
_G.Enum = _G.Enum or {}
Enum.UIMapType = { Continent = 2, Zone = 3, Dungeon = 4, Micro = 5, Orphan = 6 }
local maps = {
    [3] = { { mapID = 550, name = "Nagrand", parentMapID = 572 }, { mapID = 107, name = "Nagrand", parentMapID = 101 },
        { mapID = 390, name = "Vale", parentMapID = 424 }, { mapID = 1530, name = "Vale", parentMapID = 424 },
        { mapID = 118, name = "Icecrown", parentMapID = 113 }, { mapID = 120, name = "The Storm Peaks", parentMapID = 113 },
        { mapID = 95, name = "Zul'Aman", parentMapID = 13 } },
    [4] = { { mapID = 186, name = "Icecrown Citadel", parentMapID = 118 }, { mapID = 900, name = "Lonely Cave", parentMapID = 118 } },
}
_G.C_Map = {
    GetMapChildrenInfo = function(_, t) return maps[t] or {} end,
    GetMapInfo = function(id) return { name = id == 572 and "Draenor" or "Outland" } end,
    OpenWorldMap = function(id) opened[#opened + 1] = "map " .. id end,
}
local instances = { [758] = "Icecrown Citadel", [77] = "Zul'Aman", [249] = "Magisters' Terrace", [1300] = "Magisters' Terrace" }
local bosses = { [758] = { { "Lord Marrowgar", 1624 }, { "The Lich King", 1636 } }, [77] = { { "Akil'zon", 186 } },
    [1300] = { { "Degentrius", 2662 } } }
_G.EJ_GetInstanceInfo = function(id) return instances[id] end
_G.EJ_GetEncounterInfoByIndex = function(i, id)
    local b = bosses[id] and bosses[id][i]
    if b then return b[1], "", b[2] end
end
_G.EncounterJournal_OpenJournal = function(_, id, enc) opened[#opened + 1] = "journal " .. id .. "/" .. tostring(enc) end
_G.GetAchievementInfo = function(id) return id, id == 230 and "Battlemaster" or "Glory" end

local ns = { L = {}, UI = {}, UI_HEX = { green = "|cff00ff00" } }
local WN = {
    CleanSourceText = function(_, t) return (t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end,
    FindAchievementIDByName = function(_, n) return n == "Glory" and 2136 or nil end,
    Print = function() printed = printed + 1 end,
}
ns.WarbandNexus = WN
ns.UI_OpenAchievementInJournal = function(id) opened[#opened + 1] = "achievement " .. id end
assert(loadfile("Modules/UI/SourceLinks.lua"))("WarbandNexus", ns)

local function Open(ref)
    local t = ns.UI_ResolveSourceRef(ref)
    if not t then return nil end
    opened = {}
    ns.UI_OpenSourceTarget(t[1])
    return opened[1], #t
end
local function Zone(zone, npc) return { kind = "zone", zone = zone, npc = npc } end

print("[0] lists still loading")
local realMaps, realInstances, haveNames = maps, instances, false
WN.HasAchievementNames = function() return haveNames end
instances = {}
check(ns.UI_ResolveSourceRef({ kind = "zone", zone = "Icecrown Citadel" })[1].kind, "map", "journal not loaded: the raid resolves to its map")
instances = realInstances
check(ns.UI_ResolveSourceRef({ kind = "zone", zone = "Icecrown Citadel" })[1].kind, "instance", "and to the journal once it is")
assert(loadfile("Modules/UI/SourceLinks.lua"))("WarbandNexus", ns) -- fresh lists
maps, instances = {}, {}
check(ns.UI_ResolveSourceRef({ kind = "zone", zone = "Icecrown" }), nil, "no link while the client lists are empty")
local before = ns.UI_SourceLinkState()
maps, instances, haveNames = realMaps, realInstances, true
check(ns.UI_ResolveSourceRef({ kind = "zone", zone = "Icecrown" }) ~= nil, true, "the empty answer was not kept")
check(ns.UI_SourceLinkState() ~= before, true, "cards see that their cached lines are outdated")

print("[1] targets")
check((Open({ kind = "achievement", id = 230 })), "achievement 230", "achievement by id")
check(ns.UI_ResolveSourceRef({ kind = "achievement", id = 230 })[1].label, "Battlemaster", "shows its name, not its id")
check((Open({ kind = "achievement", name = "Glory" })), "achievement 2136", "achievement by name")
check(Open({ kind = "achievement", name = "Nope" }), nil, "unknown achievement is no link")
check((Open(Zone("Icecrown"))), "map 118", "zone opens the map")
check((Open(Zone("Icecrown Citadel"))), "journal 758/nil", "raid opens the journal, not its dungeon map")
check((Open(Zone("Icecrown Citadel", "The Lich King"))), "journal 758/1636", "at the boss the source names")
check((Open(Zone("Icecrown Citadel (25 Player)"))), "journal 758/nil", "difficulty in brackets is ignored")
check((Open(Zone("Zul'Aman"))), "map 95", "a zone sharing its name with an instance means the zone")
check((Open(Zone("Zul'Aman", "Akil'zon"))), "journal 77/186", "unless a boss of the instance is named")
check((Open(Zone("Magisters' Terrace", "Degentrius"))), "journal 1300/2662", "the boss picks the right instance of two")
check((Open(Zone("Lonely Cave"))), "map 900", "a cave without a journal page opens its map")
check(select(2, Open(Zone("Nagrand"))), 2, "two different Nagrands")
check(select(2, Open(Zone("Vale"))), 1, "phased copies of one zone count once")
check(select(2, Open(Zone("Icecrown, The Storm Peaks"))), 2, "a list of zones links each")
check(Open(Zone("Somewhere")), nil, "unknown place is no link")
check(Open({ kind = "boss", zone = "Icecrown", npc = "Some Rare" }), nil, "a rare is not a boss link")
combat, opened = true, {}
ns.UI_OpenSourceTarget({ kind = "map", id = 118 })
check(#opened == 0 and printed == 1, true, "nothing opens in combat, the player is told")
combat = false

print("[2] painted lines")
local lines = { "|cffffd100Drop: |r|cffffffffThe Lich King|r", "|cffffd100Zone: |r|cffffffffIcecrown Citadel|r", "|cffffd100Cost: |r|cffffffff5|r" }
local refs = ns.UI_LinkSourceLines(lines)
check(lines[1], "|cffffd100Drop: |r|cffffffff|cff00ff00[The Lich King]|r|r", "boss becomes a link in place")
check(refs[2] ~= nil and refs[3] == nil, true, "zone linked, cost left alone")

print("[3] one link button per line")
local buttons = 0
local parentClicks = {}
local parent = { GetScript = function() return function(_, b) parentClicks[#parentClicks + 1] = b end end }
ns.UI.Factory = { CreateButton = function(_, p)
    buttons = buttons + 1
    local b = { s = {}, shown = true }
    b.SetScript = function(self, n, f) self.s[n] = f end
    b.Show = function(self) self.shown = true end
    b.Hide = function(self) self.shown = false end
    b.GetParent = function() return p end
    b.SetWidth = function(self, w) self.width = w end
    b.ClearAllPoints, b.SetPoint, b.RegisterForClicks = function() end, function() end, function() end
    return b
end }
local fs = { GetParent = function() return parent end, GetStringWidth = function() return 84 end }
ns.UI_SetSourceLink(fs, Zone("Somewhere"))
check(buttons, 0, "no button for plain text")
ns.UI_SetSourceLink(fs, Zone("Nagrand"))
local btn = fs._wnSourceLink
check(btn.width, 84, "the link is as wide as its text, the rest of the line still expands the card")
opened = {}
btn.s.OnClick(btn) btn.s.OnClick(btn) btn.s.OnClick(btn)
check(table.concat(opened, ","), "map 107,map 550,map 107", "repeated clicks walk the places")
btn.s.OnMouseDown(btn, "RightButton")
check(parentClicks[1], "RightButton", "right-click still reaches the card")
ns.UI_SetSourceLink(fs, nil)
check(btn.shown, false, "a rebound line drops the old link")
ns.UI_SetSourceLink(fs, Zone("Icecrown"))
check(buttons == 1 and btn.shown, true, "and reuses its button")

print("[4] pooled card: hidden lines and texts take no room")
local lns = { UI = {}, L = {}, UI_LAYOUT = {}, UI_COLORS = {} }
lns.WarbandNexus = WN
local src = assert(io.open("Modules/UI/SharedWidgets_PlansLayout.lua")):read("*a")
local from = src:find("function ns.UI_PlansSyncTitleRightInset", 1, true)
local to = src:find("\nend", from, true)
assert(loadstring("local ns = ...\n" .. src:sub(from, to + 3)))(lns)
lns.UI_PlansTodoSummaryLayout = function(_, n) return { startFromIconBottom = 100 - n * 10, lineH = 16, lineGap = 3 } end
local function FS(shown)
    local o = { points = {}, shown = shown }
    o.ClearAllPoints = function(self) self.points = {} end
    o.SetPoint = function(self, p, rel, rp, x, y) self.points[p] = { rel, y } end
    o.SetJustifyV = function() end
    o.IsShown = function(self) return self.shown end
    o.GetHeight = function() return 127 end
    return o
end
local function Card(used, tries)
    local row = { titleText = FS(true), headerFrame = FS(true), iconFrame = FS(true), metaRightText = FS(tries),
        _todoMetaRowCentered = true, _todoSummaryCount = used, summaryTexts = { FS(true), FS(used > 1) },
        data = { todoUnifiedHeader = true } }
    lns.UI_PlansSyncTitleRightInset(row, 30)
    return row
end
local one = Card(1, false)
check(one.summaryTexts[1].points.TOPLEFT[2], -90, "one line in use sits at the one-line height")
check(next(one.summaryTexts[2].points), nil, "the hidden line is not placed")
check(one.titleText.points.RIGHT[1] == one.headerFrame, true, "hidden tries text does not shorten the title")
check(Card(2, true).summaryTexts[1].points.TOPLEFT[2], -80, "two lines in use share the band")

print(("\nTotal Checks: %d | Failures: %d"):format(checks, failures))
if failures > 0 then os.exit(1) end
