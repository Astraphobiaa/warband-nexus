local _, ns = ...

--[[
    Rows found missing in the source check of 2026-12-25 (CollectibleSourceDB satellite, loaded before it
    and folded into its sources[]). Each row stands in the 12.1.7 client tables (Mount / Creature /
    JournalEncounterItem) or in two independent lists: AllTheThings, zarillion's HandyNotes plugins,
    SilverDragon / kemayo, Rarity, BigWigs / LittleWigs, warcraft.wiki.gg.
]]

-- One boss, several creature ids (BigWigs / LittleWigs + AllTheThings). [npcID] = the listed npcID.
-- CollectibleSourceMerge.ApplyBossAliases mirrors its drops, encounters and names.
ns.CollectibleSourceDB_BossNpcAliases = {
    [122135] = 126915, [122477] = 126915,                       -- Felhounds of Sargeras (Shatug, F'harg)
    [124828] = 130352,                                          -- Argus the Unmaker
    [146409] = 165396,                                          -- Lady Jaina Proudmoore
    [144249] = 150397, [150396] = 150397,                       -- King Mechagon (Omega Buster, Aerial Unit)
    [175726] = 178738, [177094] = 178738, [177095] = 178738,    -- The Nine (Skyja, Signe, Kyra)
    [177269] = 180863,                                          -- So'leah
    [201754] = 201791,                                          -- Scalecommander Sarkareth
    [208747] = 210798,                                          -- The Darkness
    [231075] = 241526,                                          -- Chrome King Gallywix
    [259927] = 253563,                                          -- Nek'zali the Soulcoiler
}

local _blackWarMammoths = {  -- AllowableRace gives each faction its own item
    { type = "mount", itemID = 43959, name = "Reins of the Grand Black War Mammoth", mountID = 286, faction = "Alliance" },
    { type = "mount", itemID = 44083, name = "Reins of the Grand Black War Mammoth", mountID = 287, faction = "Horde" },
}
local _nightwreathedEgg = {
    { type = "item", itemID = 166525, name = "Nightwreathed Egg", repeatable = true,
      yields = { { type = "pet", itemID = 166528, name = "Nightwreathed Watcher", speciesID = 2563 } },
      tryCountReflectsTo = { type = "pet", itemID = 166528, name = "Nightwreathed Watcher", speciesID = 2563 } },
}
local _winterNightDreamsaber = {
    { type = "mount", itemID = 210059, name = "Reins of the Winter Night Dreamsaber", mountID = 1815 },
}
local _rocketBot = { type = "pet", itemID = 34425, name = "Clockwork Rocket Bot" }
local _racer = { type = "toy", itemID = 37710, name = "Crashin' Thrashin' Racer Controller" }
local _hardenedShell = { { type = "toy", itemID = 86584, name = "Hardened Shell" } }

ns.CollectibleSourceDB_VerifiedSources = {
    { sourceType = "encounter", encounterID = 2260, npcIDs = { 150397 } },  -- King Mechagon

    -- Anniversary world bosses (daily)
    { sourceType = "world_rare", npcID = 167749, drops = {  -- Doomwalker
        { type = "mount", itemID = 186469, name = "Illidari Doomhawk", mountID = 293 },
        { type = "mount", itemID = 208572, name = "Azure Worldchiller", mountID = 1798 },
    } },
    { sourceType = "world_rare", npcID = 167749, drops = _blackWarMammoths },
    { sourceType = "world_rare", npcID = 227257, drops = _blackWarMammoths },  -- Archavon the Stone Watcher
    { sourceType = "world_rare", npcID = 226646, drops = {  -- Sha of Anger
        { type = "mount", itemID = 87771, name = "Reins of the Heavenly Onyx Cloud Serpent" },
    } },
    { sourceType = "lockout_quest", npcID = 167749, questID = 60214 },
    { sourceType = "lockout_quest", npcID = 227257, questID = 84256 },
    { sourceType = "lockout_quest", npcID = 226646, questID = 84282 },

    -- Timeless Isle: more creatures that the client text and AllTheThings name for these toys
    { sourceType = "npc", npcID = 72045, drops = _hardenedShell },  -- Chelon
    { sourceType = "npc", npcID = 73161, drops = _hardenedShell },  -- Great Turtle Furyshell
    { sourceType = "npc", npcID = 72875, drops = { { type = "toy", itemID = 86565, name = "Battle Horn" } } },  -- Ordon Candlekeeper

    -- Darkshore warfront: second creature id of each rare (one per controlling faction)
    { sourceType = "npc", npcID = 149651, drops = { { type = "mount", itemID = 166428, name = "Blackpaw" } } },
    { sourceType = "npc", npcID = 149658, drops = { { type = "mount", itemID = 166435, name = "Kaldorei Nightsaber" } } },
    { sourceType = "npc", npcID = 149661, drops = { { type = "mount", itemID = 166437, name = "Captured Kaldorei Nightsaber" } } },
    { sourceType = "npc", npcID = 149656, drops = _nightwreathedEgg },  -- Grimhorn
    { sourceType = "npc", npcID = 149664, drops = _nightwreathedEgg },  -- Orwell Stevenson
    { sourceType = "lockout_quest", npcID = 149651, questID = 54890 },
    { sourceType = "lockout_quest", npcID = 149658, questID = 54892 },
    { sourceType = "lockout_quest", npcID = 149661, questID = 54886 },
    { sourceType = "lockout_quest", npcID = 149656, questID = 54891 },
    { sourceType = "lockout_quest", npcID = 149664, questID = 54889 },

    -- Shadowlands
    { sourceType = "npc", npcID = 165152, drops = { { type = "pet", itemID = 180585, name = "Bottled Up Rage" } } },  -- Leeched Soul
    { sourceType = "lockout_quest", npcID = 165152, questID = 59580 },
    { sourceType = "object", objectID = 375363, drops = {  -- Mawsworn Supply Chest (Zereth Mortis)
        { type = "mount", itemID = 190766, name = "Spectral Mawrat's Tail", mountID = 1585 },
    } },

    -- Dragonflight
    { sourceType = "npc", npcID = 193225, drops = { { type = "toy", itemID = 200160, name = "Notfar's Favorite Food" } } },  -- Notfar
    { sourceType = "lockout_quest", npcID = 193225, questID = 73887 },
    { sourceType = "npc", npcID = 201664, drops = { { type = "toy", itemID = 200148, name = "A Collection of Me" } } },  -- Temporal Investi-gator
    { sourceType = "container", containerItemID = 210218, drops = _winterNightDreamsaber },  -- Plump Dreamy Bounty
    { sourceType = "container", containerItemID = 210219, drops = _winterNightDreamsaber },  -- Gigantic Dreamy Bounty

    -- Feast of Winter Veil
    { sourceType = "container", containerItemID = 116762, drops = {  -- Stolen Present
        { type = "mount", itemID = 287092, name = "Winterrrgl's Pine-Powered Candy Cane Contraption", mountID = 3172 },
    } },
    -- Boxes of earlier years that can still lie in a bag (Wowhead loot tables, thousands of openings each)
    { sourceType = "container", containerItemID = 93626, drops = { _rocketBot, _racer } },
    { sourceType = "container", containerItemID = 73792, drops = { _racer } },

    -- Hallow's End: Loot-Filled Pumpkin before 2023 (Rarity, Wowhead)
    { sourceType = "container", containerItemID = 117392, drops = {
        { type = "mount", itemID = 37012, name = "The Horseman's Reins" },
    } },
}
