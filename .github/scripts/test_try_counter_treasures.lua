#!/usr/bin/env lua5.1
--[[
    Treasure chests, gathering nodes and skinned corpses (CollectibleSourceDB_Treasures, TryCounterService_Gathering):
    each source counts once per opening, and nothing else counts for it. Driven through the real shipped files.
    Run from the repo root:  luajit .github/scripts/test_try_counter_treasures.lua
]]
local UNITS = {}
local instance = { "World", "none", 0, "", 0, 0, false, 0, 0, 0 }
local realDofile = dofile
dofile = function(p)
    local r = realDofile(p)
    if p:match("wow_stub%.lua$") then
        local orig = _G.UnitGUID
        _G.UnitGUID = function(u) return UNITS[u] or orig(u) end
        _G.UnitIsDead = function() return false end
        _G.GetInstanceInfo = function() return unpack(instance) end
    end
    return r
end
local H = dofile(".github/scripts/wow_addon_harness.lua")
dofile = realDofile
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
local world, db = stub.world, WN.db.global

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg
        .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end
local seq = 0
local function Guid(id, kind)
    seq = seq + 1
    return ("%s-0-0-0-0-%d-%012d"):format(kind or "Creature", id, seq)
end
local function CountOf(drop)
    local t, k = Fns.GetTryCountTypeAndKey(drop)
    return WN:GetTryCount(t, k) or 0
end
local function Raised(drop, fn)
    local before = CountOf(drop)
    fn()
    return CountOf(drop) - before
end
local function Link(itemID) return "|cffffffff|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h|r" end
local function Loot(guids, mode, fromItem)
    world.lootSlots, world.lootSources = {}, {}
    for i = 1, #guids do
        world.lootSlots[i] = { hasItem = true, link = Link(2589) }
        world.lootSources[i] = { guids[i], 1 }
    end
    stub.Fire("LOOT_READY", true)
    if mode ~= "closed" then stub.Fire("LOOT_OPENED", true, fromItem or false) stub.Advance(0.05) end
    stub.Fire("LOOT_CLOSED")
    world.lootSlots, world.lootSources = {}, {}
    stub.Advance(0.1) -- without LOOT_OPENED the window is processed on the next frame
end
local function Quiet(n) stub.Advance(n or 400) end


local sourceDB = H.ns.CollectibleSourceDB
local function DropIn(list, itemID)
    for _, d in ipairs(list or {}) do if d.itemID == itemID then return d end end
end
local function ObjectDrop(objectID, itemID) return DropIn(sourceDB.objects[objectID], itemID) end
local MINING, HERBS, SKINNING, FISHING = 2575, 2366, 8613, 131474
local function Cast(spellID, target) stub.Fire("UNIT_SPELLCAST_SENT", "player", target or "Node", "Cast-" .. spellID .. "-" .. stub.world.mapID, spellID) end

print("[1] every chest counts its own item, once per chest, in both loot modes")
local CHESTS = {
    { 222685, 104157 }, { 220994, 104202 }, { 221026, 104202 }, { 243911, 128770 }, { 322413, 169351 }, { 327578, 169351 },
    { 322020, 170072 }, { 356818, 180762 }, { 354175, 183741 }, { 344588, 180856 }, { 352754, 184418 }, { 353234, 184418 },
    { 353687, 184415 }, { 353690, 184415 }, { 353868, 180866 }, { 354108, 180866 }, { 353232, 180592 }, { 351487, 180589 },
    { 353336, 180589 }, { 351948, 183798 }, { 357238, 183855 }, { 354853, 181173 }, { 354856, 181262 }, { 354856, 184447 },
    { 352433, 181171 }, { 352086, 184318 }, { 369262, 187113 }, { 369262, 187416 }, { 375404, 190734 }, { 386354, 193363 },
    { 390258, 193854 }, { 386454, 193835 }, { 398200, 204687 }, { 388712, 204256 }, { 388712, 204257 }, { 388712, 204262 },
    { 398828, 205114 }, { 252452, 140495 }, { 252452, 141306 },
}
for _, c in ipairs(CHESTS) do
    local drop = ObjectDrop(c[1], c[2])
    if not drop then check(nil, c[2], "object " .. c[1] .. " lists item " .. c[2]) else
        local guid = Guid(c[1], "GameObject")
        Quiet()
        local n = Raised(drop, function() Loot({ guid }) Loot({ guid }) end)
        Quiet()
        n = n * 10 + Raised(drop, function() Loot({ Guid(c[1], "GameObject") }, "closed") end)
        check(n, 11, ("%s from object %d"):format(drop.name, c[1]))
    end
end

print("[2] chests with the same name, and other objects, count nothing")
for _, c in ipairs({ { 334732, 322413 }, { 251754, 252452 }, { 278721, 243911 }, { 294174, 357228 }, { 499031, 352754 } }) do
    local drop = sourceDB.objects[c[2]][1]
    Quiet()
    check(Raised(drop, function() Loot({ Guid(c[1], "GameObject") }) end), 0, drop.name .. " not from object " .. c[1])
end

print("[3] ore veins and herbs")
local geode, lasher = ObjectDrop(202738, 67282), ObjectDrop(272782, 153045)
world.mapID = 207
local function Gather(spell, id, mode)
    Quiet(30)
    local guid = Guid(id, "GameObject")
    Cast(spell)
    Loot({ guid }, mode)
    return guid
