--[[
    Regression test: season, track and rank of gear come from the bonus IDs in the item link, and the
    recraft / gold numbers match the client tables (12.1.7.71586).

    Loads the shipped SeasonData, GearService*, GearUI and GearUI_Paperdoll under wow_stub.lua and reads
    rows the way an offline character is read (SavedVariables only).
      1. Every rank 1..6 of Season 2, with the client's item levels, resolves to its track and rank.
      2. Season 1 items at item levels Season 2 shares get no track, whatever an older scan stored.
      3. Ranks above the crest cap keep their track and cannot be upgraded.
      4. Rows without a bonus still resolve from the stored track.
      5. Gold per rank follows the track.
      6. Recraft: 80 crests, Epic recipes take Hero / Myth, Rare ones Adventurer / Veteran, never Champion.
      7. The Gear currency panel shows earned and season cap like the PvE cell.
      8. The companion export reads the track from the link too, without a scan or an open Gear tab.
]]

local passed, failed = 0, 0
local function check(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
    else
        failed = failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

local ROOT = os.getenv("WN_ROOT") or "."
dofile(".github/scripts/wow_stub.lua")
table.wipe = table.wipe or wipe

local ALT, LIVE = "Player-1-0000000B", "Player-1-0000000A"
local ns = { DebugPrint = function() end, L = {} }
local WN = {
    db = { global = { characters = {}, gearData = {} }, profile = {}, char = {} },
    SendMessage = function() end, RegisterMessage = function() end, RegisterEvent = function() end,
    RegisterBucketEvent = function() end, Print = function() end,
}
ns.WarbandNexus = WN
ns.Profiler = { enabled = false, CAT = {}, Start = function() end, Stop = function() end, SliceLabel = function() return "" end }
ns.CharacterService = {
    IsCharacterTracked = function() return true end,
    ResolveSubsidiaryCharacterKey = function() return LIVE end,
    ResolveCharactersTableKey = function() return LIVE end,
}
ns.UI_HEX = setmetatable({}, { __index = function() return "|cffffffff" end })

local function Exists(rel)
    local fh = io.open(ROOT .. "/" .. rel, "rb")
    if fh then fh:close() end
    return fh ~= nil
end
local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    local chunk = assert(loadstring(src, "@" .. rel))
    local ok, err = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(err), 0) end
end
LoadFile("Modules/Constants.lua")
LoadFile("Modules/Utilities.lua")
ns.Utilities.GetCharacterStorageKey = function() return LIVE end
ns.Utilities.GetCanonicalCharacterKey = function(_, k) return k end
LoadFile("Modules/Data/SeasonData.lua")
LoadFile("Modules/GearService_Slots.lua")
LoadFile("Modules/GearService_UpgradeTracks.lua")
-- Optional so the checks below also run (and fail) against a tree from before the file existed.
if Exists("Modules/GearService_ItemSeason.lua") then LoadFile("Modules/GearService_ItemSeason.lua") end
LoadFile("Modules/GearService.lua")

local function Link(...)
    local ids = { ... }
    return "|cffa335ee|Hitem:250000::::::::90:62::5:" .. #ids .. ":" .. table.concat(ids, ":") .. ":1:28:1279:::::|h[X]|h|r"
end
local scan = 0
---Upgrade row of one saved slot, read as an offline character.
local function Read(slot)
    scan = scan + 1
    if slot.isCrafted == nil then slot.isCrafted = false end
    slot.quality = slot.quality or 4
    WN.db.global.gearData[ALT] = { lastScan = scan, slots = { [1] = slot }, watermarks = {} }
    return WN:GetPersistedUpgradeInfo(ALT)[1] or {}
end
local function CheckTrack(up, track, rank, can, msg)
    check(up.trackName, track, msg .. " track")
    check(up.currUpgrade, rank, msg .. " rank")
    check(up.canUpgrade, can, msg .. " canUpgrade")
end

-- Groups 614-618: item level of ranks 1..6, first bonus ID, gold per rank.
local S2 = {
    { "Adventurer", 12817, 10, { 266, 269, 272, 276, 279, 282 } },
    { "Veteran",    12825, 20, { 279, 282, 285, 289, 292, 295 } },
    { "Champion",   12833, 30, { 292, 295, 298, 302, 305, 308 } },
    { "Hero",       12841, 40, { 305, 308, 311, 315, 318, 321 } },
    { "Myth",       12849, 50, { 318, 321, 324, 328, 331, 334 } },
}

print("1 + 4 + 5. Season 2 ranks, from the link and from the stored track")
for i = 1, #S2 do
    local track, firstBonus, gold, ilvls = S2[i][1], S2[i][2], S2[i][3], S2[i][4]
    for rank = 1, 6 do
        local label = track .. " " .. rank .. "/6 at " .. ilvls[rank]
        CheckTrack(Read({ itemLevel = ilvls[rank], itemLink = Link(6652, firstBonus + rank - 1) }), track, rank, rank < 6, "link " .. label)
        local up = Read({ itemLevel = ilvls[rank], upgradeTrack = track, currUpgrade = rank, maxUpgrade = 6 })
        CheckTrack(up, track, rank, rank < 6, "stored " .. label)
        if rank < 6 then
            check(up.moneyCost, gold * 10000, label .. " gold")
            check(up.nextIlvl, ilvls[rank + 1], label .. " next ilvl")
        end
    end
end

print("2. Season 1 items at item levels Season 2 shares")
local S1 = {
    { 12805, 285, "Veteran", 3 }, { 12798, 276, "Adventurer", 4 }, { 12806, 289, "Veteran", 4 },
    { 12795, 266 }, { 12802, 276 }, { 13654, 298 }, { 13653, 285 }, { 12808, 295 },
}
for i = 1, #S1 do
    local row = S1[i]
    local slot = { itemLevel = row[2], itemLink = Link(12667, 13440, row[1]), upgradeTrack = row[3], currUpgrade = row[4], maxUpgrade = row[3] and 6 }
    local up = Read(slot)
    local label = "bonus " .. row[1] .. " at " .. row[2]
    CheckTrack(up, "", 0, false, label)
    check(up.noTrack, true, label .. " shows no rank")
    check(slot.upgradeTrack, nil, label .. " wrong stored track removed")
    local synced = ns.Gear_SyncUpgradeEntryFromSlot(up, slot)
    check(synced.canUpgrade, false, label .. " stays closed after a row refresh")
end
do
    -- A number equal to a bonus ID elsewhere in the link is not a bonus.
    local slot = { itemLevel = 315, itemLink = "|Hitem:250000:12805:12805:::::::90:62::5:1:12844:1:28:12805|h[X]|h" }
    CheckTrack(Read(slot), "Hero", 4, true, "bonus list only")
end

print("3. Above the cap, and rows an older scan locked by item level")
CheckTrack(Read({ itemLevel = 341, itemLink = Link(6652, 13334, 12856), noUpgradeTrack = true, notUpgradeable = true }), "Myth", 6, false, "Myth rank 8")
CheckTrack(Read({ itemLevel = 344, itemLink = Link(13848) }), "Myth", 6, false, "Myth rank 9")
CheckTrack(Read({ itemLevel = 328, itemLink = Link(12848) }), "Hero", 6, false, "Hero rank 8")
check(ns.Gear_IsAboveTrackCap("Hero", 328), true, "Hero rank 8 is drawn as Hero+")
do
    local slot = { itemLevel = 305, itemLink = Link(12841), notUpgradeable = true }
    CheckTrack(Read(slot), "Hero", 1, true, "lock from the old item level table")
    check(slot.notUpgradeable, nil, "the wrong lock is removed from the row")
    CheckTrack(Read({ itemLevel = 305, itemLink = Link(12841), itemUpgradeable = false }), "Hero", 1, false, "lock reported by the game")
end