end
check(Raised(geode, function() Gather(MINING, 202738) end), 1, "Elementium Vein")
check(Raised(geode, function() Gather(MINING, 202741, "closed") end), 1, "Rich Elementium Vein, fast auto-loot")
check(Raised(geode, function() for _ = 1, 5 do Gather(MINING, 202738) end end), 5, "five veins in a row")
check(Raised(geode, function() local g = Gather(MINING, 202738) Cast(MINING) Loot({ g }) end), 1, "one vein opened twice (full bags)")
check(Raised(geode, function() Gather(MINING, 202736) end), 0, "another ore")
check(Raised(geode, function() Loot({ Guid(202738, "GameObject") }) end), 1, "the mining cast was not seen")
world.mapID = 882
check(Raised(lasher, function() Gather(HERBS, 272782) end), 1, "Astral Glory")
check(Raised(lasher, function() Gather(HERBS, 273053) end), 1, "Fel-Encrusted Herb Cluster")
local before = CountOf(lasher)
UNITS.mouseover = Guid(272782, "GameObject")
Cast(HERBS) stub.Fire("UNIT_SPELLCAST_INTERRUPTED", "player", "Cast-x", HERBS)
stub.Advance(1)
stub.Fire("CHAT_MSG_MONEY", "You loot 5 Silver") stub.Advance(5)
UNITS.mouseover = nil
check(CountOf(lasher) - before, 0, "a broken cast followed by gold from a corpse is no herb")

print("[4] skinning on Argus")
local larva, nettle = DropIn(sourceDB.fishing[882], 153057), DropIn(sourceDB.fishing[882], 152912)
local function Skin(guid, mode) Cast(SKINNING) Loot({ guid }, mode) end
Quiet()
check(Raised(larva, function() Skin(Guid(120000)) end), 1, "a skinned corpse")
check(Raised(larva, function() Skin(Guid(120000), "closed") end), 1, "fast auto-loot")
check(Raised(larva, function() local g = Guid(120000) Loot({ g }) stub.Advance(3) Skin(g) Skin(g) end), 1, "killed, looted, skinned, opened again")
check(Raised(larva, function() Loot({ Guid(120000) }) end), 0, "a kill alone")
check(Raised(larva, function() Gather(HERBS, 272782) end), 0, "a herb")
check(Raised(nettle, function() Skin(Guid(120000)) end), 0, "skinning is no catch for the zone's fishing mount")
world.isFishingLoot = true
check(Raised(larva, function() Quiet(30) Cast(FISHING) Loot({ Guid(35591, "GameObject") }) end), 0, "a catch is no skin")
check(Raised(nettle, function() Quiet(30) Cast(FISHING) Loot({ Guid(35591, "GameObject") }) end), 1, "a catch still counts for the fishing mount")
world.isFishingLoot = false
world.mapID = 207
check(Raised(larva, function() Quiet(30) Skin(Guid(120000)) end), 0, "skinning elsewhere")

print("[4b] a rare's corpse, killed by others, that is only skinned or gathered from")
local rareID, rare
for id, drops in pairs(sourceDB.rares) do
    if not rareID or id < rareID then
        for _, d in ipairs(drops) do if d.type == "mount" and not d.dropDifficulty then rareID, rare = id, d break end end
    end
end
for spellID, kind in pairs(H.ns.TryCounter.PROFESSION_LOOT_SPELLS) do
    if kind == "skinning" or kind == "corpse" then
        check(Raised(rare, function() Quiet(30) Cast(spellID) Loot({ Guid(rareID) }) end), 0, kind .. " " .. spellID)
    end
end
check(Raised(rare, function() Quiet(30) Loot({ Guid(rareID) }) end), 1, "the same rare, killed and looted")

print("[5] Disgusting Vat")
local emmah = ObjectDrop(398778, 193853)
local vat = Guid(398778, "GameObject")
world.isFishingLoot = true
check(Raised(emmah, function() for _ = 1, 3 do Quiet(20) Cast(FISHING) Loot({ vat }) end end), 3, "three casts into one vat")
check(Raised(emmah, function() Loot({ vat }) end), 0, "the same catch opened again")
check(Raised(emmah, function() Quiet(20) Cast(FISHING) Loot({ Guid(35591, "GameObject") }) end), 0, "a catch elsewhere")
world.isFishingLoot = false

print("[6] boxes")
for _, c in ipairs({ { 210219, 209950 }, { 210219, 210775 }, { 210219, 210059 }, { 157826, 140495 }, { 152105, 140495 }, { 152105, 143764 } }) do
    check(DropIn(sourceDB.containers[c[1]].drops, c[2]) ~= nil, true, ("box %d lists item %d"):format(c[1], c[2]))
end

print("[7] found")
Quiet()
WN:SetTryCount("pet", geode.speciesID or geode.itemID, 0)
local t, k = Fns.GetTryCountTypeAndKey(geode)
WN:SetTryCount(t, k, 7)
Cast(MINING)
world.lootSlots, world.lootSources = { { hasItem = true, link = Link(67282) } }, { { Guid(202738, "GameObject"), 1 } }
world.mapID = 207
stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, false) stub.Advance(0.05) stub.Fire("LOOT_CLOSED")
stub.Advance(2)
check(WN:GetTryCount(t, k), 8, "the try that gave the geode is the eighth")
stub.Advance(1)
Quiet()
check(Raised(geode, function() Gather(MINING, 202738) end), 0, "a learned geode counts no more")

print("[8] no errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
check(#stub.errors, 0, "no runtime errors")
print(("%d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