-- ---------- UI chunks: only their pure functions are used ----------
local function Quiet()
    local function number() return 1 end
    return setmetatable({}, { __index = function() return Quiet() end, __call = function() return Quiet() end,
        __add = number, __sub = number, __mul = number, __div = number, __unm = number, __concat = function() return "" end })
end
local function LoadUI(rel)
    -- The chunk needs the whole widget layer at load; unknown ns.* members answer with an inert value.
    local real = getmetatable(ns)
    setmetatable(ns, { __index = function(_, k)
        if type(k) == "string" and (k:find("^UI") or k == "FontManager") then return Quiet() end
    end })
    LoadFile(rel)
    setmetatable(ns, real)
end
LoadUI("Modules/UI/FormatHelpers.lua")
LoadUI("Modules/UI/GearUI_Paperdoll.lua")
LoadUI("Modules/UI/GearUI.lua")
local Range = ns.GearUI_GetCraftedIlvlRange

print("5. One gold table for every fallback")
do
    local row = { canUpgrade = true, trackName = "Hero", currUpgrade = 3, maxUpgrade = 6, crestCost = 0, currencyID = 3445 }
    check(ns.GearUI_CanAffordImmediateNextStep(row, { [0] = 39, _goldCopper = 39 * 10000 }), false, "39 gold does not pay a Hero rank")
    check(ns.GearUI_CanAffordImmediateNextStep(row, { [0] = 40, _goldCopper = 40 * 10000 }), true, "40 gold pays a Hero rank")
end

print("6. Recraft")
do
    local EPIC = Link(12214, 13667, 12497, 13751, 14001, 13835)     -- Season 2 spark + Hero crest
    local RARE = Link(12214, 13849)                                 -- Adventurer crest
    local function Crafted(ilvl, quality, link, noTrack)
        return Read({ itemLevel = ilvl, quality = quality, itemLink = link, isCrafted = true, noUpgradeTrack = noTrack })
    end
    check(Range(Crafted(305, 4, EPIC), { [3445] = 60, [3446] = 79 }), nil, "60 Hero / 79 Myth crests are not enough")
    local r = Range(Crafted(305, 4, EPIC), { [3445] = 80 })
    check(r and r.maxIlvl, 318, "80 Hero crests recraft to 318")
    check(r and r.bestCrestCost, 80, "at 80 crests")
    check(Range(Crafted(292, 4, EPIC), { [3444] = 500 }), nil, "Champion crests fit no recipe")
    check(Range(Crafted(285, 4, nil), { [3443] = 200, [3442] = 200 }), nil, "Veteran crests do not fit an Epic")
    check(Range(Crafted(270, 3, RARE), { [3446] = 200, [3445] = 200 }), nil, "Myth crests do not fit a Rare")
    r = Range(Crafted(270, 3, RARE), { [3443] = 80 })
    check(r and r.maxIlvl, 292, "80 Veteran crests recraft a Rare to 292")
    check(Crafted(292, 4, Link(12214, 13850)).canUpgrade, false, "Rare recipe made Epic by the Veteran crest is at its cap")
    check(Crafted(305, 4, EPIC).craftedTierName, "Hero", "305 is the lowest Hero result")
    check(Crafted(331, 4, Link(13751, 13836)).craftedTierName, "Myth", "331 is Myth")
    -- Crafted tooltips have no Upgrade Level line; the spark decides the season.
    check(Crafted(305, 4, EPIC, true).canUpgrade, true, "current-season craft stays recraftable without an upgrade line")
    check(Read({ itemLevel = 331, itemLink = Link(12214, 13751, 13836) }).isCrafted, true, "crafted row saved without the crafted flag")
    local old = Crafted(285, 4, Link(12214, 13667, 12497, 12066, 13622))
    check(old.canUpgrade, false, "Season 1 spark item takes no Season 2 crest")
    check(old.craftedTierName, "Myth", "and keeps the name of its own crest")
    check(Range(old, { [3445] = 200, [3446] = 200 }), nil, "and has no recraft target")
end

print("7. Currency panel")
do
    local SHARDS = 3310
    ns.Utilities.IsCofferKeyShardCurrency = function(_, id) return id == SHARDS end
    ns.UI_FormatNumber = tostring
    local stored = {
        [SHARDS] = { quantity = 551, maxQuantity = 600, totalEarned = 600, icon = 1 },
        [3446] = { quantity = 2, maxQuantity = 1000, totalEarned = 1000, seasonMax = 1000, icon = 2 },
    }
    WN.GetCurrencyData = function(_, id) return stored[id] end
    local PD  -- the paperdoll's private function table
    for i = 1, 60 do
        local name, value = debug.getupvalue(ns.GearUI_GetSlotTrackText, i)
        if name == "PD" then PD = value end
    end
    local rows = {
        { currencyID = 3446, amount = 2, maxQuantity = 1000 },
        { currencyID = SHARDS, amount = 551, maxQuantity = 600 },
    }
    for _, isCurrent in ipairs({ true, false }) do
        local out = PD.BuildGearPaperCrestRows(rows, isCurrent and LIVE or ALT, isCurrent)
        for i = 1, #out do
            local line = PD.FormatCrestRowAmount and PD.FormatCrestRowAmount(out[i]) or "no earned amount on the row"
            line = line:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            local want = out[i].currencyID == SHARDS and "600 / 600 (551)" or "2 \194\183 1000 / 1000"
            check(line, want, (isCurrent and "live " or "offline ") .. out[i].currencyID)
        end
    end
end

print("8. Companion export of a character that was never opened")
do
    LoadFile("Modules/ExportService.lua")
    local old = { itemID = 1, itemLevel = 285, quality = 4, itemLink = Link(12667, 13440, 12805), isCrafted = false,
        upgradeTrack = "Veteran", currUpgrade = 3, maxUpgrade = 6 }
    local slots = { [1] = old,
        [2] = { itemID = 2, itemLevel = 341, quality = 4, itemLink = Link(6652, 13334, 12856), noUpgradeTrack = true, notUpgradeable = true },
        [3] = { itemID = 3, itemLevel = 285, quality = 4, itemLink = Link(6652), upgradeTrack = "Champion", currUpgrade = 1, maxUpgrade = 6 } }
    WN.db.global.gearData[ALT] = { lastScan = 5, slots = slots, watermarks = {} }
    local rows = ns.ExportService.BuildGear(WN.db.global, ALT).rows
    for i, want in ipairs({ "nil nil nil", "Myth 6 6", "Champion 1 6" }) do
        local r = rows[i]
        check(table.concat({ tostring(r.upgrade_track), tostring(r.upgrade_cur), tostring(r.upgrade_max) }, " "), want, "exported row " .. i)
    end
    check(old.upgradeTrack, "Veteran", "the export writes nothing")
end

print("Reference data")
do
    local S = ns.SeasonData
    check(S.SHARED_KEY_CURRENCIES[3089], nil, "3089 is not a coffer key")
    check(S.SHARED_KEY_CURRENCIES[3028] and S.SHARED_KEY_CURRENCIES[3028].name, "Restored Coffer Key", "3028")
    local function Keystone(crestID)
        for _, line in ipairs(S.SEASONS[1].crestSources[crestID]) do
            local band = line:match("Keystone.-(%+%d.-)%)")
            if band then return band end
        end
    end
    check(Keystone(3343), "+2 to +3", "Champion Dawncrest keystones")
    check(Keystone(3345), "+4 to +8", "Hero Dawncrest keystones")
    check(Keystone(3347), "+9 and up", "Myth Dawncrest keystones")
    local core = assert(io.open(ROOT .. "/Modules/VaultButton_Core.lua", "rb")):read("*a")
    check(core:match("voidcore%s*=%s*(%d+)"), "7658129", "Voidcore icon (currency 3418)")
    check(core:match("manaflux%s*=%s*(%d+)"), "4622293", "Manaflux icon (currency 3465)")
end

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then error("Gear item season suite failed with " .. failed .. " failure(s).") end
print("Gear item season suite: ALL TESTS PASSED.")
