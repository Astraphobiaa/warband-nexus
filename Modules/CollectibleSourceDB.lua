--[[
    Warband Nexus - Collectible Source Database
    Single source of truth: the `sources` array. All try-count and tooltip data is built from it at load.

    RUNTIME TABLES (ApplyTypedSources at file bottom)
    -------------------------------------------------
      npcs, rares, objects, fishing, containers, zones, encounters, encounterNames, lockoutQuests
    TryCounterService clones into npcDropDB / objectDropDB / encounterDB / … at InitializeTryCounter.

    TRY COUNT MODEL (Midnight 12.0.x — full event list in TryCounterService.lua header)
    -----------------------------------------------------------------------------------
      Rows define tracked itemIDs (drops[]), optional dropDifficulty / difficultyIDs, repeatable,
      guaranteed. Try counts live in db.global.tryCounts[type][id].
      Loot path: scan slots → tracked item present = found (ResetTryCount + obtain chat)
      → absent = miss (+1 via loot open world; raid/dungeon + statisticIds = GetStatistic on boss kill).
      CHAT_MSG_LOOT and ENCOUNTER_END are debounced fallbacks.
      statisticIds must be GetStatistic() statistics IDs (character Statistics), not achievement IDs;
      verify with /dump GetStatistic(id) when adding bosses.
      Rows with ambiguous statisticIds benefit from Midnight in-game sanity checks whenever kills do not bump expected stats.

      One engine (TryCounterService) handles instance & open world and corpse / chest / personal-style
      delivery; grow data here (sources, encounter_name, object chest rows, instanceBossSlotOutcomeRules) — do not fork per-raid Lua.

    HOW TO ADD A NEW ENTRY
    ----------------------
    Add exactly one element to the `sources` table with:
      - sourceType: one of instance_boss, world_rare, npc, object, container, fishing, zone_drop,
                    encounter, encounter_name, lockout_quest
      - The IDs that type needs: npcID, objectID, containerItemID, mapID/mapIDs, encounterID, etc.
      - drops: array of { type = "mount"|"pet"|"toy"|"item", itemID, name [, guaranteed] [, repeatable] [, yields] }

    Examples:
      Boss drop:    { sourceType = "instance_boss", npcID = 10440, drops = {...}, statisticIds = {1097} }
      Fishing:      { sourceType = "fishing", mapIDs = { 2405, 2395 }, drops = _someDrops }
      Zone rare:    { sourceType = "zone_drop", mapID = 2395, raresOnly = true, hostileOnly = true, drops = _quelThalasRareMounts }
      Container:    { sourceType = "container", containerItemID = 39883, drops = {...} }
      Encounter:    { sourceType = "encounter", encounterID = 652, npcIDs = { 16152 } }
    Slot-first boss (chest / secret GUID): add a row to instanceBossSlotOutcomeRules (templateInstanceID,
      instanceType, difficultyIDs, bossNpcID = npcs{} key, optional encounterJournalID).

    DROP ENTRY FORMAT (inside drops):
      - type: "mount", "pet", "toy", or "item"
      - itemID, name: required
      - guaranteed: optional; 100% drop, no try count
      - repeatable: optional; resets try count on obtain
      - yields: optional; for "item" that leads to mount/pet (e.g. egg -> mount)
      - collectedQuestID: optional; quest that flags the drop as learned (drakewatcher manuscripts)
      - covenantID: optional; Shadowlands covenant the drop is limited to (1 Kyrian .. 4 Necrolord)
      - faction, classID: optional; "Alliance" / "Horde" or a class ID, others never get the drop
      - pickpocket: optional; only pickpocketing gives it, kills are not attempts
      - statisticIds, dropDifficulty, difficultyIDs: per source row or per drop. A row's value is stamped
        on each of its drops while merging; the merged per-NPC array holds none. statisticIds: list every WoW Statistics column that counts
        toward kills (GetStatistic achievement IDs). Verified against wago.tools Achievement DB2
        build 12.0.1.65617 where noted. In-game: /dump GetStatistic(id) after a kill.
        kills/attempts for that source (LFR, Normal, Heroic, Mythic, legacy 10/25, etc.). Same mount from
        multiple bosses or difficulties must each contribute IDs; TryCounter merges rows that share the same
        mount/pet try key into one summed seed. dropDifficulty gates loot/encounter UI only, not which stats are merged.

    npcs, rares, objects, fishing, containers, zones, encounters, encounterNames, lockoutQuests
    are built at load from sources only. Do not add data to any legacy table (use sources[] only).

    Mount NPC audits: cross-checked against community-maintained open-source mount
    datasets (Classic through Midnight) and DB2 CSV exports where needed.
]]

local ADDON_NAME, ns = ...

-- 12.1.5 removed the global item/coin fallbacks; bind the namespaced APIs.
local GetItemInfo = C_Item.GetItemInfo

-- AQ40 trash (six mob types share one table)
local _qirajiCrystals = {
    { type = "mount", itemID = 21218, name = "Blue Qiraji Resonating Crystal" },
    { type = "mount", itemID = 21323, name = "Green Qiraji Resonating Crystal" },
    { type = "mount", itemID = 21324, name = "Yellow Qiraji Resonating Crystal" },
    { type = "mount", itemID = 21321, name = "Red Qiraji Resonating Crystal" },
}

-- BfA "Zone Drop" mounts - shared drop tables (referenced by multiple NPC entries)
-- These mounts drop from specific mob factions within a zone, NOT every mob.
--
-- Cross-check: community-maintained BfA mount datasets (baseline npcs={} per itemId) and
-- third-party "dropped by" listings (often larger: shared loot templates, phasing, creature templates).
local _duneScavenger = {
    { type = "mount", itemID = 163576, name = "Captured Dune Scavenger" },
}
local _terrifiedPackMule = {
    { type = "mount", itemID = 163574, name = "Chewed-On Reins of the Terrified Pack Mule" },
}
local _bloodfeaster = {
    { type = "mount", itemID = 163575, name = "Reins of a Tamed Bloodfeaster" },
}
local _goldenmane = {
    { type = "mount", itemID = 163573, name = "Goldenmane's Reins" },
}

-- TWW "Isle of Dorn" Crackling Shard - shared drop table (17 rares, â‰¥1% drop rate)
-- 10x Crackling Shard -> Storm Vessel -> defeat Alunira -> Alunira mount
-- Try count stored on mount so mount UI shows attempts (tryCountReflectsTo).
local _cracklingShard = {
    { type = "item", itemID = 224025, name = "Crackling Shard", repeatable = true,
      yields = {
          { type = "mount", itemID = 223270, name = "Alunira" },
      },
      tryCountReflectsTo = { type = "mount", itemID = 223270, name = "Alunira" },
    },
}

-- 10 / 25 player, Normal and Heroic: the Encounter Journal does not list these mounts for Raid Finder.
local _legacyRaidNoLFR = { 3, 4, 5, 6 }

-- Vault of Archavon and its anniversary event: AllowableRace gives each faction its own item.
local _blackWarMammoths = {
    { type = "mount", itemID = 43959, name = "Reins of the Grand Black War Mammoth", mountID = 286, faction = "Alliance" },
    { type = "mount", itemID = 44083, name = "Reins of the Grand Black War Mammoth", mountID = 287, faction = "Horde" },
}

-- Darkflame Cleft final boss (Wick's Lead); npc 210798 journal / 210797 alternate template
local _wicksLeadDarkness = {
    { type = "mount", itemID = 225548, name = "Wick's Lead" },
}

-- Stonevault final boss (Malfunctioning Mechsuit -> Stonevault Mechsuit quest mount)
local _stonevaultMechsuit = {
    { type = "item", itemID = 226683, name = "Malfunctioning Mechsuit", repeatable = false,
      questStarters = {
          { type = "mount", itemID = 221765, name = "Stonevault Mechsuit", mountID = 2119 },
      },
      tryCountReflectsTo = { type = "mount", itemID = 221765, name = "Stonevault Mechsuit", mountID = 2119 },
    },
}

-- Operation: Mechagon (Mythic megadungeon) — HK-8 mount; no dedicated Mythic HK-8 kill statistic in DB2.
local _mechagonPeacekeeper = {
    { type = "mount", itemID = 168826, name = "Mechagon Peacekeeper" },
}

-- Dawn of the Infinite (Mythic megadungeon) — Deios mount; no DotI Mythic Deios kill statistic in DB2.
-- The item turns into one unlearned dungeon mount (AllTheThings), so it has no journal entry itself.
local _quantumCourser = {
    { type = "item", itemID = 208216, name = "Reins of the Quantum Courser", repeatable = true,
      yields = {
          { type = "mount", itemID = 68823, name = "Armored Razzashi Raptor" },
          { type = "mount", itemID = 186638, name = "Cartel Master's Gearglider" },
          { type = "mount", itemID = 13335, name = "Deathcharger's Reins" },
          { type = "mount", itemID = 181819, name = "Marrowfang's Reins" },
          { type = "mount", itemID = 168826, name = "Mechagon Peacekeeper" },
          { type = "mount", itemID = 142236, name = "Midnight's Eternal Reins" },
          { type = "mount", itemID = 159921, name = "Mummified Raptor Skull" },
          { type = "mount", itemID = 44151, name = "Reins of the Blue Proto-Drake" },
          { type = "mount", itemID = 63040, name = "Reins of the Drake of the North Wind" },
          { type = "mount", itemID = 133543, name = "Reins of the Infinite Timereaver" },
          { type = "mount", itemID = 32768, name = "Reins of the Raven Lord" },
          { type = "mount", itemID = 63043, name = "Reins of the Vitreous Stone Drake" },
          { type = "mount", itemID = 159842, name = "Sharkbait's Favorite Crackers" },
          { type = "mount", itemID = 35513, name = "Swift White Hawkstrider" },
          { type = "mount", itemID = 68824, name = "Swift Zulian Panther" },
          { type = "mount", itemID = 160829, name = "Underrot Crawg Harness" },
      },
    },
}

-- Return to Karazhan secret boss (loot-miss only; no per-boss kill statistic).
local _smolderingEmberWyrm = {
    { type = "mount", itemID = 142552, name = "Smoldering Ember Wyrm" },
}

-- BfA Mythic dungeon mount bosses (Statistics-backed kill counters).
local _sharkbaitCrackers = {
    { type = "mount", itemID = 159842, name = "Sharkbait's Favorite Crackers" },
}
local _underrotCrawg = {
    { type = "mount", itemID = 160829, name = "Underrot Crawg Harness" },
}
local _mummifiedRaptor = {
    { type = "mount", itemID = 159921, name = "Mummified Raptor Skull" },
}

-- Shadowlands Mythic dungeon mount bosses (Statistics-backed kill counters).
local _marrowfang = {
    { type = "mount", itemID = 181819, name = "Marrowfang's Reins" },
}
local _cartelGlider = {
    { type = "mount", itemID = 186638, name = "Cartel Master's Gearglider" },
}

-- TWW 11.1 "Undermine" Miscellaneous Mechanica - shared drop table
-- Currency item used to purchase mounts (25 each) and pets from vendors in Undermine
local _miscMechanica = {
    { type = "item", itemID = 234741, name = "Miscellaneous Mechanica", repeatable = true,
      yields = {
          -- Mounts (Skedgit Cinderbangs vendor, 25 Mechanica each)
          { type = "mount", itemID = 229941, name = "Innovation Investigator" },
          { type = "mount", itemID = 229952, name = "Asset Advocator" },
          { type = "mount", itemID = 229954, name = "Margin Manipulator" },
          -- Pets (Ditty Fuzeboy vendor, 5-10 Mechanica each)
          { type = "pet", itemID = 232840, name = "Mechagopher" },
          { type = "pet", itemID = 232841, name = "Professor Punch" },
          { type = "pet", itemID = 232842, name = "Crimson Mechasaur" },
          { type = "pet", itemID = 232846, name = "Steamwheedle Flunkie" },
          { type = "pet", itemID = 232849, name = "Venture Companyman" },
          { type = "pet", itemID = 232850, name = "Blackwater Kegmover" },
      },
    },
}

-- MIDNIGHT 12.0 "Zone Rare" mounts - shared drop tables
-- Any rare in the zone can drop these mounts (daily lockout per rare)

-- Quel'Thalas (Eversong Woods / Ghostlands) - 2 mounts from any zone rare
local _quelThalasRareMounts = {
    { type = "mount", itemID = 257156, name = "Cerulean Hawkstrider" },
    { type = "mount", itemID = 257147, name = "Cobalt Dragonhawk" },
}

-- Zul'Aman - 2 mounts from any zone rare
-- NOTE: Ancestral War Bear (257223) — Honored Warrior's Cache (obj 613727); guaranteed puzzle reward, not tracked.
-- NOTE: Hexed Vilefeather Eagle (257444) — Abandoned Ritual Skull (obj 539047); guaranteed, not tracked.
local _zulAmanRareMounts = {
    { type = "mount", itemID = 257152, name = "Amani Sharptalon" },
    { type = "mount", itemID = 257200, name = "Escaped Witherbark Pango" },
}

-- Harandar - 2 mounts from any zone rare
-- NOTE: Ruddy Sporeglider (252017) — Peculiar Cauldron (obj 614483); guaranteed puzzle reward, not tracked.
-- NOTE: Untainted Grove Crawler (256423) — Sporespawned Cache (obj 615963); guaranteed, not tracked.
local _harandarRareMounts = {
    { type = "mount", itemID = 246735, name = "Rootstalker Grimlynx" },
    { type = "mount", itemID = 252012, name = "Vibrant Petalwing" },
}

-- Voidstorm - 2 mounts from any zone rare
-- NOTE: Reins of the Insatiable Shredclaw (257446) — Final Clutch of Predaxas (obj 605169); guaranteed puzzle reward, not tracked.
local _voidstormRareMounts = {
    { type = "mount", itemID = 257085, name = "Augmented Stormray" },
    { type = "mount", itemID = 260635, name = "Sanguine Harrower" },
}

-- MIDNIGHT 12.1 "The Coiled Isle" - 2 mounts from any zone rare
-- SourceText (Mount DB2 12.1.0): "Drop: The Coiled Isle Rare Creatures" for both.
local _coiledIsleRareMounts = {
    { type = "mount", itemID = 276549, name = "Topaz Skyfang", mountID = 3051 },
    { type = "mount", itemID = 276803, name = "Ruby Writhe", mountID = 3061 },
}

-- MIDNIGHT 12.0 Fishing mount chain:
-- Nether-Warped Egg -> Nether-Swept Drake (mount; item 260916 = "Nether-Swept Drake" in-game).
-- Drop source: direct fishing loot (bobber/pool) in ALL main Midnight zones.
-- Verified against community fishing-zone datasets:
--   Eversong Woods (2395), Harandar (2413), Zul'Aman (2437), Voidstorm (2405), Slayer's Rise (2444).
--
-- Sub-zone coverage relies on CollectFishingDropsForZone()'s parent-map-chain walker, so every
-- sub-zone must actually chain into a listed map. Checked against UiMap.db2 on build 12.1.0.69299:
--   Silvermoon City   2393 -> 2395  reached
--   The Den           2576 -> 2413  reached
--   Atal'Aman         2536 -> 2437  reached
--   Slayer's Rise     2444 -> 2405  reached (also listed explicitly)
--   Isle of Quel'Danas 2424 -> 2537  NOT reached: its parent is the Quel'Thalas region map, not
--   Arcantina          2541 -> 2537  NOT reached: same — 2537 carries no fishing entry.
-- Those last two were assumed covered and were not; both are listed explicitly below instead.
--
-- The Coiled Isle (2512 -> 2537) and Vaults of Atal'Utek (2509 -> 2512) are deliberately absent:
-- patch 12.1 fishing rewards there are vendor (Coiled Filament) or questline unlocks, not RNG drops,
-- so there is no try-counter target. Add 2512 here if a random-drop collectible is confirmed.
-- NOTE: Patient Treasure chests that spawn while fishing are world objects (GameObject), NOT fishing loot.
-- ClassifyLootSession skips GameObject-only sources without IsFishingLoot(); ProcessFishingLoot requires
-- API/bobber/cast evidence so mob loot and containers in Midnight zones do not inflate Nether-Warped Egg tries.
local _netherWarpedEgg = {
    { type = "item", itemID = 268730, name = "Nether-Warped Egg",
      yields = {
          { type = "mount", itemID = 260916, name = "Nether-Swept Drake" },
      },
      tryCountReflectsTo = { type = "mount", itemID = 260916, name = "Nether-Swept Drake" },
      -- Oceanic Vortex (Voidstorm fishing pool, Wowhead object=524813): the egg is not on its loot
      -- table, so a vortex cast is not an attempt. Wowhead search listing 2026-10-09; the object page
      -- itself is region-blocked here — confirm the pool's GameObject id from a live loot source GUID.
      excludeFishingPoolObjectIDs = { [524813] = true },
    },
}

-- NOTE: Additional Midnight mounts NOT tracked (vendor/achievement rewards):
-- - Amani Blessed Bear (257219) - Renown 17 vendor (Amani Tribe)
-- - Blessed Amani Burrower (257197) - Abundance Event vendor (1600 Unalloyed Abundance)
-- - Amani Sunfeather (250782) - Abundance Event vendor (1600 Unalloyed Abundance)
-- - Crimson Silvermoon Hawkstrider (257154) - Renown 17 vendor (Silvermoon Court)
-- - Fiery Dragonhawk (257142) - Renown 19 vendor (Silvermoon Court)
-- - Fierce Grimlynx (246734) - Renown 16 vendor (Hara'ti)
-- - Cerulean Sporeglider (252014) - Renown 19 vendor (Hara'ti)
-- - Prowling Shredclaw (257447) - Exalted vendor (Slayer's Duellum)
-- - Frenzied Shredclaw (257448) - Exalted vendor (Slayer's Duellum)
-- - Tenebrous Harrower (260887) - Glory of the Midnight Raider meta-achievement
--
-- MIDNIGHT 12.1 mounts NOT tracked (no drop/try count — vendor, renown, achievement, PvP, quest):
-- - Indigo Coiled Horror (3060) / Violet-Backed Skyfang (3054) - Jan'sari the Watchful, Renown 17 / 19
-- - Sea-Dwelling Isle Serpent (3019) - Second Mate Sluggs vendor (Coiled Isle)
-- - Caustic Venomfang - Skull of Er'inye vendor (Vaults of Atal'Utek)
-- - Corroded Soul Crusher - Telemancer Astrandis vendor (Silvermoon City)
-- - Auriferous Venomfang (3023) - "Treasures of the Coiled Isle" achievement
-- - Venomous Coiler ("Assault the Vault"), Emerald Skyfang ("Pro Poison Patroller")
-- - Crimson Venomfang - "Glory of the Venomous Raider" meta-achievement
-- - Breath of Blight / Breath of Ruin - M+ Season 2 achievements
-- - Venomous Gladiator's Goredrake, Vicious Lightbloom Boar (H/A) - PvP Season 2
-- - Spirit of Tok'jara - "The Innocent Essence" quest chain (guaranteed)
-- - Preyhunter's Fury - Construct V'anore (Silvermoon City, Prey system)

ns.CollectibleSourceDB = {
    version = "12.1.0",
    lastUpdated = "2026-08-12",
    sourceSchemaVersion = 1,
    sourceTypes = {
        "instance_boss", -- npcID + drops
        "world_rare",    -- npcID + drops
        "npc",           -- npcID + drops
        "object",        -- objectID + drops (chests/world objects)
        "container",     -- containerItemID + drops
        "fishing",       -- mapID/mapIDs + drops
        "zone_drop",     -- mapID/mapIDs + drops + raresOnly
        "encounter",     -- encounterID + npcIDs
        "encounter_name",-- encounterName + npcIDs
        "lockout_quest", -- npcID + questID/questIDs
    },
    --- Instance boss: after ENCOUNTER_END synthetic kill, scan loot slots for tracked itemIDs *before*
    --- GUID/object resolution (secret GUID chests, personal loot). One rule = one bossNpcID gate.
    --- Fields: templateInstanceID = GetInstanceInfo()[8]; instanceType = "raid"|"party"; difficultyIDs = {16,...};
    --- bossNpcID = journal NPC id matching npcDropDB; encounterJournalID optional fallback when encounterDB has no row.
    instanceBossSlotOutcomeRules = {
        { templateInstanceID = 2450, instanceType = "raid", difficultyIDs = { 16 }, bossNpcID = 175732, encounterJournalID = 2435 }, -- Sylvanas — SoD Mythic
    },
    --- Drops that roll on EVERY boss kill at a difficulty, whatever the boss npcID / encounterID.
    --- One attempt per successful ENCOUNTER_END whose difficulty matches dropDifficulty
    --- (Fns.ProcessAnyBossDifficultyMiss). Inside a matching difficulty this lane owns the miss, so the
    --- per-npc rows for the same item only detect the find (no second +1 for the same kill).
    --- Fields: the usual drop fields (type, itemID, name) + dropDifficulty and/or difficultyIDs.
    anyBossDifficultyDrops = {
        -- warcraft.wiki.gg/wiki/Reins_of_the_Infinite_Timereaver: random drop from bosses in
        -- Timewalking dungeons and raids (difficultyID 24 / 33 / 151).
        { type = "mount", itemID = 133543, name = "Reins of the Infinite Timereaver", dropDifficulty = "Timewalking" },
    },
    -- Single source of truth for new entries. Add here only; see header "HOW TO ADD".
    sources = {
        {
            sourceType = "fishing",
            -- Eversong, Harandar, Zul'Aman, Voidstorm, Slayer's Rise, plus the two sub-zones whose
            -- UiMap parent is the region map (2537) and so never reach a listed entry on their own.
            mapIDs = { 2395, 2413, 2437, 2405, 2444, 2424, 2541 },
            drops = _netherWarpedEgg,
        },

        -- MIDNIGHT 12.0 — Daily lockout quests for zone rares
        -- Each rare can be looted once per day; quest flag resets on daily reset.

        -- Eversong Woods / Quel'Thalas (A Bloody Song) — 15 rares
        { sourceType = "lockout_quest", npcID = 246332, questID = 91280 },  -- Warden of Weeds
        { sourceType = "lockout_quest", npcID = 246633, questID = 91315 },  -- Harried Hawkstrider
        { sourceType = "lockout_quest", npcID = 240129, questID = 92392 },  -- Overfester Hydra
        { sourceType = "lockout_quest", npcID = 250582, questID = 92366 },  -- Bloated Snapdragon
        { sourceType = "lockout_quest", npcID = 250719, questID = 92391 },  -- Cre'van
        { sourceType = "lockout_quest", npcID = 250683, questID = 92389 },  -- Coralfang
        { sourceType = "lockout_quest", npcID = 250754, questID = 92393 },  -- Lady Liminus
        { sourceType = "lockout_quest", npcID = 250876, questID = 92409 },  -- Terrinor
        { sourceType = "lockout_quest", npcID = 250841, questID = 92404 },  -- Bad Zed
        { sourceType = "lockout_quest", npcID = 250780, questID = 92395 },  -- Waverly
        { sourceType = "lockout_quest", npcID = 250826, questID = 92403 },  -- Banuran
        { sourceType = "lockout_quest", npcID = 250806, questID = 92399 },  -- Lost Guardian
        { sourceType = "lockout_quest", npcID = 255302, questID = 93550 },  -- Duskburn
        { sourceType = "lockout_quest", npcID = 255329, questID = 93555 },  -- Malfunctioning Construct
        { sourceType = "lockout_quest", npcID = 255348, questID = 93561 },  -- Dame Bloodshed

        -- Zul'Aman / Atal'Aman (Tallest Tree in the Forest) — 15 rares
        { sourceType = "lockout_quest", npcID = 242023, questID = 89569 },  -- Necrohexxer Raz'ka
        { sourceType = "lockout_quest", npcID = 242024, questID = 89570 },  -- The Snapping Scourge
        { sourceType = "lockout_quest", npcID = 242025, questID = 89571 },  -- Skullcrusher Harak
        { sourceType = "lockout_quest", npcID = 242026, questID = 89572 },  -- Elder Oaktalon
        { sourceType = "lockout_quest", npcID = 242027, questID = 89573 },  -- Depthborn Eelamental
        { sourceType = "lockout_quest", npcID = 242028, questID = 89575 },  -- Lightwood Borer
        { sourceType = "lockout_quest", npcID = 242031, questID = 89578 },  -- Spinefrill
        { sourceType = "lockout_quest", npcID = 242032, questID = 89579 },  -- Oophaga
        { sourceType = "lockout_quest", npcID = 242033, questID = 89580 },  -- Tiny Vermin
        { sourceType = "lockout_quest", npcID = 242034, questID = 89581 },  -- Voidtouched Crustacean
        { sourceType = "lockout_quest", npcID = 242035, questID = 89583 },  -- The Devouring Invader
        { sourceType = "lockout_quest", npcID = 245691, questID = 91072 },  -- The Decaying Diamondback
        { sourceType = "lockout_quest", npcID = 245692, questID = 91073 },  -- Ash'an the Empowered
        { sourceType = "lockout_quest", npcID = 245975, questID = 91174 },  -- Mrrlokk
        { sourceType = "lockout_quest", npcID = 247976, questID = 91634 },  -- Poacher Rav'ik (Atal'Aman)

        -- Harandar (Leaf None Behind) — 15 rares (Aln'sharan quest ID unknown)
        { sourceType = "lockout_quest", npcID = 248741, questID = 91832 },  -- Rhazul
        { sourceType = "lockout_quest", npcID = 249844, questID = 92137 },  -- Chironex
        { sourceType = "lockout_quest", npcID = 249849, questID = 92142 },  -- Ha'kalawe
        { sourceType = "lockout_quest", npcID = 249902, questID = 92148 },  -- Tallcap the Truthspreader
        { sourceType = "lockout_quest", npcID = 249962, questID = 92154 },  -- Queen Lashtongue
        { sourceType = "lockout_quest", npcID = 249997, questID = 92161 },  -- Chlorokyll
        { sourceType = "lockout_quest", npcID = 250086, questID = 92168 },  -- Stumpy
        { sourceType = "lockout_quest", npcID = 250180, questID = 92170 },  -- Serrasa
        { sourceType = "lockout_quest", npcID = 250226, questID = 92172 },  -- Mindrot
        { sourceType = "lockout_quest", npcID = 250231, questID = 92176 },  -- Dracaena
        { sourceType = "lockout_quest", npcID = 250246, questID = 92183 },  -- Treetop
        { sourceType = "lockout_quest", npcID = 250317, questID = 92190 },  -- Oro'ohna
        { sourceType = "lockout_quest", npcID = 250321, questID = 92191 },  -- Pterrock
        { sourceType = "lockout_quest", npcID = 250347, questID = 92193 },  -- Ahl'ua'huhi
        { sourceType = "lockout_quest", npcID = 250358, questID = 92194 },  -- Annulus the Worldshaker

        -- Voidstorm / Slayer's Rise (The Ultimate Predator) — 14 rares
        { sourceType = "lockout_quest", npcID = 238498, questID = 91050 },  -- Territorial Voidscythe
        { sourceType = "lockout_quest", npcID = 241443, questID = 91048 },  -- Tremora
        { sourceType = "lockout_quest", npcID = 244272, questID = 90805 },  -- Sundereth the Caller
        { sourceType = "lockout_quest", npcID = 245044, questID = 91051 },  -- Nightbrood
        { sourceType = "lockout_quest", npcID = 245182, questID = 91047 },  -- Eruundi (Slayer's Rise)
        { sourceType = "lockout_quest", npcID = 256770, questID = 93884 },  -- Bilemaw the Gluttonous
        { sourceType = "lockout_quest", npcID = 256808, questID = 93895 },  -- Ravengerus
        { sourceType = "lockout_quest", npcID = 256821, questID = 93896 },  -- Far'thana the Mad
        { sourceType = "lockout_quest", npcID = 256922, questID = 93966 },  -- Screammaxa the Matriarch
        { sourceType = "lockout_quest", npcID = 256923, questID = 93946 },  -- Bane of the Vilebloods
        { sourceType = "lockout_quest", npcID = 256924, questID = 93944 },  -- Aeonelle Blackstar
        { sourceType = "lockout_quest", npcID = 256925, questID = 93947 },  -- Lotus Darkblossom
        { sourceType = "lockout_quest", npcID = 256926, questID = 93934 },  -- Queen o' War
        { sourceType = "lockout_quest", npcID = 257027, questID = 93953 },  -- Rakshur the Bonegrinder (Slayer's Rise)

        -- Arcantina / Slayer's Rise — additional rares (gear-only drops)
        { sourceType = "lockout_quest", npcID = 248791, questID = 94459 },  -- Voidseer Orivane
        { sourceType = "lockout_quest", npcID = 248459, questID = 94458 },  -- The Many-Broken
        { sourceType = "lockout_quest", npcID = 248700, questID = 94462 },  -- Abysslick
        { sourceType = "lockout_quest", npcID = 248068, questID = 94460 },  -- Nullspiral
        { sourceType = "lockout_quest", npcID = 248823, questID = 94463 },  -- Blackcore
        -- Faction variants of one rare (shared quest). These two do drop the Voidstorm mounts.
        { sourceType = "lockout_quest", npcID = 257199, questID = 94461 },  -- Hardin Steellock (Horde)
        { sourceType = "lockout_quest", npcID = 257231, questID = 94461 },  -- Gar'chak Skullcleave (Alliance)
        { sourceType = "world_rare", npcID = 257199, drops = _voidstormRareMounts },
        { sourceType = "world_rare", npcID = 257231, drops = _voidstormRareMounts },

        -- MIDNIGHT 12.1 — The Coiled Isle daily rares ("Coiled to Strike").
        -- npcIDs + tracking questIDs from zarillion/handynotes-plugins coiled_isles.lua (2026-08-18);
        -- 11 of 12 npcIDs independently matched on Wowhead. Garsecg is HandyNotes-sourced only.
        { sourceType = "lockout_quest", npcID = 264854, questID = 96491 },  -- Farthik the Plunderer
        { sourceType = "lockout_quest", npcID = 268049, questID = 97112 },  -- Siltmouth
        { sourceType = "lockout_quest", npcID = 268090, questID = 97122 },  -- Kari'zah the Forgotten
        { sourceType = "lockout_quest", npcID = 265237, questID = 96456 },  -- Lockjaw
        { sourceType = "lockout_quest", npcID = 265262, questID = 96464 },  -- Hisstara
        { sourceType = "lockout_quest", npcID = 263456, questID = 96030 },  -- Szarith the Fanged (The Underbelly)
        { sourceType = "lockout_quest", npcID = 258916, questID = 94856 },  -- Garsecg
        { sourceType = "lockout_quest", npcID = 258920, questID = 94860 },  -- Nar'zira (Tomb of the Lost Priest)
        { sourceType = "lockout_quest", npcID = 257906, questID = 94619 },  -- Coin-Eye Skully
        { sourceType = "lockout_quest", npcID = 256631, questID = 93829 },  -- Big Mon
        { sourceType = "lockout_quest", npcID = 261109, questID = 95447 },  -- Sss'alik
        { sourceType = "lockout_quest", npcID = 261142, questID = 95452 },  -- Destra
        -- MIDNIGHT 12.1 — Cursed Surge rotating bosses (same HandyNotes source).
        { sourceType = "lockout_quest", npcID = 255088, questID = 93718 },  -- Looming Mutagenitor
        { sourceType = "lockout_quest", npcID = 257863, questID = 93676 },  -- Vassti, the Exalted Broodmother
        { sourceType = "lockout_quest", npcID = 258254, questID = 93715 },  -- Ss'akrithos
        { sourceType = "lockout_quest", npcID = 255927, questID = 93722 },  -- Venom Lancer Ori'kassi
        { sourceType = "lockout_quest", npcID = 255087, questID = 93673 },  -- Malformed Leviathan

        -- Isle of Quel'Danas — 2 rares (gear-only drops)
        { sourceType = "lockout_quest", npcID = 252465, questID = 95011 },  -- Tarhu the Ransacker
        { sourceType = "lockout_quest", npcID = 239864, questID = 95010 },  -- Dripping Shadow

        -- World Bosses — weekly lockout (via world quest)
        { sourceType = "lockout_quest", npcID = 244762, questID = 92560 },  -- Lu'ashal (Eversong Woods)
        { sourceType = "lockout_quest", npcID = 244424, questID = 92123 },  -- Cragpine (Zul'Aman)
        { sourceType = "lockout_quest", npcID = 249776, questID = 92034 },  -- Thorm'belan (Harandar)
        { sourceType = "lockout_quest", npcID = 248864, questID = 92636 },  -- Predaxas (Voidstorm)

        -- World Rares
        { sourceType = "world_rare", npcID = 180978,
          -- Hirukon (Zereth Mortis, summoned via Aurelid Lure from Strange Goop)
          drops = { { type = "mount", itemID = 187676, name = "Deepstar Polyp", guaranteed = true } },
        },

        -- Game Objects (chests / post-boss caches)
        -- INTENTIONAL DUPLICATE mount itemIDs vs npcs: many raids put loot on a
        -- GameObject chest while the boss NPC row drives statistics/encounter context.
        -- WotLK
        { sourceType = "object", objectID = 193905,  -- Alexstrasza's Gift (Eye of Eternity - post-Malygos chest, 10)
          drops = {
              { type = "mount", itemID = 43952, name = "Reins of the Azure Drake" },
              { type = "mount", itemID = 43953, name = "Reins of the Blue Drake" },
          },
        },
        -- Cataclysm
        { sourceType = "object", objectID = 210220,  -- Elementium Fragment (Dragon Soul - post-Deathwing chest)
          drops = {
              { type = "mount", itemID = 77067, name = "Reins of the Blazing Drake", difficultyIDs = _legacyRaidNoLFR },
              { type = "mount", itemID = 77069, name = "Life-Binder's Handmaiden", dropDifficulty = "Heroic" },
          },
        },
        -- MoP
        { sourceType = "object", objectID = 214383,  -- Cache of Pure Energy (Mogu'shan Vaults - post-Elegon chest)
          drops = { { type = "mount", itemID = 87777, name = "Reins of the Astral Cloud Serpent" } },
          difficultyIDs = _legacyRaidNoLFR,
        },
        -- Shadowlands
        { sourceType = "object", objectID = 369898,  -- Domination-Etched Treasure Cache (Sanctum of Domination, post-Sylvanas)
          -- Chest spawns on every difficulty; the mount is Mythic-only.
          drops = { { type = "mount", itemID = 186642, name = "Vengeance's Reins", dropDifficulty = "Mythic" } },
        },
        -- Dragonflight
        { sourceType = "object", objectID = 376587,  -- Expedition Scout's Pack (Dragon Isles - rare event)
          drops = { { type = "mount", itemID = 192764, name = "Verdant Skitterfly" } },
        },
        -- TWW 11.1 - Undermine
        { sourceType = "object", objectID = 469857,  -- Overflowing Dumpster (Undermine) — dumpster diving
          drops = { _miscMechanica[1] },
        },

        -- Fishing
        -- Global (any expansion zone fishing pool)
        { sourceType = "fishing", mapID = 0,
          drops = { { type = "mount", itemID = 46109, name = "Sea Turtle" } },
        },
        -- Dalaran and its sewers (Crystalsong; map 126 is not a child of 125)
        { sourceType = "fishing", mapIDs = { 125, 126 },
          drops = { { type = "pet", itemID = 43698, name = "Giant Sewer Rat" } },
        },
        -- Argus zones (Legion 7.3) - Pond Nettle (BoE but one-time learn)
        { sourceType = "fishing", mapIDs = { 885, 830, 882 },  -- Antoran Wastes, Krokuun, Mac'Aree
          drops = { { type = "mount", itemID = 152912, name = "Pond Nettle" } },
        },
        -- BfA zones - Great Sea Ray (BoE)
        { sourceType = "fishing",
          mapIDs = { 896, 895, 942, 862, 863, 864, 1462 },  -- Drustvar, Tiragarde Sound, Stormsong Valley, Zuldazar, Nazmir, Vol'dun, Mechagon Island
          drops = { { type = "mount", itemID = 163131, name = "Great Sea Ray" } },
        },
        -- Zereth Mortis (Shadowlands 9.2) - Strange Goop (BoE, extremely rare ~0.04%)
        -- Fishing material for Deepstar Aurelid mount via Hirukon summon chain.
        { sourceType = "fishing", mapID = 1970,
          drops = { { type = "item", itemID = 187662, name = "Strange Goop", repeatable = true,
                      yields = { { type = "mount", itemID = 187676, name = "Deepstar Polyp" } } } },
        },

        -- Containers
        -- WotLK
        { sourceType = "container", containerItemID = 39883,  -- Mysterious Egg (The Oracles, Sholazar Basin)
          drops = { { type = "mount", itemID = 44707, name = "Reins of the Green Proto-Drake" } },
        },
        { sourceType = "container", containerItemID = 44751,  -- Hyldnir Spoils (Storm Peaks daily)
          drops = { { type = "mount", itemID = 43962, name = "Reins of the White Polar Bear" } },
        },
        { sourceType = "container", containerItemID = 69903,  -- Hyldnir Spoils (alternate ID)
          drops = { { type = "mount", itemID = 43962, name = "Reins of the White Polar Bear" } },
        },
        -- WoD Garrison Invasion Bags
        { sourceType = "container", containerItemID = 116980,  -- Gold Strongbox (Garrison Invasion Gold)
          drops = {
              { type = "mount", itemID = 116779, name = "Garn Steelmaw" },
              { type = "mount", itemID = 116673, name = "Giant Coldsnout" },
              { type = "mount", itemID = 116663, name = "Shadowhide Pearltusk" },
              { type = "mount", itemID = 116786, name = "Smoky Direwolf" },
          },
        },
        { sourceType = "container", containerItemID = 122163,  -- Platinum Strongbox (Garrison Invasion Platinum)
          drops = {
              { type = "mount", itemID = 116779, name = "Garn Steelmaw" },
              { type = "mount", itemID = 116673, name = "Giant Coldsnout" },
              { type = "mount", itemID = 116663, name = "Shadowhide Pearltusk" },
              { type = "mount", itemID = 116786, name = "Smoky Direwolf" },
          },
        },
        -- Legion Paragon Caches (Broken Isles)
        { sourceType = "container", containerItemID = 152102,  -- Court of Farondis Paragon Cache (Azsuna)
          drops = { { type = "mount", itemID = 147806, name = "Cloudwing Hippogryph" } },
        },
        { sourceType = "container", containerItemID = 152104,  -- Highmountain Tribe Paragon Cache
          drops = { { type = "mount", itemID = 147807, name = "Highmountain Elderhorn" } },
        },
        { sourceType = "container", containerItemID = 152103,  -- Dreamweavers Paragon Cache (Val'sharah)
          drops = { { type = "mount", itemID = 147804, name = "Wild Dreamrunner" } },
        },
        { sourceType = "container", containerItemID = 152105,  -- Nightfallen Paragon Cache (Suramar)
          drops = { { type = "mount", itemID = 143764, name = "Leywoven Flying Carpet" } },
        },
        { sourceType = "container", containerItemID = 152106,  -- Valarjar Paragon Cache (Stormheim)
          drops = { { type = "mount", itemID = 147805, name = "Valarjar Stormwing" } },
        },
        -- Legion Paragon Caches (Argus)
        { sourceType = "container", containerItemID = 152923,  -- Army of the Light Supply Cache
          drops = {
              { type = "mount", itemID = 153044, name = "Avenging Felcrusher" },
              { type = "mount", itemID = 153043, name = "Blessed Felcrusher" },
              { type = "mount", itemID = 153042, name = "Glorious Felcrusher" },
          },
        },
        -- Legion Cracked Fel-Spotted Egg (Argus panthara rares)
        { sourceType = "container", containerItemID = 153191,  -- Cracked Fel-Spotted Egg
          drops = {
              { type = "mount", itemID = 152840, name = "Scintillating Mana Ray" },
              { type = "mount", itemID = 152841, name = "Felglow Mana Ray" },
              { type = "mount", itemID = 152843, name = "Darkspore Mana Ray" },
              { type = "mount", itemID = 152842, name = "Vibrant Mana Ray" },
          },
        },
        -- BfA Containers
        { sourceType = "container", containerItemID = 169940,  -- Nazjatar Royal Snapdragon container
          drops = { { type = "mount", itemID = 169198, name = "Royal Snapdragon" } },
        },
        { sourceType = "container", containerItemID = 169939,  -- Nazjatar Royal Snapdragon container (alt)
          drops = { { type = "mount", itemID = 169198, name = "Royal Snapdragon" } },
        },
        -- Shadowlands Containers
        { sourceType = "container", containerItemID = 186650,  -- Maw supply container (9.1)
          drops = {
              { type = "mount", itemID = 186649, name = "Fierce Razorwing" },
              { type = "mount", itemID = 186644, name = "Beryl Shardhide" },
          },
        },
        { sourceType = "container", containerItemID = 187029,  -- Death's Advance supply container
          drops = { { type = "mount", itemID = 186657, name = "Soulbound Gloomcharger's Reins" } },
        },
        { sourceType = "container", containerItemID = 187028,  -- Korthia supply container
          drops = { { type = "mount", itemID = 186641, name = "Tamed Mauler Harness" } },
        },
        { sourceType = "container", containerItemID = 185992,  -- Assault supply container
          drops = { { type = "mount", itemID = 186103, name = "Undying Darkhound's Harness" } },
        },
        { sourceType = "container", containerItemID = 185991,  -- Assault supply container (alt)
          drops = { { type = "mount", itemID = 186000, name = "Legsplitter War Harness" } },
        },
        { sourceType = "container", containerItemID = 185990,  -- Assault supply container (Revendreth)
          drops = { { type = "mount", itemID = 185996, name = "Harvester's Dredwing Saddle" } },
        },
        { sourceType = "container", containerItemID = 180646,  -- Maldraxxus Slime container
          drops = { { type = "mount", itemID = 182081, name = "Reins of the Colossal Slaughterclaw" } },
        },
        { sourceType = "container", containerItemID = 180649,  -- Ardenweald Ardenmoth container
          drops = { { type = "mount", itemID = 183800, name = "Amber Ardenmoth" } },
        },
        { sourceType = "container", containerItemID = 184158,  -- Necroray container (Maldraxxus)
          drops = {
              { type = "mount", itemID = 184160, name = "Bulbous Necroray" },
              { type = "mount", itemID = 184162, name = "Pestilent Necroray" },
              { type = "mount", itemID = 184161, name = "Infested Necroray" },
          },
        },
        -- Dragonflight Containers
        { sourceType = "container", containerItemID = 200468,  -- Plainswalker Bearer container
          drops = { { type = "mount", itemID = 192791, name = "Plainswalker Bearer" } },
        },
        -- TWW Containers
        { sourceType = "container", containerItemID = 228741,  -- Dauntless Imperial Lynx bag (Hallowfall)
          drops = { { type = "mount", itemID = 223318, name = "Dauntless Imperial Lynx" } },
        },
        { sourceType = "container", containerItemID = 232465,  -- Bronze Goblin Waveshredder container (Undermine)
          drops = { { type = "mount", itemID = 233064, name = "Bronze Goblin Waveshredder" } },
        },
        { sourceType = "container", containerItemID = 233557,  -- Personalized Goblin S.C.R.A.P.per container (Undermine)
          drops = { { type = "mount", itemID = 229949, name = "Personalized Goblin S.C.R.A.P.per" } },
        },
        { sourceType = "container", containerItemID = 237132,  -- Bilgewater Bombardier container (Undermine)
          drops = { { type = "mount", itemID = 229957, name = "Bilgewater Bombardier" } },
        },
        { sourceType = "container", containerItemID = 237135,  -- Blackwater Bonecrusher container (Undermine)
          drops = { { type = "mount", itemID = 229937, name = "Blackwater Bonecrusher" } },
        },
        { sourceType = "container", containerItemID = 237133,  -- Venture Co-ordinator container (Undermine)
          drops = { { type = "mount", itemID = 229951, name = "Venture Co-ordinator" } },
        },
        { sourceType = "container", containerItemID = 237134,  -- Steamwheedle Supplier container (Undermine)
          drops = { { type = "mount", itemID = 229943, name = "Steamwheedle Supplier" } },
        },
        { sourceType = "container", containerItemID = 245611,  -- Curious Slateback container (Karesh)
          drops = { { type = "mount", itemID = 242734, name = "Curious Slateback" } },
        },
        { sourceType = "container", containerItemID = 239546,  -- Shadowbound Leash (Void-Scarred Lynx) container (Hallowfall 11.1.5)
          drops = { { type = "mount", itemID = 239563, name = "Shadowbound Leash" } },
        },
        -- Midnight 12.0 Paragon / Event Caches
        { sourceType = "container", containerItemID = 267299,  -- Slayer's Duellum Trove (Voidstorm paragon cache)
          drops = { { type = "mount", itemID = 257176, name = "Duskbrute Harrower" } },
        },
        { sourceType = "container", containerItemID = 260940,  -- Victorious Stormarion Pinnacle Cache (Midnight Season 1)
          drops = {
              { type = "mount", itemID = 257180, name = "Reins of the Contained Stormarion Defender" },
              { type = "pet",   itemID = 265030, name = "Kai" },
          },
        },
        { sourceType = "container", containerItemID = 268485,  -- Victorious Stormarion Pinnacle Cache (Midnight Preseason)
          drops = {
              { type = "mount", itemID = 257180, name = "Reins of the Contained Stormarion Defender" },
              { type = "pet",   itemID = 265030, name = "Kai" },
          },
        },
        { sourceType = "container", containerItemID = 279526,  -- Victorious Stormarion Pinnacle Cache (Midnight Season 2)
          drops = {
              { type = "mount", itemID = 257180, name = "Reins of the Contained Stormarion Defender" },
              { type = "pet",   itemID = 265030, name = "Kai" },
          },
        },
        { sourceType = "container", containerItemID = 260979,  -- Victorious Stormarion Cache (blue/uncommon weekly)
          drops = {
              { type = "mount", itemID = 257180, name = "Reins of the Contained Stormarion Defender" },
              { type = "pet",   itemID = 265030, name = "Kai" },
          },
        },
        -- Holiday Containers
        -- Holiday boss mounts drop from these container items, NOT from boss corpse loot.
        -- Players receive the container once per day via LFG, open from bags → ProcessContainerLoot.
        { sourceType = "container", containerItemID = 54537,  -- Heart-Shaped Box (Love is in the Air)
          drops = {
              { type = "mount", itemID = 50250,  name = "X-45 Heartbreaker" },
              { type = "mount", itemID = 235658, name = "Spring Butterfly" },
          },
        },
        { sourceType = "container", containerItemID = 209024,  -- Loot-Filled Pumpkin (Hallow's End - modern retail)
          drops = {
              { type = "mount", itemID = 37012,  name = "The Horseman's Reins" },
              { type = "mount", itemID = 247721, name = "The Headless Horseman's Ghoulish Charger" },
          },
        },
        { sourceType = "container", containerItemID = 54516,  -- Loot-Filled Pumpkin (Hallow's End - legacy item ID, gone before the Ghoulish Charger existed)
          drops = { { type = "mount", itemID = 37012,  name = "The Horseman's Reins" } },
        },
        { sourceType = "container", containerItemID = 117393,  -- Keg-Shaped Treasure Chest (Brewfest - modern retail)
          drops = {
              { type = "mount", itemID = 37828,  name = "Great Brewfest Kodo" },
              { type = "mount", itemID = 33977,  name = "Swift Brewfest Ram" },
              { type = "mount", itemID = 248761, name = "Brewfest Bomber" },
          },
        },
        { sourceType = "container", containerItemID = 54535,  -- Keg-Shaped Treasure Chest (Brewfest - legacy item ID)
          drops = {
              { type = "mount", itemID = 37828,  name = "Great Brewfest Kodo" },
              { type = "mount", itemID = 33977,  name = "Swift Brewfest Ram" },
              { type = "mount", itemID = 248761, name = "Brewfest Bomber" },
          },
        },
        { sourceType = "container", containerItemID = 117394,  -- Satchel of Chilled Goods (Midsummer - Ahune daily)
          drops = {
              { type = "mount", itemID = 275464, name = "Sun Festival's Painted Roc" },
          },
        },

        -- Zone Drops
        -- TWW: Isle of Dorn — Crackling Shard (any killable mob in zone, <1% for normals)
        -- 17 rares with ≥1% are also in npcs section for specific tracking.
        -- hostileOnly=true: tooltip only shows on attackable units (excludes friendly NPCs/vendors)
        { sourceType = "zone_drop", mapID = 2248, hostileOnly = true,
          drops = _cracklingShard,  -- Isle of Dorn (uiMapID)
        },
        -- MIDNIGHT 12.0 - Zone Rare Mounts (any RARE in zone, daily lockout per rare)
        -- raresOnly=true: tooltip only on rare/elite/worldboss classification
        -- hostileOnly=true: also require UnitCanAttack (excludes Restoration Stones etc. that use Creature tooltip + rare vignette)
        -- Quel'Thalas region (Cerulean Hawkstrider, Cobalt Dragonhawk)
        { sourceType = "zone_drop", mapIDs = { 2393, 2395 }, raresOnly = true, hostileOnly = true,
          drops = _quelThalasRareMounts,  -- Silvermoon, Eversong Woods (the client text names no other zone)
        },
        -- Harandar (Rootstalker Grimlynx, Vibrant Petalwing)
        { sourceType = "zone_drop", mapIDs = { 2413, 2576 }, raresOnly = true, hostileOnly = true,
          drops = _harandarRareMounts,  -- Harandar, The Den
        },
        -- Zul'Aman (Amani Sharptalon, Escaped Witherbark Pango)
        { sourceType = "zone_drop", mapIDs = { 2437, 2536 }, raresOnly = true, hostileOnly = true,
          drops = _zulAmanRareMounts,  -- Zul'Aman, Atal'Aman
        },
        -- Voidstorm (Augmented Stormray, Sanguine Harrower)
        { sourceType = "zone_drop", mapIDs = { 2405 }, raresOnly = true, hostileOnly = true,
          drops = _voidstormRareMounts,  -- Voidstorm; Slayer's Rise is its child map
        },
        -- MIDNIGHT 12.1 - The Coiled Isle (Topaz Skyfang, Ruby Writhe)
        { sourceType = "zone_drop", mapIDs = { 2512, 2509, 2613, 2642 }, raresOnly = true, hostileOnly = true,
          drops = _coiledIsleRareMounts,  -- Coiled Isle, Vaults of Atal'Utek, The Underbelly, Tomb of the Lost Priest
        },

        -- NPCs / Instance Bosses / World Rares

        -- CLASSIC
        { sourceType = "instance_boss", npcID = 10440,  -- Baron Rivendare (Stratholme)
          drops = { { type = "mount", itemID = 13335, name = "Deathcharger's Reins" } },
          statisticIds = { 1097 },
        },
        { sourceType = "instance_boss", npcID = 45412,  -- Lord Aurius Rivendare (the retail Stratholme boss)
          drops = { { type = "mount", itemID = 13335, name = "Deathcharger's Reins" } },
          statisticIds = { 1097 },
        },
        { sourceType = "encounter", encounterID = 484, npcIDs = { 10440, 45412 } },
        -- Original (vanilla) Zul'Gurub, as WoW Forever runs it. Retail ZG is the Cataclysm rebuild
        -- (rows below: Mandokir 52151, Kilnara 52059), so these only load on Forever.
        -- warcraft.wiki.gg: item 19872 <- Bloodlord Mandokir 11382, item 19902 <- High Priest Thekal 14509.
        { sourceType = "instance_boss", npcID = 11382, foreverOnly = true,  -- Bloodlord Mandokir (ZG, vanilla)
          drops = { { type = "mount", itemID = 19872, name = "Swift Razzashi Raptor" } },
        },
        { sourceType = "instance_boss", npcID = 14509, foreverOnly = true,  -- High Priest Thekal (ZG, vanilla)
          drops = { { type = "mount", itemID = 19902, name = "Swift Zulian Tiger" } },
        },
        -- AQ40 Trash Mobs (2026-12-25: IDs and names per Rarity; Wowhead lists ten droppers too)
        { sourceType = "npc", npcID = 15246, drops = _qirajiCrystals },  -- Qiraji Mindslayer
        { sourceType = "npc", npcID = 15247, drops = _qirajiCrystals },  -- Qiraji Brainwasher
        { sourceType = "npc", npcID = 15249, drops = _qirajiCrystals },  -- Qiraji Lasher
        { sourceType = "npc", npcID = 15250, drops = _qirajiCrystals },  -- Qiraji Slayer
        { sourceType = "npc", npcID = 15252, drops = _qirajiCrystals },  -- Qiraji Champion
        { sourceType = "npc", npcID = 15262, drops = _qirajiCrystals },  -- Obsidian Eradicator
        { sourceType = "npc", npcID = 15264, drops = _qirajiCrystals },  -- Anubisath Sentinel
        { sourceType = "npc", npcID = 15277, drops = _qirajiCrystals },  -- Anubisath Defender
        { sourceType = "npc", npcID = 15311, drops = _qirajiCrystals },  -- Anubisath Warder
        { sourceType = "npc", npcID = 15312, drops = _qirajiCrystals },  -- Obsidian Nullifier

        -- THE BURNING CRUSADE
        { sourceType = "instance_boss", npcID = 16152,  -- Attumen the Huntsman (Karazhan)
          drops = { { type = "mount", itemID = 30480, name = "Fiery Warhorse's Reins" } },
        },
        { sourceType = "instance_boss", npcID = 19622,  -- Kael'thas Sunstrider (Tempest Keep: The Eye)
          drops = { { type = "mount", itemID = 32458, name = "Ashes of Al'ar" } },
          statisticIds = { 1088 },
        },
        { sourceType = "instance_boss", npcID = 24664,  -- Kael'thas Sunstrider (Magister's Terrace)
          drops = { { type = "mount", itemID = 35513, name = "Swift White Hawkstrider" } },
          -- Heroic and Timewalking (journal tables 12.1.7, difficulties 2 and 24).
          -- No statisticIds: 1082 also counts Normal kills, which cannot drop the mount.
          dropDifficulty = "Heroic/Timewalking",
        },
        { sourceType = "instance_boss", npcID = 23035,  -- Anzu (Sethekk Halls Heroic)
          drops = { { type = "mount", itemID = 32768, name = "Reins of the Raven Lord" } },
          dropDifficulty = "Heroic",
        },

        -- WRATH OF THE LICH KING
        { sourceType = "instance_boss", npcID = 26693,  -- Skadi the Ruthless (Utgarde Pinnacle)
          drops = { { type = "mount", itemID = 44151, name = "Reins of the Blue Proto-Drake" } },
          dropDifficulty = "Heroic/Timewalking",  -- journal tables 12.1.7: difficulties 2 and 24
        },
        { sourceType = "instance_boss", npcID = 174062,  -- Skadi the Ruthless (Utgarde Pinnacle - Timewalking)
          drops = { { type = "mount", itemID = 44151, name = "Reins of the Blue Proto-Drake" } },
          dropDifficulty = "Heroic/Timewalking",
        },
        { sourceType = "instance_boss", npcID = 28859,  -- Malygos (Eye of Eternity)
          drops = {
              { type = "mount", itemID = 43953, name = "Reins of the Blue Drake" },
              { type = "mount", itemID = 43952, name = "Reins of the Azure Drake" },
          },
          statisticIds = { 1391, 1394 },
        },
        { sourceType = "instance_boss", npcID = 28860,  -- Sartharion (Obsidian Sanctum 3D)
          drops = {
              { type = "mount", itemID = 43986, name = "Reins of the Black Drake", dropDifficulty = "10N", statisticIds = { 1392 } },
              { type = "mount", itemID = 43954, name = "Reins of the Twilight Drake", dropDifficulty = "25N", statisticIds = { 1393 } },
          },
        },
        { sourceType = "instance_boss", npcID = 33288,  -- Yogg-Saron (Ulduar 0-Light)
          drops = { { type = "mount", itemID = 45693, name = "Mimiron's Head" } },
          statisticIds = { 2869, 2883 },
        },
        { sourceType = "instance_boss", npcID = 10184,  -- Onyxia (Onyxia's Lair)
          drops = { { type = "mount", itemID = 49636, name = "Reins of the Onyxian Drake" } },
          statisticIds = { 1098 },
        },
        { sourceType = "instance_boss", npcID = 36597,  -- The Lich King (ICC 25H)
          drops = { { type = "mount", itemID = 50818, name = "Invincible's Reins" } },
          statisticIds = { 4688 },
          dropDifficulty = "25H",
        },
        -- Vault of Archavon bosses (one mammoth per faction)
        { sourceType = "instance_boss", npcID = 31125,  -- Archavon the Stone Watcher
          drops = _blackWarMammoths,
          statisticIds = { 1753, 1754 },
        },
        { sourceType = "instance_boss", npcID = 33993,  -- Emalon the Storm Watcher
          drops = _blackWarMammoths,
          statisticIds = { 3236, 2870 },
        },
        { sourceType = "instance_boss", npcID = 35013,  -- Koralon the Flame Watcher
          drops = _blackWarMammoths,
          statisticIds = { 4074, 4075 },
        },
        { sourceType = "instance_boss", npcID = 38433,  -- Toravon the Ice Watcher
          drops = _blackWarMammoths,
          statisticIds = { 4657, 4658 },
        },

        -- CATACLYSM
        { sourceType = "instance_boss", npcID = 43873,  -- Altairus (Vortex Pinnacle)
          drops = { { type = "mount", itemID = 63040, name = "Reins of the Drake of the North Wind" } },
        },
        { sourceType = "instance_boss", npcID = 43214,  -- Slabhide (The Stonecore) - ALL DIFFICULTIES
          drops = { { type = "mount", itemID = 63043, name = "Reins of the Vitreous Stone Drake" } },
          difficultyIDs = { 1, 2, 24 },
        },
        { sourceType = "instance_boss", npcID = 46753,  -- Al'Akir (Throne of the Four Winds)
          drops = { { type = "mount", itemID = 63041, name = "Reins of the Drake of the South Wind" } },
          statisticIds = { 5576, 5577 },
        },
        { sourceType = "instance_boss", npcID = 52151,  -- Bloodlord Mandokir (Zul'Gurub)
          drops = { { type = "mount", itemID = 68823, name = "Armored Razzashi Raptor" } },
          dropDifficulty = "Heroic",
        },
        { sourceType = "instance_boss", npcID = 52059,  -- High Priestess Kilnara (Zul'Gurub)
          drops = { { type = "mount", itemID = 68824, name = "Swift Zulian Panther" } },
          dropDifficulty = "Heroic",
        },
        { sourceType = "instance_boss", npcID = 55294,  -- Ultraxion (Dragon Soul) - all but Raid Finder
          drops = { { type = "mount", itemID = 78919, name = "Experiment 12-B" } },
          statisticIds = { 6161, 6162 },
          difficultyIDs = _legacyRaidNoLFR,
        },
        { sourceType = "instance_boss", npcID = 52530,  -- Alysrazor (Firelands)
          drops = { { type = "mount", itemID = 71665, name = "Flametalon of Alysrazor" } },
          statisticIds = { 5970, 5971 },
        },
        { sourceType = "instance_boss", npcID = 52409,  -- Ragnaros (Firelands) - ALL DIFFICULTIES
          drops = { { type = "mount", itemID = 69224, name = "Smoldering Egg of Millagazor" } },
          statisticIds = { 5976, 5977 },
        },
        { sourceType = "instance_boss", npcID = 56173,  -- Madness of Deathwing (Dragon Soul)
          drops = {
              { type = "mount", itemID = 77067, name = "Reins of the Blazing Drake", difficultyIDs = _legacyRaidNoLFR },
              { type = "mount", itemID = 77069, name = "Life-Binder's Handmaiden", dropDifficulty = "Heroic",
                statisticIds = { 6168 } },  -- Heroic kills only; 6167 counts Normal
          },
          statisticIds = { 6167, 6168 },
        },

        -- MISTS OF PANDARIA
        -- World Bosses
        { sourceType = "world_rare", npcID = 60491,  -- Sha of Anger (Kun-Lai Summit)
          drops = { { type = "mount", itemID = 87771, name = "Reins of the Heavenly Onyx Cloud Serpent" } },
          statisticIds = { 6989 },
        },
        { sourceType = "world_rare", npcID = 62346,  -- Galleon (Valley of the Four Winds)
          drops = { { type = "mount", itemID = 89783, name = "Son of Galleon's Saddle" } },
          statisticIds = { 6990 },
        },
        { sourceType = "world_rare", npcID = 69099,  -- Nalak (Isle of Thunder)
          drops = { { type = "mount", itemID = 95057, name = "Reins of the Thundering Cobalt Cloud Serpent" } },
          statisticIds = { 8146 },
        },
        { sourceType = "world_rare", npcID = 69161,  -- Oondasta (Isle of Giants)
          drops = { { type = "mount", itemID = 94228, name = "Reins of the Cobalt Primordial Direhorn" } },
          statisticIds = { 8147 },
        },
        { sourceType = "world_rare", npcID = 73167,  -- Huolon (Timeless Isle)
          drops = { { type = "mount", itemID = 104269, name = "Reins of the Thundering Onyx Cloud Serpent" } },
        },
        -- Zandalari Warbringers (3 colors from 3 NPC variants)
        { sourceType = "world_rare", npcID = 69841,  -- Zandalari Warbringer (Amber)
          drops = { { type = "mount", itemID = 94230, name = "Reins of the Amber Primordial Direhorn" } },
        },
        { sourceType = "world_rare", npcID = 69842,  -- Zandalari Warbringer (Jade)
          drops = { { type = "mount", itemID = 94231, name = "Reins of the Jade Primordial Direhorn" } },
        },
        { sourceType = "world_rare", npcID = 69769,  -- Zandalari Warbringer (Slate)
          drops = { { type = "mount", itemID = 94229, name = "Reins of the Slate Primordial Direhorn" } },
        },
        -- Raid Bosses
        { sourceType = "instance_boss", npcID = 60410,  -- Elegon (Mogu'shan Vaults)
          drops = { { type = "mount", itemID = 87777, name = "Reins of the Astral Cloud Serpent" } },
          statisticIds = { 6797, 6798, 7924, 7923 },
          difficultyIDs = _legacyRaidNoLFR,
        },
        { sourceType = "instance_boss", npcID = 68476,  -- Horridon (Throne of Thunder)
          drops = { { type = "mount", itemID = 93666, name = "Spawn of Horridon" } },
          statisticIds = { 8151, 8149, 8152, 8150 },
          difficultyIDs = _legacyRaidNoLFR,
        },
        { sourceType = "instance_boss", npcID = 69712,  -- Ji-Kun (Throne of Thunder)
          drops = { { type = "mount", itemID = 95059, name = "Clutch of Ji-Kun" } },
          statisticIds = { 8171, 8169, 8172, 8170 },
          difficultyIDs = _legacyRaidNoLFR,
        },
        { sourceType = "instance_boss", npcID = 71865,  -- Garrosh Hellscream (Siege of Orgrimmar Mythic)
          drops = { { type = "mount", itemID = 104253, name = "Kor'kron Juggernaut" } },
          statisticIds = { 8638, 8637 },
          dropDifficulty = "Mythic",
        },

        -- Encounter ID → NPC(s) mappings (DungeonEncounter.ID)
        -- Every instance_boss/legacyNpc that fires ENCOUNTER_END needs an entry here.
        -- The Burning Crusade
        { sourceType = "encounter", encounterID = 652,  npcIDs = { 16152 } },              -- Attumen the Huntsman (Karazhan)
        { sourceType = "encounter", encounterID = 733,  npcIDs = { 19622 } },              -- Kael'thas (The Eye)
        { sourceType = "encounter", encounterID = 1894, npcIDs = { 24664 } },              -- Kael'thas (Magisters' Terrace)
        { sourceType = "encounter", encounterID = 1904, npcIDs = { 23035 } },              -- Anzu (Sethekk Halls)
        -- Wrath of the Lich King
        { sourceType = "encounter", encounterID = 2029, npcIDs = { 26693, 174062 } },      -- Skadi the Ruthless (Utgarde Pinnacle + TW)
        { sourceType = "encounter", encounterID = 1126, npcIDs = { 31125 } },              -- Archavon
        { sourceType = "encounter", encounterID = 1127, npcIDs = { 33993 } },              -- Emalon
        { sourceType = "encounter", encounterID = 1128, npcIDs = { 35013 } },              -- Koralon
        { sourceType = "encounter", encounterID = 1129, npcIDs = { 38433 } },              -- Toravon
        { sourceType = "encounter", encounterID = 1094, npcIDs = { 28859 } },              -- Malygos
        { sourceType = "encounter", encounterID = 1090, npcIDs = { 28860 } },              -- Sartharion
        { sourceType = "encounter", encounterID = 1084, npcIDs = { 10184 } },              -- Onyxia
        { sourceType = "encounter", encounterID = 1143, npcIDs = { 33288 } },              -- Yogg-Saron
        { sourceType = "encounter", encounterID = 1106, npcIDs = { 36597 } },              -- The Lich King
        -- Cataclysm
        { sourceType = "encounter", encounterID = 1041, npcIDs = { 43873 } },              -- Altairus (Vortex Pinnacle)
        { sourceType = "encounter", encounterID = 1059, npcIDs = { 43214 } },              -- Slabhide (The Stonecore)
        { sourceType = "encounter", encounterID = 1034, npcIDs = { 46753 } },              -- Al'Akir (Throne of the Four Winds)
        { sourceType = "encounter", encounterID = 1179, npcIDs = { 52151 } },              -- Bloodlord Mandokir (Zul'Gurub)
        { sourceType = "encounter", encounterID = 1180, npcIDs = { 52059 } },              -- High Priestess Kilnara (Zul'Gurub)
        { sourceType = "encounter", encounterID = 1206, npcIDs = { 52530 } },              -- Alysrazor (Firelands)
        { sourceType = "encounter", encounterID = 1203, npcIDs = { 52409 } },              -- Ragnaros (Firelands)
        { sourceType = "encounter", encounterID = 1297, npcIDs = { 55294 } },              -- Ultraxion (Dragon Soul)
        { sourceType = "encounter", encounterID = 1299, npcIDs = { 56173 } },              -- Madness of Deathwing (Dragon Soul)
        -- Mists of Pandaria
        { sourceType = "encounter", encounterID = 1500, npcIDs = { 60410 } },              -- Elegon
        { sourceType = "encounter", encounterID = 1575, npcIDs = { 68476 } },              -- Horridon
        { sourceType = "encounter", encounterID = 1573, npcIDs = { 69712 } },              -- Ji-Kun
        { sourceType = "encounter", encounterID = 1623, npcIDs = { 71865 } },              -- Garrosh Hellscream
        { sourceType = "encounter", encounterID = 1704, npcIDs = { 77325 } },              -- Blackhand
        { sourceType = "encounter", encounterID = 1799, npcIDs = { 91331 } },              -- Archimonde
        -- Legion
        { sourceType = "encounter", encounterID = 1960, npcIDs = { 114262 } },             -- Attumen (Return to Karazhan)
        { sourceType = "instance_boss", npcID = 114895,  -- Nightbane (Return to Karazhan Mythic)
          drops = _smolderingEmberWyrm,
          dropDifficulty = "Mythic",
        },
        { sourceType = "encounter", encounterID = 2031, npcIDs = { 114895 } },             -- Nightbane (Return to Karazhan)
        { sourceType = "encounter", encounterID = 1866, npcIDs = { 105503, 104154, 111022 } }, -- Gul'dan
        { sourceType = "encounter", encounterID = 2037, npcIDs = { 115767 } },             -- Mistress Sassz'ine
        { sourceType = "encounter", encounterID = 2074, npcIDs = { 126915, 126916 } },     -- Felhounds of Sargeras
        { sourceType = "encounter", encounterID = 2092, npcIDs = { 130352 } },             -- Argus the Unmaker
        -- Battle for Azeroth
        { sourceType = "instance_boss", npcID = 155157,  -- HK-8 (Operation: Mechagon Mythic megadungeon)
          drops = _mechagonPeacekeeper,
          dropDifficulty = "Mythic", difficultyIDs = { 23 },
        },
        { sourceType = "instance_boss", npcID = 150190,  -- HK-8 alternate creature template
          drops = _mechagonPeacekeeper,
          dropDifficulty = "Mythic", difficultyIDs = { 23 },
        },
        { sourceType = "encounter", encounterID = 2291, npcIDs = { 155157, 150190 } },     -- HK-8 Aerial Oppression Unit
        -- Chrono-Lord Deios (Dawn of the Infinite Mythic). 199000: AllTheThings + Rarity, 209892: warcraft.wiki.gg.
        { sourceType = "instance_boss", npcID = 199000, drops = _quantumCourser, dropDifficulty = "Mythic", difficultyIDs = { 23 } },
        { sourceType = "instance_boss", npcID = 209892, drops = _quantumCourser, dropDifficulty = "Mythic", difficultyIDs = { 23 } },
        { sourceType = "encounter", encounterID = 2673, npcIDs = { 199000, 209892 } },
        { sourceType = "instance_boss", npcID = 126983,  -- Harlan Sweete (Freehold Mythic)
          drops = _sharkbaitCrackers,
          statisticIds = { 12752 },
          dropDifficulty = "Mythic",
        },
        { sourceType = "instance_boss", npcID = 133007,  -- Unbound Abomination (The Underrot Mythic)
          drops = _underrotCrawg,
          statisticIds = { 12745 },
          dropDifficulty = "Mythic",
        },
        { sourceType = "instance_boss", npcID = 136160,  -- King Dazar (Kings' Rest Mythic)
          drops = _mummifiedRaptor,
          statisticIds = { 12763 },
          dropDifficulty = "Mythic", difficultyIDs = { 23, 8 },  -- client text: also Challenger's Cache
        },
        { sourceType = "encounter", encounterID = 2096, npcIDs = { 126983 } },             -- Harlan Sweete
        { sourceType = "encounter", encounterID = 2123, npcIDs = { 133007 } },             -- Unbound Abomination
        { sourceType = "encounter", encounterID = 2143, npcIDs = { 136160 } },             -- King Dazar
        { sourceType = "encounter", encounterID = 2276, npcIDs = { 144796 } },             -- Mekkatorque
        { sourceType = "encounter", encounterID = 2281, npcIDs = { 165396 } },             -- Lady Jaina Proudmoore
        { sourceType = "encounter", encounterID = 2344, npcIDs = { 158041 } },             -- N'Zoth the Corruptor
        { sourceType = "encounter", encounterID = 2390, npcIDs = { 162693 } },             -- Nalthor the Rimebinder
        { sourceType = "instance_boss", npcID = 162693,  -- Nalthor the Rimebinder (Necrotic Wake Mythic)
          drops = _marrowfang,
          statisticIds = { 14404 },
          dropDifficulty = "Mythic",
        },
        { sourceType = "instance_boss", npcID = 180863,  -- So'leah (Tazavesh, the Veiled Market)
          -- Tazavesh was a Mythic-only megadungeon in Shadowlands, but since it entered the M+ rotation
          -- it also runs on Heroic ("In Heroic and Mythic+ modes, Tazavesh is split into two instances"
          -- -- warcraft.wiki.gg). The old "Mythic" gate made FilterDropsByDifficulty drop every Heroic
          -- kill. Array form lists both so the [WN-Drops] line can show them and green the one you are
          -- in; M+ resolves to the "Mythic" label via isChallengeMode.
          dropDifficulty = { "Heroic", "Mythic" },
          -- No statisticIds: 15177 is the achievement for finishing the dungeon, not a kill counter. The
          -- kill statistic 15168 points at this encounter (2442, client tables 12.1.7), but it was "--"
          -- in-game after finished runs, so every kill is counted live and does not depend on it.
          drops = _cartelGlider,
        },
        { sourceType = "encounter", encounterID = 2442, npcIDs = { 180863 } },             -- So'leah
        { sourceType = "encounter", encounterID = 2429, npcIDs = { 178738 } },             -- The Nine
        { sourceType = "encounter", encounterID = 2435, npcIDs = { 175732 } },             -- Sylvanas Windrunner
        { sourceType = "encounter", encounterID = 2537, npcIDs = { 180990 } },             -- The Jailer
        { sourceType = "encounter", encounterID = 2607, npcIDs = { 189492 } },             -- Raszageth
        { sourceType = "encounter", encounterID = 2685, npcIDs = { 201791 } },             -- Scalecommander Sarkareth
        { sourceType = "encounter", encounterID = 2677, npcIDs = { 204931 } },             -- Fyrakk
        { sourceType = "instance_boss", npcID = 210798,  -- The Darkness (Darkflame Cleft)
          drops = _wicksLeadDarkness,
          statisticIds = { 20484 },  -- The Darkness kills (Mythic Darkflame Cleft); DB2 12.0.1.65617
          dropDifficulty = "Mythic",
        },
        { sourceType = "instance_boss", npcID = 210797,  -- Same boss, alternate creature template
          drops = _wicksLeadDarkness,
          statisticIds = { 20484 },
          dropDifficulty = "Mythic",
        },
        { sourceType = "encounter", encounterID = 2788, npcIDs = { 210798, 210797 } },     -- The Darkness (Darkflame Cleft)
        { sourceType = "instance_boss", npcID = 213119,  -- Void Speaker Eirich (The Stonevault)
          drops = _stonevaultMechsuit,
          statisticIds = { 40722 },  -- Void Speaker Eirich kills (Mythic Stonevault); DB2 12.0.1
          dropDifficulty = "Mythic",
        },
        { sourceType = "encounter", encounterID = 2883, npcIDs = { 213119 } },             -- Void Speaker Eirich
        { sourceType = "encounter", encounterID = 2922, npcIDs = { 218370 } },             -- Queen Ansurek
        { sourceType = "encounter", encounterID = 3016, npcIDs = { 241526 } },             -- Chrome King Gallywix
        { sourceType = "encounter", encounterID = 3059, npcIDs = { 231636 } },             -- Restless Heart (Windrunner Spire)
        { sourceType = "encounter", encounterID = 3074, npcIDs = { 231865 } },             -- Degentrius (Magisters' Terrace)
        { sourceType = "encounter", encounterID = 3183, npcIDs = { 214650 } },             -- Midnight Falls (March on Quel'Danas)

        -- MIDNIGHT 12.1 (Curse of Ula'tek) — Season 2 boss mount drops.
        -- IDs from wago.tools DB2 12.1.0: Mount, ItemSparse, Creature, DungeonEncounter, Achievement.
        -- encounterIDs below are DungeonEncounterIDs (ENCOUNTER_END payload; JE: Ula'tek 2895, Zul'jan 2880).
        -- npcIDs verified in-game (12.1 instance creature rows are absent from client Creature.db2,
        -- so these came from /dump UnitGUID("target") on the live bosses).
        { sourceType = "instance_boss", npcID = 268956,  -- Ula'tek (The Venomous Abyss, final boss)
          drops = { { type = "mount", itemID = 275658, name = "Primeval Skyfriend", mountID = 3030, repeatable = false } },
          statisticIds = { 63569 },  -- Ula'tek kills (Mythic The Venomous Abyss); DB2 12.1.0
          dropDifficulty = "Mythic",  -- Mount SourceText: "Location: Ula'tek (Mythic)"
          difficultyIDs = { 16 },     -- Mythic raid only
        },
        -- 3492 is the DungeonEncounterID (what ENCOUNTER_END delivers); JournalEncounter is 2895.
        -- 253512 is the Creature.db2 row warcraft.wiki.gg lists for Ula'tek; 268956 came from a live
        -- /dump. Both are kept until a fresh in-game GUID dump settles which one the encounter uses.
        { sourceType = "encounter", encounterID = 3492, npcIDs = { 268956, 253512 } },     -- Ula'tek (The Venomous Abyss)
        -- Nek'zali the Soulcoiler (The Venomous Abyss, first boss; DE 3470 / JE 2888).
        -- npcID 253563 from Wowhead (wowhead.com/ptr/npc=253563); pet verified in BattlePetSpecies
        -- DB2 12.1.0.69382 (species 5125, SourceText "Drop: Nek'zali the Soulcoiler"). Kill
        -- statistics 63533/63534/63535/63536 (LFR/N/H/M) from Achievement.db2; no difficulty gate
        -- because the pet SourceText carries none.
        { sourceType = "instance_boss", npcID = 253563,
          drops = { { type = "pet", itemID = 280305, name = "Soulcoil Remnant" } },
          statisticIds = { 63533, 63534, 63535, 63536 },
        },
        { sourceType = "encounter", encounterID = 3470, npcIDs = { 253563 } },             -- Nek'zali the Soulcoiler
        { sourceType = "encounter_name", encounterName = "Nek'zali the Soulcoiler", npcIDs = { 253563 } },
        { sourceType = "instance_boss", npcID = 253512,  -- Ula'tek (wiki Creature.db2 row; mirror of 268956)
          drops = { { type = "mount", itemID = 275658, name = "Primeval Skyfriend", mountID = 3030, repeatable = false } },
          statisticIds = { 63569 },
          dropDifficulty = "Mythic",
          difficultyIDs = { 16 },
        },
        { sourceType = "instance_boss", npcID = 259447,  -- Zul'jan (Altar of Fangs, final boss)
          -- Item 279208 teaches the same mount but is not the boss drop; only 276804 is tracked.
          drops = { { type = "mount", itemID = 276804, name = "The Writhing Brood", mountID = 3058, repeatable = false } },
          statisticIds = { 62287 },  -- Zul'jan kills (Mythic Altar of Fangs); DB2 12.1.0
          dropDifficulty = "Mythic",  -- Mythic-only drop (62285 Normal / 62286 Heroic stats exist but do not drop)
          difficultyIDs = { 23, 8 },  -- Mythic dungeon + Mythic Keystone (M+)
        },
        { sourceType = "encounter", encounterID = 3458, npcIDs = { 259447 } },             -- Zul'jan (Altar of Fangs; DE 3458 / JE 2880)
        -- Ral'kala, Terror of the Isle — Coiled Isle public event (Prey: Curse of the Isle / Nightmare
        -- Prey mode). Spawned by burning Ossified Relics at a Haunted Brazier; loot needs the
        -- "Whispers from De Other Side" buff (Preyhunter's Journey Rank 1 + at least one relic burned).
        -- Repeatable public event, no kill statistic in Achievement.db2 → open-world loot path counts tries.
        { sourceType = "world_rare", npcID = 258928,
          drops = {
              { type = "mount", itemID = 275659, name = "Hexflame Reaver", mountID = 3031 },
              { type = "pet",   itemID = 278572, name = "Pale Hexscale" },
              { type = "toy",   itemID = 276207, name = "Preyhunter's Masquerade" },
          },
        },

        -- MIDNIGHT 12.1 — The Coiled Isle daily rares ("Coiled to Strike", shared mount loot table).
        -- npcIDs cross-verified Wowhead + zarillion/handynotes-plugins 2026-08-18 (Garsecg: HandyNotes only).
        -- Both mounts drop from every rare below; daily lockout rows live in the lockout_quest block.
        { sourceType = "world_rare", npcID = 264854, drops = _coiledIsleRareMounts },  -- Farthik the Plunderer
        { sourceType = "world_rare", npcID = 268049, drops = _coiledIsleRareMounts },  -- Siltmouth
        { sourceType = "world_rare", npcID = 268090, drops = _coiledIsleRareMounts },  -- Kari'zah the Forgotten
        { sourceType = "world_rare", npcID = 265237, drops = _coiledIsleRareMounts },  -- Lockjaw
        { sourceType = "world_rare", npcID = 265262, drops = _coiledIsleRareMounts },  -- Hisstara
        { sourceType = "world_rare", npcID = 263456, drops = _coiledIsleRareMounts },  -- Szarith the Fanged (Underbelly 2613)
        { sourceType = "world_rare", npcID = 258916, drops = _coiledIsleRareMounts },  -- Garsecg
        { sourceType = "world_rare", npcID = 258920, drops = _coiledIsleRareMounts },  -- Nar'zira (Tomb of the Lost Priest 2642)
        { sourceType = "world_rare", npcID = 257906, drops = _coiledIsleRareMounts },  -- Coin-Eye Skully
        { sourceType = "world_rare", npcID = 256631, drops = _coiledIsleRareMounts },  -- Big Mon
        { sourceType = "world_rare", npcID = 261109, drops = _coiledIsleRareMounts },  -- Sss'alik
        { sourceType = "world_rare", npcID = 261142, drops = _coiledIsleRareMounts },  -- Destra
        -- Big Mon also drops the Lil' Mon pet (BattlePetSpecies 5137, DB2 SourceText "Drop: Big Mon").
        { sourceType = "world_rare", npcID = 256631,
          drops = { { type = "pet", itemID = 280540, name = "Lil' Mon" } },
        },
        -- Cursed Surge rotating bosses ("Turn the Surge"): same shared loot table as the daily rares.
        -- HandyNotes_Midnight and SilverDragon both list Topaz Skyfang + Ruby Writhe for these five
        -- (loot_shared); the earlier Topaz-only encoding left Ruby Writhe tries uncounted on every kill.
        { sourceType = "world_rare", npcID = 255088, drops = _coiledIsleRareMounts },  -- Looming Mutagenitor
        { sourceType = "world_rare", npcID = 257863, drops = _coiledIsleRareMounts },  -- Vassti, the Exalted Broodmother
        { sourceType = "world_rare", npcID = 258254, drops = _coiledIsleRareMounts },  -- Ss'akrithos
        { sourceType = "world_rare", npcID = 255927, drops = _coiledIsleRareMounts },  -- Venom Lancer Ori'kassi
        { sourceType = "world_rare", npcID = 255087, drops = _coiledIsleRareMounts },  -- Malformed Leviathan
        -- Wriggling Venom-Soaked Satchel (Cursed Surge reward variant) contains the Vibrant Venomfang
        -- pet (BattlePetSpecies 5092, teach item 276234; container item 277137 — wago.tools 12.1.0.69382).
        { sourceType = "container", containerItemID = 277137,
          drops = { { type = "pet", itemID = 276234, name = "Vibrant Venomfang" } },
        },

        -- Encounter Name → NPC(s) mappings (GUID fallback for Midnight)
        { sourceType = "encounter_name", encounterName = "Restless Heart", npcIDs = { 231636 } },  -- Windrunner Spire
        { sourceType = "encounter_name", encounterName = "Degentrius",     npcIDs = { 231865 } },  -- Magisters' Terrace
        { sourceType = "encounter_name", encounterName = "Midnight Falls", npcIDs = { 214650 } },  -- March on Quel'Danas
        { sourceType = "encounter_name", encounterName = "Ula'tek",       npcIDs = { 268956 } },  -- The Venomous Abyss (12.1)
        { sourceType = "encounter_name", encounterName = "Zul'jan",       npcIDs = { 259447 } },  -- Altar of Fangs (12.1)
        -- Darkflame Cleft — ENCOUNTER_END encounterName is localized (Midnight 12.0 secret encounterID fallback).
        { sourceType = "encounter_name", encounterName = "The Darkness", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "Die Finsternis", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "La Oscuridad", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "Les Ténèbres", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "L'Oscurità", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "A Escuridão", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "Тьма", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "Karanlık", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "어둠의 존재", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "黑暗之主", npcIDs = { 210798, 210797 } },
        { sourceType = "encounter_name", encounterName = "無邊黑暗", npcIDs = { 210798, 210797 } },
        -- Sanctum of Domination — ENCOUNTER_END encounterName is localized; encounterID may differ in TW/reprints.
        { sourceType = "encounter_name", encounterName = "Sylvanas Windläufer", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Sylvanas Coursevent", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Sylvanas Brisaveloz", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Sylvana Correventos", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Sylvanas Ventolesto", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Сильвана Ветрокрылая", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "希尔瓦娜斯·风行者", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "希瓦娜斯‧風行者", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "실바나스 윈드러너", npcIDs = { 175732 } },
        { sourceType = "encounter_name", encounterName = "Sylvanas Rüzgarlaşan", npcIDs = { 175732 } },

        -- Lockout Quests (older content: MoP through TWW 11.2)
        -- Midnight 12.0 lockout quests are listed earlier in this sources[] block.
        -- MoP: World Bosses (weekly lockout via bonus roll quest)
        { sourceType = "lockout_quest", npcID = 60491, questID = 32099 },  -- Sha of Anger (Kun-Lai Summit)
        { sourceType = "lockout_quest", npcID = 62346, questID = 32098 },  -- Galleon (Valley of the Four Winds)
        { sourceType = "lockout_quest", npcID = 69099, questID = 32518 },  -- Nalak (Isle of Thunder)
        { sourceType = "lockout_quest", npcID = 69161, questID = 32519 },  -- Oondasta (Isle of Giants)
        -- MoP: Huolon (73167) has no entry on purpose: quest 33311 only flags "looted today"; repeat kills count.

        -- WoD: World Boss (weekly lockout)
        { sourceType = "lockout_quest", npcID = 83746, questID = 37464 },  -- Rukhmar (Spires of Arak)
        { sourceType = "lockout_quest", npcID = 87493, questID = 37464 },  -- Rukhmar (alt NPC ID)
        -- WoD: Tanaan Jungle Champions (daily lockout)
        { sourceType = "lockout_quest", npcID = 95044, questID = 39288 },  -- Terrorfist
        { sourceType = "lockout_quest", npcID = 95053, questID = 39287 },  -- Deathtalon
        { sourceType = "lockout_quest", npcID = 95054, questID = 39290 },  -- Vengeance
        { sourceType = "lockout_quest", npcID = 95056, questID = 39289 },  -- Doomroller

        -- Legion: World Bosses (biweekly lockout)
        { sourceType = "lockout_quest", npcID = 111573, questID = 43798 },  -- Kosumoth (wiki: DANGER: Kosumoth the Hungering, biweekly WQ)
        -- Legion: Argus rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 122958, questID = 49183 },  -- Blistermaw (Antoran Wastes)
        { sourceType = "lockout_quest", npcID = 126040, questID = 48809 },  -- Puscilla (Antoran Wastes)
        { sourceType = "lockout_quest", npcID = 126199, questID = 48810 },  -- Vrax'thul (Antoran Wastes)
        { sourceType = "lockout_quest", npcID = 126852, questID = 48695 },  -- Wrangler Kravos (Mac'Aree)
        { sourceType = "lockout_quest", npcID = 126867, questID = 48705 },  -- Venomtail Skyfin (Mac'Aree)
        { sourceType = "lockout_quest", npcID = 126912, questID = 48721 },  -- Skreeg the Devourer (Mac'Aree)
        { sourceType = "lockout_quest", npcID = 127288, questID = 48821 },  -- Houndmaster Kerrax (Antoran Wastes)

        -- BfA: Warfront Arathi Highlands (cycle-based lockout)
        { sourceType = "lockout_quest", npcID = 142692, questIDs = { 53091, 53517 } },  -- Nimar the Slayer
        { sourceType = "lockout_quest", npcID = 142423, questIDs = { 53014, 53518 } },  -- Overseer Krix
        { sourceType = "lockout_quest", npcID = 142437, questIDs = { 53022, 53526 } },  -- Skullripper
        { sourceType = "lockout_quest", npcID = 142709, questIDs = { 53083, 53504 } },  -- Beastrider Kama
        { sourceType = "lockout_quest", npcID = 142741, questID = 53085 },              -- Doomrider Helgrim (Alliance)
        { sourceType = "lockout_quest", npcID = 142739, questID = 53088 },              -- Knight-Captain Aldrin (Horde)
        -- BfA: Warfront Darkshore (cycle-based lockout)
        { sourceType = "lockout_quest", npcID = 148787, questIDs = { 54695, 54696 } },  -- Alash'anir
        { sourceType = "lockout_quest", npcID = 149652, questID = 54883 },              -- Agathe Wyrmwood (Alliance)
        { sourceType = "lockout_quest", npcID = 149660, questID = 54890 },              -- Blackpaw (Horde)
        { sourceType = "lockout_quest", npcID = 149655, questID = 54886 },              -- Croz Bloodrage (Alliance)
        { sourceType = "lockout_quest", npcID = 149663, questID = 54892 },              -- Shadowclaw (Horde)
        { sourceType = "lockout_quest", npcID = 148037, questID = 54431 },              -- Athil Dewfire (Horde)
        { sourceType = "lockout_quest", npcID = 147701, questID = 54277 },              -- Moxo the Beheader (Alliance)
        -- BfA 8.2: Mechagon / Nazjatar (daily lockout)
        { sourceType = "lockout_quest", npcID = 152182, questID = 55811 },  -- Rustfeather
        { sourceType = "lockout_quest", npcID = 154342, questID = 55512 },  -- Arachnoid Harvester (alt timeline)
        { sourceType = "lockout_quest", npcID = 151934, questID = 55512 },  -- Arachnoid Harvester (standard)
        { sourceType = "lockout_quest", npcID = 152290, questID = 56298 },  -- Soundless
        -- BfA 8.3: Vale of Eternal Blossoms assault rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 157466, questID = 57363 },  -- Anh-De the Loyal
        { sourceType = "lockout_quest", npcID = 157153, questID = 57344 },  -- Ha-Li
        { sourceType = "lockout_quest", npcID = 157160, questID = 57345 },  -- Houndlord Ren
        -- BfA 8.3: Uldum assault rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 157134, questID = 57259 },  -- Ishak of the Four Winds
        { sourceType = "lockout_quest", npcID = 162147, questID = 58696 },  -- Corpse Eater
        { sourceType = "lockout_quest", npcID = 157146, questID = 57273 },  -- Rotfeaster
        -- BfA: World Boss (weekly lockout via world quest)
        { sourceType = "lockout_quest", npcID = 138794, questID = 53000 },  -- Dunegorger Kraulok

        -- Shadowlands: Ardenweald rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 164107, questID = 59145 },  -- Gormtamer Tizo
        { sourceType = "lockout_quest", npcID = 164112, questID = 59157 },  -- Humon'gozz
        { sourceType = "lockout_quest", npcID = 168647, questID = 61632 },  -- Valfir the Unrelenting
        -- Shadowlands: Bastion (daily lockout)
        { sourceType = "lockout_quest", npcID = 170548, questID = 60862 },  -- Sundancer
        -- Shadowlands: Revendreth rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 166521, questID = 59869 },  -- Famu the Infinite
        { sourceType = "lockout_quest", npcID = 165290, questID = 59612 },  -- Harika the Horrid
        { sourceType = "lockout_quest", npcID = 166679, questID = 59900 },  -- Hopecrusher
        { sourceType = "lockout_quest", npcID = 160821, questID = 58259 },  -- Worldedge Gorger
        -- Shadowlands: Maldraxxus rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 162741, questID = 58872 },  -- Gieger
        { sourceType = "lockout_quest", npcID = 162586, questID = 58783 },  -- Tahonta
        { sourceType = "lockout_quest", npcID = 157309, questID = 61720 },  -- Violet Mistake
        { sourceType = "lockout_quest", npcID = 162690, questID = 58851 },  -- Nerissa Heartless
        { sourceType = "lockout_quest", npcID = 162819, questID = 58889 },  -- Warbringer Mal'Korak
        { sourceType = "lockout_quest", npcID = 162818, questID = 58889 },  -- Warbringer Mal'Korak (alt)
        { sourceType = "lockout_quest", npcID = 168147, questID = 58784 },  -- Sabriel the Bonecleaver
        { sourceType = "lockout_quest", npcID = 168148, questID = 58784 },  -- Sabriel the Bonecleaver (alt)
        -- Theater of Pain combatants (shared daily lockout)
        { sourceType = "lockout_quest", npcID = 162873, questID = 62786 },
        { sourceType = "lockout_quest", npcID = 162880, questID = 62786 },
        { sourceType = "lockout_quest", npcID = 162875, questID = 62786 },
        { sourceType = "lockout_quest", npcID = 162853, questID = 62786 },
        { sourceType = "lockout_quest", npcID = 162874, questID = 62786 },
        { sourceType = "lockout_quest", npcID = 162872, questID = 62786 },
        -- Shadowlands: Maw rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 174861, questID = 63433 },  -- Gorged Shadehound
        { sourceType = "lockout_quest", npcID = 179460, questID = 64164 },  -- Fallen Charger
        -- Shadowlands: Korthia rares (daily lockout)
        { sourceType = "lockout_quest", npcID = 179472, questID = 64246 },  -- Konthrogz the Obliterator
        { sourceType = "lockout_quest", npcID = 180160, questID = 64455 },  -- Reliwik the Defiant
        { sourceType = "lockout_quest", npcID = 179684, questID = 64233 },  -- Malbog
        { sourceType = "lockout_quest", npcID = 179985, questID = 64313 },  -- Stygian Stonecrusher
        { sourceType = "lockout_quest", npcID = 180032, questID = 64338 },  -- Wild Worldcracker
        { sourceType = "lockout_quest", npcID = 180042, questID = 64349 },  -- Fleshwing
        -- Shadowlands: Zereth Mortis (daily lockout)
        { sourceType = "lockout_quest", npcID = 180978, questID = 65548 },  -- Hirukon

        -- Dragonflight: Zaralek Cavern (daily lockout)
        { sourceType = "lockout_quest", npcID = 203625, questID = 75333 },  -- Karokta
        -- Dragonflight: Forbidden Reach rares (daily lockout, shared Ancient Salamanther mount)
        { sourceType = "lockout_quest", npcID = 200537, questID = 73095 },  -- Gahz'raxes
        { sourceType = "lockout_quest", npcID = 200579, questID = 73100 },  -- Ishyra
        { sourceType = "lockout_quest", npcID = 200584, questID = 73111 },  -- Vraken the Hunter
        { sourceType = "lockout_quest", npcID = 200600, questID = 73117 },  -- Reisa the Drowned
        { sourceType = "lockout_quest", npcID = 200610, questID = 73118 },  -- Duzalgor
        { sourceType = "lockout_quest", npcID = 200681, questID = 73150 },  -- Bonesifter Marwak
        { sourceType = "lockout_quest", npcID = 200717, questID = 73152 },  -- Galakhad
        { sourceType = "lockout_quest", npcID = 200721, questID = 73154 },  -- Grugoth the Hullcrusher
        { sourceType = "lockout_quest", npcID = 200885, questID = 73222 },  -- Lady Shaz'ra
        { sourceType = "lockout_quest", npcID = 200904, questID = 73229 },  -- Veltrax
        { sourceType = "lockout_quest", npcID = 200911, questID = 73225 },  -- Volcanakk
        { sourceType = "lockout_quest", npcID = 200956, questID = 73366 },  -- Ookbeard
        { sourceType = "lockout_quest", npcID = 200960, questID = 73367 },  -- Warden Entrix
        { sourceType = "lockout_quest", npcID = 200978, questID = 73385 },  -- Pyrachniss
        { sourceType = "lockout_quest", npcID = 201013, questID = 73409 },  -- Wyrmslayer Angvardi
        { sourceType = "lockout_quest", npcID = 201181, questID = 74283 },  -- Mad-Eye Carrey

        -- TWW: Hallowfall / Ringing Deeps (daily lockout)
        { sourceType = "lockout_quest", npcID = 207802, questID = 81763 },  -- Beledar's Spawn
        { sourceType = "lockout_quest", npcID = 220285, questID = 81633 },  -- Regurgitated Mole Reins rare
        -- TWW: Azj-Kahet (daily lockout)
        { sourceType = "lockout_quest", npcID = 216046, questID = 82289 },  -- Tka'ktath
        -- TWW 11.1: Undermine — Darkfuse Precipitant (weekly loot lockout)
        { sourceType = "lockout_quest", npcID = 231310, questID = 90492 },  -- Darkfuse Precipitant
        -- TWW 11.1: Undermine — weekly elite rares
        { sourceType = "lockout_quest", npcID = 230746, questID = 84877 },  -- Ephemeral Agent Lathyd
        { sourceType = "lockout_quest", npcID = 230793, questID = 84884 },  -- The Junk-Wall
        { sourceType = "lockout_quest", npcID = 230800, questID = 84895 },  -- Slugger the Smart
        { sourceType = "lockout_quest", npcID = 230828, questID = 84907 },  -- Chief Foreman Gutso
        { sourceType = "lockout_quest", npcID = 230840, questID = 84911 },  -- Flyboy Snooty
        -- TWW 11.1: Undermine — daily rares
        { sourceType = "lockout_quest", npcID = 230931, questID = 84917 },  -- Scrapbeak
        { sourceType = "lockout_quest", npcID = 230934, questID = 84918 },  -- Ratspit
        { sourceType = "lockout_quest", npcID = 230940, questID = 84919 },  -- Tally Doublespeak
        { sourceType = "lockout_quest", npcID = 230946, questID = 84920 },  -- V.V. Goosworth
        { sourceType = "lockout_quest", npcID = 230951, questID = 84921 },  -- Thwack
        { sourceType = "lockout_quest", npcID = 230979, questID = 84922 },  -- S.A.L.
        { sourceType = "lockout_quest", npcID = 230995, questID = 84926 },  -- Nitro
        { sourceType = "lockout_quest", npcID = 231012, questID = 84927 },  -- Candy Stickemup
        { sourceType = "lockout_quest", npcID = 231017, questID = 84928 },  -- Grimewick
        { sourceType = "lockout_quest", npcID = 231288, questID = 85004 },  -- Swigs Farsight
        -- TWW 11.2: Karesh (daily lockout)
        { sourceType = "lockout_quest", npcID = 232195, questID = 90593 },  -- Pearlescent Krolusk
        { sourceType = "lockout_quest", npcID = 234845, questID = 91293 },  -- Sthaarbs / Shartabb
        { sourceType = "world_rare", npcID = 234845,
          drops = { { type = "mount", itemID = 246160, name = "Sthaarbs's Last Lunch" } },
        },
        { sourceType = "world_rare", npcID = 232195,
          drops = { { type = "mount", itemID = 246067, name = "Pearlescent Krolusk" } },
        },
    },

    -- DEPRECATED: do not add here. Add only to sources[]. This table will be removed once fully migrated.
    legacyNpcs = {
        -- Classic/TBC/WotLK migrated to sources[].

        -- CATACLYSM

        -- Cataclysm + MoP migrated to sources[].

        -- WARLORDS OF DRAENOR

        -- World Boss
        [87493] = { -- Rukhmar (Spires of Arak) [Verified]
            { type = "mount", itemID = 116771, name = "Solar Spirehawk" },
            statisticIds = { 9279 },  -- Rukhmar kills
        },
        [83746] = { -- Rukhmar (Spires of Arak - alternate NPC ID) [Verified]
            { type = "mount", itemID = 116771, name = "Solar Spirehawk" },
            statisticIds = { 9279 },  -- Rukhmar kills
        },

        -- Tanaan Jungle Champions (drop Rattling Iron Cage -> 3 mounts)
        [95044] = { -- Deathtalon (Tanaan Jungle)
            { type = "mount", itemID = 116669, name = "Armored Razorback" },
            { type = "mount", itemID = 116658, name = "Tundra Icehoof" },
            { type = "mount", itemID = 116780, name = "Warsong Direfang" },
        },
        [95054] = { -- Terrorfist (Tanaan Jungle)
            { type = "mount", itemID = 116669, name = "Armored Razorback" },
            { type = "mount", itemID = 116658, name = "Tundra Icehoof" },
            { type = "mount", itemID = 116780, name = "Warsong Direfang" },
        },
        [95053] = { -- Vengeance (Tanaan Jungle)
            { type = "mount", itemID = 116669, name = "Armored Razorback" },
            { type = "mount", itemID = 116658, name = "Tundra Icehoof" },
            { type = "mount", itemID = 116780, name = "Warsong Direfang" },
        },
        [95056] = { -- Doomroller (Tanaan Jungle)
            { type = "mount", itemID = 116669, name = "Armored Razorback" },
            { type = "mount", itemID = 116658, name = "Tundra Icehoof" },
            { type = "mount", itemID = 116780, name = "Warsong Direfang" },
        },

        -- Raid Bosses [Verified]
        [77325] = { -- Blackhand (Blackrock Foundry Mythic)
            { type = "mount", itemID = 116660, name = "Ironhoof Destroyer" },
            statisticIds = { 9365 },  -- Blackhand kills (Mythic)
            dropDifficulty = "Mythic",
            -- NOTE: Mythic-only fiery clefthoof mount from WoD
        },
        [91331] = { -- Archimonde (Hellfire Citadel Mythic)
            { type = "mount", itemID = 123890, name = "Felsteel Annihilator" },
            statisticIds = { 10252 },  -- Archimonde kills (Mythic)
            dropDifficulty = "Mythic",
            -- NOTE: Mythic-only fel reaver mount from WoD
        },

        -- LEGION

        -- Dungeon Bosses
        [114262] = { -- Attumen the Huntsman (Return to Karazhan)
            { type = "mount", itemID = 142236, name = "Midnight's Eternal Reins" },
            dropDifficulty = "Mythic", difficultyIDs = { 23 },
        },

        -- Argus Rares [Verified]
        [126867] = { -- Venomtail Skyfin (Mac'Aree)
            { type = "mount", itemID = 152844, name = "Lambent Mana Ray" },
        },
        [126852] = { -- Wrangler Kravos (Mac'Aree)
            { type = "mount", itemID = 152814, name = "Maddened Chaosrunner" },
        },
        [126912] = { -- Skreeg the Devourer (Mac'Aree)
            { type = "mount", itemID = 152904, name = "Acid Belcher" },
        },
        [122958] = { -- Blistermaw (Antoran Wastes)
            { type = "mount", itemID = 152905, name = "Crimson Slavermaw" },
        },
        [127288] = { -- Houndmaster Kerrax (Antoran Wastes)
            { type = "mount", itemID = 152790, name = "Vile Fiend" },
        },
        [126040] = { -- Puscilla (Antoran Wastes)
            { type = "mount", itemID = 152903, name = "Biletooth Gnasher" },
        },
        [126199] = { -- Vrax'thul (Antoran Wastes)
            { type = "mount", itemID = 152903, name = "Biletooth Gnasher" },
        },

        -- Raid Bosses [Verified]
        [105503] = { -- Gul'dan (The Nighthold)
            { type = "mount", itemID = 137574, name = "Living Infernal Core", difficultyIDs = { 14, 15, 16 },
              statisticIds = { 10978, 10979, 10980 } },  -- Gul'dan kills (N, H, M)
            { type = "mount", itemID = 137575, name = "Fiendish Hellfire Core", dropDifficulty = "Mythic",
              statisticIds = { 10980 } },  -- Gul'dan kills (M only); Hellfire is Mythic-only
            -- NOTE: Living Infernal Core drops on N/H/M, Fiendish Hellfire Core is Mythic-only
        },
        [104154] = { -- Gul'dan (The Nighthold - normal form) [Verified]
            { type = "mount", itemID = 137574, name = "Living Infernal Core", difficultyIDs = { 14, 15, 16 },
              statisticIds = { 10978, 10979, 10980 } },
            { type = "mount", itemID = 137575, name = "Fiendish Hellfire Core", dropDifficulty = "Mythic",
              statisticIds = { 10980 } },
        },
        [111022] = { -- The Demon Within (The Nighthold - Mythic phase) [Verified]
            { type = "mount", itemID = 137574, name = "Living Infernal Core", difficultyIDs = { 14, 15, 16 },
              statisticIds = { 10978, 10979, 10980 } },
            { type = "mount", itemID = 137575, name = "Fiendish Hellfire Core", dropDifficulty = "Mythic",
              statisticIds = { 10980 } },
        },
        [115767] = { -- Mistress Sassz'ine (Tomb of Sargeras)
            { type = "mount", itemID = 143643, name = "Abyss Worm" },
            statisticIds = { 11893, 11894, 11895, 11896 },  -- Sassz'ine kills (LFR, N, H, M)
        },
        [126915] = { -- Felhounds of Sargeras (Antorus)
            { type = "mount", itemID = 152816, name = "Antoran Charhound" },
            statisticIds = { 12118, 11957, 11958, 11959 },  -- Felhounds kills (LFR, N, H, M)
        },
        [126916] = { -- Felhounds of Sargeras alt (Antorus)
            { type = "mount", itemID = 152816, name = "Antoran Charhound" },
            statisticIds = { 12118, 11957, 11958, 11959 },  -- Felhounds kills (LFR, N, H, M)
        },
        [130352] = { -- Argus the Unmaker (Antorus Mythic) [Verified]
            { type = "mount", itemID = 152789, name = "Shackled Ur'zul" },
            statisticIds = { 11986 },  -- Argus kills (Mythic)
            dropDifficulty = "Mythic",
            -- NOTE: Mythic-only mount, 100% drop during Legion/BfA, rare after Shadowlands
        },

        -- World Bosses
        [111573] = { -- Kosumoth the Hungering (Eye of Azshara / Broken Isles)
            { type = "mount", itemID = 138201, name = "Fathom Dweller", guaranteed = true },
            { type = "pet",   itemID = 140261, name = "Hungering Claw", guaranteed = true },
            -- NOTE: reward of world quest 43798 (mount or pet in turn, for the whole region), not a random drop.
            -- Requires attunement (activate 10 Hungering Orbs hidden across Broken Isles).
            -- Lockout quest 43798 (DANGER: Kosumoth the Hungering); NPC 111573; mount 138201 / pet 140261 (warcraft.wiki.gg).
        },

        -- BATTLE FOR AZEROTH

        -- Darkshore / BfA World Rares
        [160708] = { -- Mail Muncher (Horrific Visions)
            { type = "mount", itemID = 174653, name = "Mail Muncher" },
        },

        -- BfA Zone Drops: Captured Dune Scavenger (Vol'dun - Sethrak/Faithless mobs)
        -- Matches community BfA mount DB (21 NPC IDs)
        [128682] = _duneScavenger,  -- Faithless Defender
        [123774] = _duneScavenger,  -- Sethrak Aggressor
        [136191] = _duneScavenger,  -- Sethrak Ravager
        [134429] = _duneScavenger,  -- Faithless Ravager
        [129778] = _duneScavenger,  -- Faithless Skycaller
        [134427] = _duneScavenger,  -- Faithless Scalecaller
        [129652] = _duneScavenger,  -- Faithless Felblade
        [134560] = _duneScavenger,  -- Sethrak Fanatic
        [134103] = _duneScavenger,  -- Faithless Pillager
        [128678] = _duneScavenger,  -- Faithless Conscript
        [123773] = _duneScavenger,  -- Sethrak Warden
        [134559] = _duneScavenger,  -- Sethrak Skulker
        [123775] = _duneScavenger,  -- Sethrak Bladesman
        [128749] = _duneScavenger,  -- Faithless Tender
        [127406] = _duneScavenger,  -- Faithless Stalker
        [122746] = _duneScavenger,  -- Sethrak Overseer
        [123864] = _duneScavenger,  -- Sethrak Sandscout
        [136545] = _duneScavenger,  -- Faithless Raider
        [122782] = _duneScavenger,  -- Sethrak Skirmisher
        [123863] = _duneScavenger,  -- Sethrak Outrider

        -- BfA Zone Drops: Terrified Pack Mule (Drustvar - Hexthralled / Corlain line)
        -- Community baseline + cross-checked "dropped by" lists (duplicate display names = extra creature ids).
        [131519] = _terrifiedPackMule,  -- Hexthralled Falconer
        [131529] = _terrifiedPackMule,  -- Hexthralled Crossbowman
        [131530] = _terrifiedPackMule,  -- Hexthralled Ravager
        [131534] = _terrifiedPackMule,  -- Hexthralled Guardsman (cursed horse, Corlain)
        [131859] = _terrifiedPackMule,  -- Hexthralled Crossbowman (alt template)
        [133736] = _terrifiedPackMule,  -- Hexthralled Falconer (alt template)
        [133889] = _terrifiedPackMule,  -- Hexthralled Halberdier
        [133892] = _terrifiedPackMule,  -- Hexthralled Crossbowman
        [137134] = _terrifiedPackMule,  -- Hexthralled Soldier
        [138245] = _terrifiedPackMule,  -- Hexthralled Crossbowman (Midnight-scale template)
        [141642] = _terrifiedPackMule,  -- Hexthralled Halberdier (Goodspeed's Guard, etc.)

        -- BfA Zone Drops: Reins of a Tamed Bloodfeaster (Nazmir - Blood Troll mobs)
        -- Baseline: community BfA mount dataset npcs (16). Extended: cross-checked "dropped by" lists, Amaki/Zalamar
        -- lines, Loa-Gutter summoners (Midnight), ritualists, extra warrior template — verify on the mount item.
        [120606] = _bloodfeaster,  -- Blood Troll Hexxer / Mystic
        [120607] = _bloodfeaster,  -- Blood Troll Warrior (template)
        [120613] = _bloodfeaster,  -- Blood Troll Warmother
        [122204] = _bloodfeaster,  -- Blood Witch Najima
        [122239] = _bloodfeaster,  -- Blood Priest
        [122240] = _bloodfeaster,  -- Bloodhunter Cursecarver
        [123071] = _bloodfeaster,  -- Blood Hunter
        [123328] = _bloodfeaster,  -- Warmother Boatema
        [123439] = _bloodfeaster,  -- Bloodhunter War-Witch
        [123441] = _bloodfeaster,  -- Bloodhunter Warmother
        [124547] = _bloodfeaster,  -- Blood Troll Marauder
        [124688] = _bloodfeaster,  -- Natha'vor Cannibal
        [126089] = _bloodfeaster,  -- Bloodhunter Warrior
        [126187] = _bloodfeaster,  -- Corpse Bringer Yal'kar (rare)
        [126888] = _bloodfeaster,  -- Blood Witch Vashera
        [126890] = _bloodfeaster,  -- Blood Priestess Zu'Anji
        [126891] = _bloodfeaster,  -- Blood Witch Yialu
        [127040] = _bloodfeaster,  -- Zalamar Zealot (Zalamar line)
        [127145] = _bloodfeaster,  -- Zalamar Bloodsinger
        [127224] = _bloodfeaster,  -- Blood Troll Shaman / Empowered Worshipper (display)
        [127770] = _bloodfeaster,  -- Blood Troll Warrior (alt template, Nazmir)
        [127919] = _bloodfeaster,  -- Loa-Gutter Skullcrusher / Blood Troll Reaver
        [127928] = _bloodfeaster,  -- Loa-Gutter Drudge
        [128371] = _bloodfeaster,  -- Loa-Gutter Impaler
        [128734] = _bloodfeaster,  -- Amaki Guard (also listed as Blood Troll Rampager in some builds)
        [128770] = _bloodfeaster,  -- Warmother Nagla
        [128773] = _bloodfeaster,  -- Amaki Bloodsinger
        [129723] = _bloodfeaster,  -- Blood Troll (generic Nazmir)
        [131658] = _bloodfeaster,  -- Amaki Warrider
        [133063] = _bloodfeaster,  -- Nazmani Blood Witch
        [133077] = _bloodfeaster,  -- Nazmani War Slave
        [133181] = _bloodfeaster,  -- Nazmani Ritualist
        [133279] = _bloodfeaster,  -- Nazmani Drudge
        [133445] = _bloodfeaster,  -- Nazmani Raider (item 163575 dropped-by cross-check)
        [136293] = _bloodfeaster,  -- Blood Troll Savage
        [136639] = _bloodfeaster,  -- Blood Troll Berserker
        [138816] = _bloodfeaster,  -- Loa-Gutter Summoner (Midnight+ Nazmir)

        -- BfA Zone Drops: Goldenmane's Reins (Stormsong Valley - Tidesage/Irontide mobs)
        -- Source: community datasets cross-checked (25 NPC IDs)
        [129750] = _goldenmane,  -- Tidesage Initiate
        [131646] = _goldenmane,  -- Tidesage Seacaller
        [135585] = _goldenmane,  -- Tidesage Adept
        [138167] = _goldenmane,  -- Tidesage Spiritualist
        [138332] = _goldenmane,  -- Tidesage Channeler
        [141143] = _goldenmane,  -- Tidesage Assailant
        [137202] = _goldenmane,  -- Tidesage Recruit
        [138168] = _goldenmane,  -- Tidesage Binder
        [130641] = _goldenmane,  -- Irontide Buccaneer
        [131166] = _goldenmane,  -- Irontide Raider
        [138226] = _goldenmane,  -- Tidesage Defiler
        [130897] = _goldenmane,  -- Irontide Enforcer
        [135584] = _goldenmane,  -- Tidesage Sycophant
        [140209] = _goldenmane,  -- Tidesage Mentalist
        [137893] = _goldenmane,  -- Quilboar Ravager
        [138170] = _goldenmane,  -- Tidesage Conjurer
        [137156] = _goldenmane,  -- Quilboar Warrior
        [130006] = _goldenmane,  -- Irontide Plunderer
        [131404] = _goldenmane,  -- Irontide Powderman
        [136158] = _goldenmane,  -- Quilboar Boarherd
        [130039] = _goldenmane,  -- Irontide Marauder
        [132226] = _goldenmane,  -- Irontide Sharpshooter
        [138340] = _goldenmane,  -- Tidesage Savant
        [137155] = _goldenmane,  -- Quilboar Brute
        [130531] = _goldenmane,  -- Irontide Mugger

        -- Warfront: Arathi Highlands
        [142692] = { -- Nimar the Slayer (Arathi)
            { type = "mount", itemID = 163706, name = "Witherbark Direwing" },
        },
        [142423] = { -- Overseer Krix (Arathi)
            { type = "mount", itemID = 163646, name = "Lil' Donkey" },
        },
        [142437] = { -- Skullripper (Arathi)
            { type = "mount", itemID = 163645, name = "Skullripper" },
        },
        [142709] = { -- Beastrider Kama (Arathi)
            { type = "mount", itemID = 163644, name = "Swift Albino Raptor" },
        },
        [142741] = { -- Doomrider Helgrim (Arathi - Alliance)
            { type = "mount", itemID = 163579, name = "Highland Mustang", faction = "Alliance" },
        },
        [142739] = { -- Knight-Captain Aldrin (Arathi - Horde)
            { type = "mount", itemID = 163578, name = "Broken Highland Mustang", faction = "Horde" },
        },

        -- Warfront: Darkshore
        [148787] = { -- Alash'anir (Darkshore)
            { type = "mount", itemID = 166432, name = "Ashenvale Chimaera" },
        },
        [149652] = { -- Agathe Wyrmwood (Darkshore - Alliance)
            { type = "mount", itemID = 166438, name = "Caged Bear" },
        },
        [149660] = { -- Blackpaw (Darkshore - Horde)
            { type = "mount", itemID = 166428, name = "Blackpaw" },
        },
        [149655] = { -- Croz Bloodrage (Darkshore - Alliance)
            { type = "mount", itemID = 166437, name = "Captured Kaldorei Nightsaber" },
        },
        [149663] = { -- Shadowclaw (Darkshore - Horde)
            { type = "mount", itemID = 166435, name = "Kaldorei Nightsaber" },
        },
        [148037] = { -- Athil Dewfire (Darkshore - Horde)
            { type = "mount", itemID = 166803, name = "Umber Nightsaber" },
        },
        [147701] = { -- Moxo the Beheader (Darkshore - Alliance)
            { type = "mount", itemID = 166434, name = "Captured Umber Nightsaber" },
        },

        -- 8.2 Rares
        [152182] = { -- Rustfeather (Mechagon) [Verified]
            { type = "mount", itemID = 168370, name = "Rusted Keys to the Junkheap Drifter" },
        },
        [154342] = { -- Arachnoid Harvester (Mechagon - alt timeline) [Verified]
            { type = "mount", itemID = 168823, name = "Rusty Mechanocrawler" },
        },
        [151934] = { -- Arachnoid Harvester (Mechagon - standard) [Verified]
            { type = "mount", itemID = 168823, name = "Rusty Mechanocrawler" },
        },
        [152290] = { -- Soundless (Nazjatar) [Verified]
            { type = "mount", itemID = 169163, name = "Silent Glider" },
        },

        -- 8.3 Assault Rares - Vale of Eternal Blossoms
        [157466] = { -- Anh-De the Loyal (Vale)
            { type = "mount", itemID = 174840, name = "Xinlao" },
        },
        [157153] = { -- Ha-Li (Vale)
            { type = "mount", itemID = 173887, name = "Clutch of Ha-Li" },
        },
        [157160] = { -- Houndlord Ren (Vale)
            { type = "mount", itemID = 174841, name = "Ren's Stalwart Hound" },
        },

        -- 8.3 Assault Rares - Uldum
        [157134] = { -- Ishak of the Four Winds (Uldum)
            { type = "mount", itemID = 174641, name = "Reins of the Drake of the Four Winds" },
        },
        [162147] = { -- Corpse Eater (Uldum)
            { type = "mount", itemID = 174769, name = "Malevolent Drone" },
        },
        [157146] = { -- Rotfeaster (Uldum)
            { type = "mount", itemID = 174753, name = "Waste Marauder" },
        },

        -- World Boss
        [138794] = { -- Dunegorger Kraulok (Vol'dun)
            { type = "mount", itemID = 174842, name = "Slightly Damp Pile of Fur" },
        },

        -- Raid Bosses [Verified]
        -- Jaina: Glacial Tidestorm is Mythic-only (never LFR). G.M.O.D. was moved to Jaina for LFR only (Feb 2019 hotfix).
        [165396] = { -- Lady Jaina Proudmoore (Battle of Dazar'alor)
            { type = "mount", itemID = 166705, name = "Glacial Tidestorm",
              dropDifficulty = "Mythic",
              statisticIds = { 13382 },  -- Jaina kills (Mythic BoD)
            },
            -- LFR G.M.O.D.: personal loot on Jaina (boss loot window / post-kill roll), not a separate bonus chest.
            { type = "mount", itemID = 166518, name = "G.M.O.D.",
              dropDifficulty = "LFR",
              statisticIds = { 13379 },  -- Lady Jaina kills (LFR BoD); 13379 is NOT Mekkatorque LFR (that's 13371)
            },
        },
        -- G.M.O.D. on Normal/Heroic/Mythic drops from Mekkatorque; LFR source is Jaina row above.
        [144796] = { -- Mekkatorque (Battle of Dazar'alor)
            { type = "mount", itemID = 166518, name = "G.M.O.D.",
              dropDifficulty = "Normal", -- N/H/M raid (excludes LFR — see DoesDifficultyMatch "Normal")
            },
            statisticIds = { 13372, 13373, 13374 },  -- Mekkatorque N/H/M; omit 13371/13379 (LFR is Jaina for G.M.O.D.)
        },
        [158041] = { -- N'Zoth the Corruptor (Ny'alotha Mythic)
            { type = "mount", itemID = 174872, name = "Ny'alotha Allseer" },
            statisticIds = { 14138 },  -- N'Zoth kills (Mythic)
            dropDifficulty = "Mythic",
            -- NOTE: Mythic-only mount from final BfA raid boss
        },

        -- SHADOWLANDS

        -- Revendreth Rares
        [166521] = { -- Famu the Infinite (Revendreth) [Verified]
            { type = "mount", itemID = 180582, name = "Endmire Flyer Tether" },
        },
        [165290] = { -- Harika the Horrid (Revendreth)
            { type = "mount", itemID = 180461, name = "Horrid Dredwing" },
        },
        [166679] = { -- Hopecrusher (Revendreth)
            { type = "mount", itemID = 180581, name = "Hopecrusher Gargon", covenantID = 2 },
        },
        [160821] = { -- Worldedge Gorger (Revendreth)
            { type = "item", itemID = 180583, name = "Impressionable Gorger Spawn", repeatable = false,
              questStarters = { { type = "mount", itemID = 182589, name = "Loyal Gorger", mountID = 1391 } },
              tryCountReflectsTo = { type = "mount", itemID = 182589, name = "Loyal Gorger", mountID = 1391 },
            },
        },

        -- Maldraxxus Rares
        [162741] = { -- Gieger (Maldraxxus)
            { type = "mount", itemID = 182080, name = "Predatory Plagueroc" },
        },
        [162586] = { -- Tahonta (Maldraxxus)
            { type = "mount", itemID = 182075, name = "Bonehoof Tauralus", covenantID = 4 },
        },
        [157309] = { -- Violet Mistake (Maldraxxus)
            { type = "mount", itemID = 182079, name = "Slime-Covered Reins of the Hulking Deathroc" },
        },
        [162690] = { -- Nerissa Heartless (Maldraxxus)
            { type = "mount", itemID = 182084, name = "Gorespine" },
        },
        [162819] = { -- Warbringer Mal'Korak (Maldraxxus)
            { type = "mount", itemID = 182085, name = "Blisterback Bloodtusk" },
        },
        [162818] = { -- Warbringer Mal'Korak (Maldraxxus - alternate) [Verified]
            { type = "mount", itemID = 182085, name = "Blisterback Bloodtusk" },
        },
        [168147] = { -- Sabriel the Bonecleaver (Maldraxxus)
            { type = "mount", itemID = 181815, name = "Armored Bonehoof Tauralus" },
        },
        [168148] = { -- Sabriel the Bonecleaver (Maldraxxus - alternate) [Verified]
            { type = "mount", itemID = 181815, name = "Armored Bonehoof Tauralus" },
        },
        -- Theater of Pain (Maldraxxus) - multiple arena combatants
        [162873] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },
        [162880] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },
        [162875] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },
        [162853] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },
        [162874] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },
        [162872] = { -- Theater of Pain combatant
            { type = "mount", itemID = 184062, name = "Gnawed Reins of the Battle-Bound Warhound" },
        },

        -- Ardenweald Rares
        [168647] = { -- Valfir the Unrelenting (Ardenweald)
            { type = "mount", itemID = 180730, name = "Wild Glimmerfur Prowler" },
        },
        [164112] = { -- Humon'gozz (Ardenweald)
            { type = "mount", itemID = 182650, name = "Arboreal Gulper" },
        },

        -- Bastion
        [170548] = { -- Sundancer (Bastion)
            { type = "mount", itemID = 180773, name = "Sundancer" },
        },

        -- The Maw
        [179460] = { -- Fallen Charger (The Maw)
            { type = "mount", itemID = 186659, name = "Fallen Charger's Reins" },
        },
        [174861] = { -- Gorged Shadehound (The Maw)
            { type = "mount", itemID = 184167, name = "Mawsworn Soulhunter" },
        },

        -- Korthia Rares
        [179472] = { -- Konthrogz the Obliterator (Korthia)
            { type = "mount", itemID = 187183, name = "Rampaging Mauler" },
        },
        [180160] = { -- Reliwik the Defiant (Korthia)
            { type = "mount", itemID = 186652, name = "Garnet Razorwing" },
        },
        [179684] = { -- Malbog (Korthia)
            { type = "mount", itemID = 186645, name = "Crimson Shardhide" },
        },

        -- 9.2 Korthia/Maw additions
        -- Fleshwing 180042: Small Corpsefly Egg -> Lord of the Corpseflies (see the backfill)
        [180032] = { -- Wild Worldcracker (Zereth Mortis)
            { type = "item", itemID = 187282, name = "Intact Aquilon Core", repeatable = false, covenantID = 1,
              questStarters = { { type = "mount", itemID = 186483, name = "Forsworn Aquilon", mountID = 1493 } },
              tryCountReflectsTo = { type = "mount", itemID = 186483, name = "Forsworn Aquilon", mountID = 1493 },
            },
        },
        [179985] = { -- Stygian Stonecrusher (The Maw)
            { type = "item", itemID = 187283, name = "Gravewing Crystal", repeatable = false, covenantID = 2,
              questStarters = { { type = "mount", itemID = 186479, name = "Mastercraft Gravewing", mountID = 803 } },
              tryCountReflectsTo = { type = "mount", itemID = 186479, name = "Mastercraft Gravewing", mountID = 803 },
            },
        },

        -- Zereth Mortis
        [182120] = { -- Rhuv, Gorger of Ruin (Zereth Mortis)
            { type = "mount", itemID = 190765, name = "Iska's Mawrat Leash" },
        },

        -- Raid Bosses [Verified]
        [178738] = { -- The Nine (Sanctum of Domination) - ALL DIFFICULTIES
            { type = "mount", itemID = 186656, name = "Sanctum Gloomcharger's Reins" },
            statisticIds = { 15145, 15144, 15147, 15146 },  -- The Nine kills (N, LFR, M, H)
            -- NOTE: Mount drops on ALL difficulties (LFR, Normal, Heroic, Mythic)
        },
        [175732] = { -- Sylvanas Windrunner (Sanctum of Domination Mythic)
            { type = "mount", itemID = 186642, name = "Vengeance's Reins" },
            statisticIds = { 15176 },  -- Sylvanas kills (Mythic)
            dropDifficulty = "Mythic",
        },
        [180990] = { -- The Jailer (Sepulcher of the First Ones Mythic)
            { type = "mount", itemID = 190768, name = "Fractal Cypher of the Zereth Overseer" },
            statisticIds = { 15467 },  -- The Jailer kills (Mythic)
            dropDifficulty = "Mythic",
        },

        -- DRAGONFLIGHT

        -- Dragon Isles Rares
        [195353] = { -- Breezebiter (The Azure Span) [Verified]
            { type = "mount", itemID = 201440, name = "Reins of the Liberated Slyvern" },
        },

        -- Zaralek Cavern
        [203625] = { -- Karokta (Zaralek Cavern) [Verified]
            { type = "mount", itemID = 205203, name = "Cobalt Shalewing" },
        },

        -- Forbidden Reach rares - Ancient Salamanther (16 rares share same mount) [Verified]
        [201181] = { -- Mad-Eye Carrey (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200960] = { -- Warden Entrix (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200584] = { -- Vraken the Hunter (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200904] = { -- Veltrax (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200956] = { -- Ookbeard (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [201013] = { -- Wyrmslayer Angvardi (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200610] = { -- Duzalgor (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200721] = { -- Grugoth the Hullcrusher (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200911] = { -- Volcanakk (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200600] = { -- Reisa the Drowned (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200717] = { -- Galakhad (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200978] = { -- Pyrachniss (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200885] = { -- Lady Shaz'ra (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200681] = { -- Bonesifter Marwak (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200579] = { -- Ishyra (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },
        [200537] = { -- Gahz'raxes (Forbidden Reach)
            { type = "mount", itemID = 192772, name = "Ancient Salamanther" },
        },

        -- Clayscale Hornstrider (Azure Span 10.2.5)
        [208029] = { -- Clayscale Hornstrider rare (Azure Span) [Verified]
            { type = "mount", itemID = 212645, name = "Clayscale Hornstrider" },
        },

        -- Raid Bosses
        [189492] = { -- Raszageth the Storm-Eater (Vault of the Incarnates) - ALL DIFFICULTIES
            { type = "mount", itemID = 201790, name = "Renewed Proto-Drake: Embodiment of the Storm-Eater", collectedQuestID = 72367 },
            statisticIds = { 16370, 16378, 16386, 16394 },  -- Raszageth kills (LFR, N, H, M); wago Achievement 2026-12-25
            -- NOTE: Drops on ALL difficulties (LFR, Normal, Heroic, Mythic)
        },
        [204931] = { -- Fyrakk (Amirdrassil Mythic)
            { type = "mount", itemID = 210061, name = "Reins of Anu'relos, Flame's Guidance" },
            statisticIds = { 19386 },  -- Fyrakk kills (Mythic)
            dropDifficulty = "Mythic",
            -- NOTE: Mythic-only phoenix mount from Dragonflight final raid
        },
        [201791] = { -- Scalecommander Sarkareth (Aberrus, the Shadowed Crucible)
            { type = "mount", itemID = 205876, name = "Highland Drake: Embodiment of the Hellforged", collectedQuestID = 75967,
              statisticIds = { 18227 }, dropDifficulty = "Mythic" },  -- Sarkareth kills (Mythic Aberrus); DB2 12.0.1
            -- Raid Finder / Normal / Heroic drop their own copy of the same manuscript: one shared count.
            { type = "mount", itemID = 206955, name = "Highland Drake: Embodiment of the Hellforged", collectedQuestID = 75967,
              statisticIds = { 18187, 18198, 18218 }, difficultyIDs = { 14, 15, 17 },
              tryCountReflectsTo = { type = "mount", itemID = 205876, name = "Highland Drake: Embodiment of the Hellforged" } },
        },

        -- Dungeon Bosses [Verified]
        -- THE WAR WITHIN

        -- Hallowfall
        [207802] = { -- Beledar's Spawn (Hallowfall) [Verified]
            { type = "mount", itemID = 223315, name = "Beledar's Spawn" },
        },

        -- The Ringing Deeps
        [220285] = { -- Regurgitated Mole Reins rare (The Ringing Deeps) [Verified]
            { type = "mount", itemID = 223501, name = "Regurgitated Mole Reins" },
        },

        -- Azj-Kahet
        [216046] = { -- Tka'ktath (Azj-Kahet) [Verified]
            { type = "item", itemID = 225952, name = "Vial of Tka'ktath's Blood", repeatable = false,
              questStarters = {
                  { type = "mount", itemID = 224150, name = "Siesbarg", mountID = 2222 },
              },
              tryCountReflectsTo = { type = "mount", itemID = 224150, name = "Siesbarg", mountID = 2222 },
            },
        },

        -- Isle of Dorn â€” Crackling Shard sources (10x -> Storm Vessel -> Alunira mount)
        -- Rares with â‰¥1% drop rate. All repeatable, no weekly lockout.
        [219266] = _cracklingShard, -- Escaped Cutthroat (Isle of Dorn) ~5%
        [219268] = _cracklingShard, -- Gar'loc (Isle of Dorn) ~3%
        [221128] = _cracklingShard, -- Clawbreaker K'zithix (Isle of Dorn) ~3%
        [219271] = _cracklingShard, -- Twice-Stinger the Wretched (Isle of Dorn) ~2%
        [219284] = _cracklingShard, -- Zovex (Isle of Dorn) ~2%
        [219702] = _cracklingShard, -- Shipwright Isaebela (Isle of Dorn) ~1.9%
        [219279] = _cracklingShard, -- Flamekeeper Graz (Isle of Dorn) ~1.5%
        [219270] = _cracklingShard, -- Kronolith, Might of the Mountain (Isle of Dorn) ~1.4%
        [220890] = _cracklingShard, -- Matriarch Charfuria (Isle of Dorn) ~1.4%
        [220883] = _cracklingShard, -- Sweetspark the Oozeful (Isle of Dorn) ~1.4%
        [213115] = _cracklingShard, -- Rustul Titancap (Isle of Dorn) ~1.3%
        [221126] = _cracklingShard, -- Tephratennae (Isle of Dorn) ~1.3%
        [219265] = _cracklingShard, -- Emperor Pitfang (Isle of Dorn) ~1%
        [219264] = _cracklingShard, -- Bloodmaw (Isle of Dorn) ~1%
        [219263] = _cracklingShard, -- Warphorn (Isle of Dorn) ~1%
        [219262] = _cracklingShard, -- Springbubble (Isle of Dorn) ~1%
        [219278] = _cracklingShard, -- Shallowshell the Clacker (Isle of Dorn) ~1%

        -- 11.1 - Undermine
        [234621] = { -- Gallagio Garbage (Undermine) [Verified] â€” no loot lockout, repeatable
            { type = "mount", itemID = 229953, name = "Salvaged Goblin Gazillionaire's Flying Machine" },
        },
        [231310] = { -- Darkfuse Precipitant (Undermine) [Verified]
            { type = "mount", itemID = 229955, name = "Darkfuse Spy-Eye" },
            _miscMechanica[1],
        },

        -- 11.1 - Undermine: Miscellaneous Mechanica sources (~5% drop rate, repeatable)
        -- Cartel rares (repeatable kills, no weekly lockout)
        [234480] = _miscMechanica, -- M.A.G.N.O. (Undermine)
        [233472] = _miscMechanica, -- Voltstrike the Charged (Undermine)
        [234499] = _miscMechanica, -- Giovante (Undermine)
        [233471] = _miscMechanica, -- Scrapchewer (Undermine)
        -- Larger elite rares (weekly lockout)
        [230840] = _miscMechanica, -- Flyboy Snooty (Undermine)
        [230793] = _miscMechanica, -- The Junk-Wall (Undermine)
        [230828] = _miscMechanica, -- Chief Foreman Gutso (Undermine)
        [230800] = _miscMechanica, -- Slugger the Smart (Undermine)
        [230746] = _miscMechanica, -- Ephemeral Agent Lathyd (Undermine)
        -- Smaller daily rares
        [231288] = _miscMechanica, -- Swigs Farsight (Undermine)
        [230979] = _miscMechanica, -- S.A.L. (Undermine)
        [231017] = _miscMechanica, -- Grimewick (Undermine)
        [230940] = _miscMechanica, -- Tally Doublespeak (Undermine)
        [230946] = _miscMechanica, -- V.V. Goosworth (Undermine)
        [230951] = _miscMechanica, -- Thwack (Undermine)
        [230995] = _miscMechanica, -- Nitro (Undermine)
        [230934] = _miscMechanica, -- Ratspit (Undermine)
        [231012] = _miscMechanica, -- Candy Stickemup (Undermine)
        [230931] = _miscMechanica, -- Scrapbeak (Undermine)

        -- 11.2 - Karesh (migrated to sources[] world_rare + lockout_quest)

        -- Raid Bosses
        [218370] = { -- Queen Ansurek (Nerub-ar Palace) [Verified] - ALL DIFFICULTIES
            { type = "mount", itemID = 224147, name = "Reins of the Sureki Skyrazor" },
            statisticIds = { 40295, 40296, 40297, 40298 },  -- Ansurek kills (LFR, N, H, M)
            -- NOTE: Mount drops on ALL difficulties (~0.65-1% drop rate on all)
        },
        [241526] = { -- Chrome King Gallywix (Liberation of Undermine) [Verified]
            { type = "mount", itemID = 236960, name = "Prototype A.S.M.R." },
            statisticIds = { 41330, 41329, 41328, 41327 },  -- Gallywix kills (M, H, N, LFR)
        },

        -- MIDNIGHT 12.0
        -- Midnight zone rare NPC IDs verified against in-game / wago DB2 at data entry

        -- Harandar Zone Rares (Rootstalker Grimlynx / Vibrant Petalwing)
        -- Echo of Aln'sharan 256424 is not a kill drop: Kuri sells it for 500 Mysterious Skyshards.
        [248741] = _harandarRareMounts, -- Rhazul
        [249844] = _harandarRareMounts, -- Chironex
        [249849] = _harandarRareMounts, -- Ha'kalawe
        [249902] = _harandarRareMounts, -- Tallcap the Truthspreader
        [249962] = _harandarRareMounts, -- Queen Lashtongue
        [249997] = _harandarRareMounts, -- Chlorokyll
        [250086] = _harandarRareMounts, -- Stumpy
        [250180] = _harandarRareMounts, -- Serrasa
        [250226] = _harandarRareMounts, -- Mindrot
        [250231] = _harandarRareMounts, -- Dracaena
        [250246] = _harandarRareMounts, -- Treetop
        [250317] = _harandarRareMounts, -- Oro'ohna
        [250321] = _harandarRareMounts, -- Pterrock
        [250347] = _harandarRareMounts, -- Ahl'ua'huhi
        [250358] = _harandarRareMounts, -- Annulus the Worldshaker

        -- Eversong Woods / Quel'Thalas Rares (Cerulean Hawkstrider / Cobalt Dragonhawk)
        [240129] = _quelThalasRareMounts, -- Overfester Hydra
        [246332] = _quelThalasRareMounts, -- Warden of Weeds
        [246633] = _quelThalasRareMounts, -- Harried Hawkstrider
        [250582] = _quelThalasRareMounts, -- Bloated Snapdragon
        [250683] = _quelThalasRareMounts, -- Coralfang
        [250719] = _quelThalasRareMounts, -- Cre'van
        [250754] = _quelThalasRareMounts, -- Lady Liminus
        [250780] = _quelThalasRareMounts, -- Waverly
        [250806] = _quelThalasRareMounts, -- Lost Guardian
        [250826] = _quelThalasRareMounts, -- Banuran
        [250841] = _quelThalasRareMounts, -- Bad Zed
        [250876] = _quelThalasRareMounts, -- Terrinor
        [255302] = _quelThalasRareMounts, -- Duskburn
        [255329] = _quelThalasRareMounts, -- Malfunctioning Construct
        [255348] = _quelThalasRareMounts, -- Dame Bloodshed

        -- Zul'Aman / Atal'Aman Rares (Amani Sharptalon / Escaped Witherbark Pango)
        [242023] = _zulAmanRareMounts, -- Necrohexxer Raz'ka
        [242024] = _zulAmanRareMounts, -- The Snapping Scourge
        [242025] = _zulAmanRareMounts, -- Skullcrusher Harak
        [242026] = _zulAmanRareMounts, -- Elder Oaktalon
        [242027] = _zulAmanRareMounts, -- Depthborn Eelamental
        [242028] = _zulAmanRareMounts, -- Lightwood Borer
        [242031] = _zulAmanRareMounts, -- Spinefrill
        [242032] = _zulAmanRareMounts, -- Oophaga
        [242033] = _zulAmanRareMounts, -- Tiny Vermin
        [242034] = _zulAmanRareMounts, -- Voidtouched Crustacean
        [242035] = _zulAmanRareMounts, -- The Devouring Invader
        [245691] = _zulAmanRareMounts, -- The Decaying Diamondback
        [245692] = _zulAmanRareMounts, -- Ash'an the Empowered
        [245975] = _zulAmanRareMounts, -- Mrrlokk
        [247976] = _zulAmanRareMounts, -- Poacher Rav'ik (Atal'Aman)

        -- Voidstorm / Slayer's Rise Rares (Augmented Stormray / Sanguine Harrower)
        [238498] = _voidstormRareMounts, -- Territorial Voidscythe
        [241443] = _voidstormRareMounts, -- Tremora
        [244272] = _voidstormRareMounts, -- Sundereth the Caller
        [245044] = _voidstormRareMounts, -- Nightbrood
        [245182] = _voidstormRareMounts, -- Eruundi (Slayer's Rise)
        [256770] = _voidstormRareMounts, -- Bilemaw the Gluttonous
        [256808] = _voidstormRareMounts, -- Ravengerus
        [256821] = _voidstormRareMounts, -- Far'thana the Mad
        [256922] = _voidstormRareMounts, -- Screammaxa the Matriarch
        [256923] = _voidstormRareMounts, -- Bane of the Vilebloods
        [256924] = _voidstormRareMounts, -- Aeonelle Blackstar
        [256925] = _voidstormRareMounts, -- Lotus Darkblossom
        [256926] = _voidstormRareMounts, -- Queen o' War
        [257027] = _voidstormRareMounts, -- Rakshur the Bonegrinder (Slayer's Rise)

        -- Midnight 12.0 Season 1 — complete list of boss encounters that drop a mount.
        --
        -- Verified against Wowhead/Icy-Veins/community guides as of 2026-04 (Midnight S1 active):
        --   • 2 Mythic dungeons (M/M+): Windrunner Spire, Magisters' Terrace
        --   • 1 Mythic raid: March on Quel'Danas → Midnight Falls (final boss only)
        --
        -- Other Midnight S1 content WITHOUT direct mount drops (no try-counter entry needed):
        --   • Raids: The Dreamrift (Chimaerus), The Voidspire (6 bosses)
        --   • Dungeons in M+ rotation: Maisara Caverns, Nexus-Point Xenas (new) +
        --     Algeth'ar Academy, Seat of the Triumvirate, Skyreach, Pit of Saron (legacy in rotation)
        --   • Achievement-reward mounts (Tenebrous Harrower / Calamitous Carrion /
        --     Convalescent Carrion) are earned once via meta-achievements, not boss drops —
        --     they belong to the achievement tracking path, NOT this NPC drop table.
        --
        -- difficultyIDs: 23 = Mythic dungeon, 8 = Mythic Keystone (M+), 16 = Mythic raid (all map to "Mythic")
        -- Spectral / Lucent Hawkstrider: BoP, account-wide mount (learn once). Same cadence as other M dungeon mounts.
        -- Not BoE farm copies — try count must not "reset on obtain" (repeatable = false).
        [231636] = { -- Restless Heart (Windrunner Spire) â€” Spectral Hawkstrider â€” encounterID 3059
            { type = "mount", itemID = 262914, name = "Spectral Hawkstrider", repeatable = false },
            statisticIds = { 41295 },  -- The Restless Heart kills (Mythic Windrunner Spire); DB2 12.0.1
            dropDifficulty = "Mythic",
            difficultyIDs = { 23, 8 },  -- client text: boss or Challenger's Cache
        },
        [231865] = { -- Degentrius (Magisters' Terrace) â€” Lucent Hawkstrider â€” encounterID 3074 (npcID 231865)
            -- mountID: journal id (avoids GetMountFromItem when secret in instances); spell fallback still applies
            { type = "mount", itemID = 260231, name = "Lucent Hawkstrider", mountID = 2817, repeatable = false },
            statisticIds = { 61217 },  -- Degentrius kills (Mythic Magisters' Terrace); DB2 12.0.1
            dropDifficulty = "Mythic",
            difficultyIDs = { 23, 8 },  -- client text: boss or Challenger's Cache
        },
        [214650] = { -- Midnight Falls encounter (March on Quel'Danas raid, final boss) — encounterID 3183
            -- Seat of the Triumvirate (Legion / M+ rotation) reuses npcID 214650 and boss name L'ura.
            -- Ashes of Belo'ren drops from Midnight Falls (final boss), not Belo'ren earlier boss.
            { type = "mount", itemID = 246590, name = "Ashes of Belo'ren", excludeInstanceIDs = { 1753 } },
            statisticIds = { 61307 },  -- Midnight Falls (Mythic March on Quel'Danas); DB2 12.0.1
            dropDifficulty = "Mythic",
            difficultyIDs = { 16 },  -- Mythic raid only (excludes M+ kills sharing this npcID)
        },

        -- HOLIDAY EVENTS

        -- Holiday bosses: mounts drop from CONTAINER ITEMS, not boss corpse loot.
        -- Headless Horseman â†’ Loot-Filled Pumpkin (container 209024)
        -- Coren Direbrew â†’ Keg-Shaped Treasure Chest (container 117393)
        -- Apothecary Hummel â†’ Heart-Shaped Box (container 54537)
        -- Lord Ahune â†’ Satchel of Chilled Goods (container 117394)
        -- All holiday boss mounts are tracked in the containers table below.
    },

    legacyObjects = {},  -- migrated to sources[]

    legacyFishing = {},  -- migrated to sources[]

    legacyRares = {},  -- migrated to sources[]

    legacyContainers = {},  -- migrated to sources[]

    legacyZones = {},  -- migrated to sources[]

    legacyEncounters = {},       -- migrated to sources[]
    legacyEncounterNames = {},   -- migrated to sources[]
    legacyLockoutQuests = {},    -- migrated to sources[]

    -- Display name (EN) â†’ npcID for lockout NPCs; used to gray "Drop: Name" in Plans when no loot this period.
    lockoutNpcNames = {
        ["Darkfuse Precipitant"] = 231310,
    },

    -- NPC NAME â†’ NPC IDs REVERSE INDEX (Midnight 12.0 tooltip fallback)
    -- When UnitGUID returns secret values inside instances, the tooltip
    -- hook reads the NPC name from the tooltip text and looks up drops
    -- by name instead of by GUID.
    -- Names MUST match the in-game English NPC display name exactly.
    -- Only instance NPCs (dungeons/raids) need entries here;
    -- open-world rares work with GUID-based lookup.
    npcNameIndex = {
        -- Classic
        ["Baron Rivendare"] = { 10440, 45412 },
        ["Lord Aurius Rivendare"] = { 10440, 45412 },
        -- AQ40 Trash (Temple of Ahn'Qiraj)
        ["Qiraji Mindslayer"] = { 15246 },
        ["Qiraji Brainwasher"] = { 15247 },
        ["Qiraji Lasher"] = { 15249 },
        ["Qiraji Slayer"] = { 15250 },
        ["Qiraji Champion"] = { 15252 },
        ["Obsidian Eradicator"] = { 15262 },
        ["Anubisath Sentinel"] = { 15264 },
        ["Anubisath Defender"] = { 15277 },
        ["Anubisath Warder"] = { 15311 },
        ["Obsidian Nullifier"] = { 15312 },
        -- TBC
        ["Attumen the Huntsman"] = { 16152, 114262 },
        ["Kael'thas Sunstrider"] = { 19622, 24664 },
        ["Anzu"] = { 23035 },
        -- WotLK
        ["Skadi the Ruthless"] = { 26693, 174062 },
        ["Malygos"] = { 28859 },
        ["Sartharion"] = { 28860 },
        ["Yogg-Saron"] = { 33288 },
        ["Onyxia"] = { 10184 },
        ["The Lich King"] = { 36597 },
        ["Infinite Corruptor"] = { 32273 },
        ["Archavon the Stone Watcher"] = { 31125 },
        ["Emalon the Storm Watcher"] = { 33993 },
        ["Koralon the Flame Watcher"] = { 35013 },
        ["Toravon the Ice Watcher"] = { 38433 },
        -- Cataclysm
        ["Altairus"] = { 43873 },
        ["Slabhide"] = { 43214 },
        ["Al'Akir"] = { 46753 },
        ["Bloodlord Mandokir"] = { 52151 },
        ["High Priestess Kilnara"] = { 52059 },
        ["Ultraxion"] = { 55294 },
        ["Alysrazor"] = { 52530 },
        ["Ragnaros"] = { 52409 },
        ["Madness of Deathwing"] = { 56173 },
        -- MoP
        ["Elegon"] = { 60410 },
        ["Horridon"] = { 68476 },
        ["Ji-Kun"] = { 69712 },
        ["Garrosh Hellscream"] = { 71865 },
        -- WoD
        ["Blackhand"] = { 77325 },
        ["Archimonde"] = { 91331 },
        ["Rukhmar"] = { 87493, 83746 },
        -- Legion
        ["Nightbane"] = { 114895 },
        ["Kosumoth the Hungering"] = { 111573 },
        ["Gul'dan"] = { 105503, 104154, 111022 },
        ["The Demon Within"] = { 111022 },
        ["Mistress Sassz'ine"] = { 115767 },
        ["Felhounds of Sargeras"] = { 126915, 126916 },
        ["Argus the Unmaker"] = { 130352 },
        -- BfA
        ["Nazmani Raider"] = { 133445 }, -- Tamed Bloodfeaster; GUID→npcs also (secret GUID fallback)
        ["Mail Muncher"] = { 160708 },
        ["Harlan Sweete"] = { 126983 },
        ["Unbound Abomination"] = { 133007 },
        ["King Dazar"] = { 136160 },
        ["HK-8 Aerial Oppression Unit"] = { 155157, 150190 },
        ["Arachnoid Harvester"] = { 154342, 151934 },
        ["Lady Jaina Proudmoore"] = { 165396 },
        -- ENCOUNTER_END name fallback when encounterID is secret (non–enUS clients)
        ["Leydi Jaina Proudmoore"] = { 165396 },
        ["Lady Jaina Prachtmeer"] = { 165396 },
        ["Dame Jaina Portvaillant"] = { 165396 },
        ["Lady Jaina Valiente"] = { 165396 },
        ["Grã-senhora Jaina Proudmore"] = { 165396 },
        ["Dama Jaina Marefiero"] = { 165396 },
        ["Леди Джайна Праудмур"] = { 165396 },
        ["吉安娜·普罗德摩尔"] = { 165396 },
        ["珍娜‧普勞德摩爾女士"] = { 165396 },
        ["여군주 제이나 프라우드무어"] = { 165396 },
        ["High Tinker Mekkatorque"] = { 144796 },
        ["King Mechagon"] = { 150397 },
        ["N'Zoth the Corruptor"] = { 158041 },
        -- Shadowlands
        ["Nalthor the Rimebinder"] = { 162693 },
        ["So'leah"] = { 180863 },
        ["Warbringer Mal'Korak"] = { 162819, 162818 },
        ["Sabriel the Bonecleaver"] = { 168147, 168148 },
        ["The Nine"] = { 178738 },
        ["Sylvanas Windrunner"] = { 175732 },
        ["The Jailer"] = { 180990 },
        -- Dragonflight
        ["Raszageth the Storm-Eater"] = { 189492 },
        ["Chrono-Lord Deios"] = { 199000, 209892 },
        ["Fyrakk the Blazing"] = { 204931 },
        ["Scalecommander Sarkareth"] = { 201791 },
        -- TWW
        -- Wick's Lead: journal boss 210798; 210797 alternate unit template (see sources instance_boss).
        ["Wick"] = { 210798, 210797 },
        ["The Darkness"] = { 210798, 210797 },
        ["Void Speaker Eirich"] = { 213119 },
        ["Queen Ansurek"] = { 218370 },
        ["Chrome King Gallywix"] = { 241526 },
        -- March on Quel'Danas raid — Midnight Falls (final encounter, Mythic drops mount).
        -- Difficulty gating in CollectibleSourceDB[214650].difficultyIDs = { 16 } restricts the
        -- Belo'ren mount to Mythic raid only; M+ kills sharing this npcID are filtered out.
        ["Midnight Falls"] = { 214650 },
        ["L'ura"] = { 214650 },
        -- 12.1 — Ula'tek (Mythic Venomous Abyss), Zul'jan (Mythic Altar of Fangs)
        ["Ula'tek"] = { 268956 },
        ["Zul'jan"] = { 259447 },
        ["Nek'zali the Soulcoiler"] = { 253563 },
        ["Ral'kala"] = { 258928 },
        -- Midnight zone rares (mount drops)
        ["Rhazul"] = { 248741 },
        ["Sthaarbs"] = { 234845 },
        ["Shartabb"] = { 234845 },  -- in-game display name (Karesh phase rare)
        ["Pearlescent Krolusk"] = { 232195 },
        ["Chironex"] = { 249844 },
        ["Ha'kalawe"] = { 249849 },
        ["Tallcap the Truthspreader"] = { 249902 },
        ["Queen Lashtongue"] = { 249962 },
        ["Chlorokyll"] = { 249997 },
        ["Stumpy"] = { 250086 },
        ["Serrasa"] = { 250180 },
        ["Mindrot"] = { 250226 },
        ["Dracaena"] = { 250231 },
        ["Treetop"] = { 250246 },
        ["Oro'ohna"] = { 250317 },
        ["Pterrock"] = { 250321 },
        ["Ahl'ua'huhi"] = { 250347 },
        ["Annulus the Worldshaker"] = { 250358 },
        -- Eversong Woods / Quel'Thalas
        ["Warden of Weeds"] = { 246332 },
        ["Harried Hawkstrider"] = { 246633 },
        ["Overfester Hydra"] = { 240129 },
        ["Bloated Snapdragon"] = { 250582 },
        ["Cre'van"] = { 250719 },
        ["Coralfang"] = { 250683 },
        ["Lady Liminus"] = { 250754 },
        ["Terrinor"] = { 250876 },
        ["Bad Zed"] = { 250841 },
        ["Waverly"] = { 250780 },
        ["Banuran"] = { 250826 },
        ["Lost Guardian"] = { 250806 },
        ["Duskburn"] = { 255302 },
        ["Malfunctioning Construct"] = { 255329 },
        ["Dame Bloodshed"] = { 255348 },
        -- Zul'Aman / Atal'Aman
        ["Necrohexxer Raz'ka"] = { 242023 },
        ["The Snapping Scourge"] = { 242024 },
        ["Skullcrusher Harak"] = { 242025 },
        ["Lightwood Borer"] = { 242028 },
        ["Mrrlokk"] = { 245975 },
        ["Spinefrill"] = { 242031 },
        ["Oophaga"] = { 242032 },
        ["Tiny Vermin"] = { 242033 },
        ["Voidtouched Crustacean"] = { 242034 },
        ["The Devouring Invader"] = { 242035 },
        ["Elder Oaktalon"] = { 242026 },
        ["Depthborn Eelamental"] = { 242027 },
        ["The Decaying Diamondback"] = { 245691 },
        ["Ash'an the Empowered"] = { 245692 },
        ["Poacher Rav'ik"] = { 247976 },
        -- Voidstorm / Slayer's Rise
        ["Sundereth the Caller"] = { 244272 },
        ["Territorial Voidscythe"] = { 238498 },
        ["Tremora"] = { 241443 },
        ["Screammaxa the Matriarch"] = { 256922 },
        ["Bane of the Vilebloods"] = { 256923 },
        ["Aeonelle Blackstar"] = { 256924 },
        ["Lotus Darkblossom"] = { 256925 },
        ["Queen o' War"] = { 256926 },
        ["Ravengerus"] = { 256808 },
        ["Bilemaw the Gluttonous"] = { 256770 },
        ["Nightbrood"] = { 245044 },
        ["Far'thana the Mad"] = { 256821 },
        ["Eruundi"] = { 245182 },
        ["Rakshur the Bonegrinder"] = { 257027 },
        ["Hardin Steellock"] = { 257199 },
        ["Gar'chak Skullcleave"] = { 257231 },
    },
}

-- SOURCE NORMALIZATION (typed `sources` -> legacy tables)
-- Keeps backward compatibility while allowing a single standardized source schema.
--
-- Gates belong to one source ROW: CollectibleSourceDB_Merge.lua stamps them on each drop.
local MergeDropArray = ns.CollectibleSourceMerge.MergeDropArray
ns.CollectibleSourceDB.MergeDropArray = MergeDropArray

local function ForEachID(source, singleKey, listKey, fn)
    local id = source[singleKey]
    if id ~= nil then fn(id) end
    local ids = source[listKey]
    if type(ids) == "table" then
        for i = 1, #ids do
            if ids[i] ~= nil then fn(ids[i]) end
        end
    end
end

local function ApplyTypedSources(db)
    if not db or type(db.sources) ~= "table" then return end
    -- Single source of truth: build these tables only from sources (no legacy merge).
    db.npcs = {}
    db.rares = {}
    db.objects = {}
    db.fishing = {}
    db.containers = {}
    db.zones = {}
    db.encounters = {}
    db.encounterNames = {}
    db.lockoutQuests = {}
    db.lockoutOnce = {}  -- [npcID] = true: the quest never resets (loot once per character)
    if #db.sources == 0 then return end

    for i = 1, #db.sources do
        local source = db.sources[i]
        if type(source) == "table" then
            local sourceType = source.sourceType
            local drops = type(source.drops) == "table" and source.drops or nil

            if sourceType == "instance_boss" or sourceType == "npc" then
                local npcID = tonumber(source.npcID or source.id)
                if npcID and drops then
                    local target = db.npcs[npcID] or {}
                    MergeDropArray(target, drops, source)
                    db.npcs[npcID] = target
                end
            elseif sourceType == "world_rare" then
                local npcID = tonumber(source.npcID or source.id)
                if npcID and drops then
                    local rareTarget = db.rares[npcID] or {}
                    MergeDropArray(rareTarget, drops, source)
                    db.rares[npcID] = rareTarget
                end
            elseif sourceType == "object" then
                local objectID = tonumber(source.objectID or source.id)
                if objectID and drops then
                    local target = db.objects[objectID] or {}
                    MergeDropArray(target, drops, source)
                    db.objects[objectID] = target
                end
            elseif sourceType == "container" then
                local containerItemID = tonumber(source.containerItemID or source.itemID or source.id)
                if containerItemID and drops then
                    local entry = db.containers[containerItemID] or {}
                    local target = entry.drops or entry
                    if type(target) ~= "table" then target = {} end
                    MergeDropArray(target, drops, source)
                    db.containers[containerItemID] = { drops = target }
                end
            elseif sourceType == "fishing" then
                if drops then
                    ForEachID(source, "mapID", "mapIDs", function(rawMapID)
                        local mapID = tonumber(rawMapID)
                        if mapID then
                            local target = db.fishing[mapID] or {}
                            MergeDropArray(target, drops, source)
                            db.fishing[mapID] = target
                        end
                    end)
                end
            elseif sourceType == "zone_drop" then
                if drops then
                    ForEachID(source, "mapID", "mapIDs", function(rawMapID)
                        local mapID = tonumber(rawMapID)
                        if mapID then
                            local existing = db.zones[mapID]
                            local zoneEntry
                            if type(existing) == "table" and existing.drops then
                                zoneEntry = existing
                            else
                                zoneEntry = { drops = type(existing) == "table" and existing or {} }
                            end
                            MergeDropArray(zoneEntry.drops, drops, source)
                            if source.raresOnly then zoneEntry.raresOnly = true end
                            if source.hostileOnly then zoneEntry.hostileOnly = true end
                            db.zones[mapID] = zoneEntry
                        end
                    end)
                end
            elseif sourceType == "encounter" then
                local encounterID = tonumber(source.encounterID or source.id)
                if encounterID and type(source.npcIDs) == "table" and #source.npcIDs > 0 then
                    db.encounters[encounterID] = source.npcIDs
                end
            elseif sourceType == "encounter_name" then
                local encounterName = source.encounterName or source.name
                if type(encounterName) == "string" and encounterName ~= "" and type(source.npcIDs) == "table" and #source.npcIDs > 0 then
                    db.encounterNames[encounterName] = source.npcIDs
                end
            elseif sourceType == "lockout_quest" then
                local npcID = tonumber(source.npcID or source.id)
                if npcID then
                    if source.questID then
                        db.lockoutQuests[npcID] = source.questID
                    elseif type(source.questIDs) == "table" and #source.questIDs > 0 then
                        db.lockoutQuests[npcID] = source.questIDs
                    end
                    if source.once then db.lockoutOnce[npcID] = true end
                end
            end
        end
    end
end

-- Fold in the satellite row lists (earlier in the TOC) before typed-source normalization, so their
-- rows flow through the same npcs/containers/zones build.
for _, field in ipairs({ "CollectibleSourceDB_BackfillSources", "CollectibleSourceDB_LockoutSources", "CollectibleSourceDB_VerifiedSources" }) do
    local rows = ns[field]
    if type(rows) == "table" then
        local sources = ns.CollectibleSourceDB.sources
        for i = 1, #rows do sources[#sources + 1] = rows[i] end
        ns[field] = nil
    end
end

--[[
    Game-type scope of the drop list.
      Retail   every source except `foreverOnly` rows (vanilla Zul'Gurub, which retail rebuilt).
      Forever  only sources that can drop a vanilla-era collectible (FOREVER_DROP_ITEMS); their
               statisticIds are dropped so misses count on loot / kill (the retail Statistics ids
               are not shown to exist here), and the retail-only legacy npc table and slot-outcome
               rules (Midnight / War Within raids) are cleared. A Forever-era drop to add later:
               put its item id in FOREVER_DROP_ITEMS (and its source row in sources[]).
]]
local FOREVER_DROP_ITEMS = {
    [13335] = true,                                             -- Deathcharger's Reins (Rivendare)
    [19872] = true, [19902] = true,                             -- ZG raptor, ZG tiger
    [21218] = true, [21321] = true, [21323] = true, [21324] = true, -- Qiraji Resonating Crystals (AQ40)
    -- Vanilla world / dungeon pets (CollectibleSourceDB_Backfill Pets/Classic)
    [8491] = true, [8492] = true, [8494] = true, [8498] = true, [8499] = true,
    [10822] = true, [11474] = true, [20769] = true,
}

--[[
    Forever answers C_Map.GetBestMapForUnit with the Classic uiMapID range (1453 measured in-game,
    2026-11-12), not retail's. Zone rows written with retail ids are re-pointed at the Classic zone
    (warcraft.wiki.gg UiMapID, Classic + Retail tables). Retail splits Stranglethorn in three;
    Classic has the one zone.
]]
local RETAIL_TO_CLASSIC_MAP = {
    [25] = 1424,                                -- Hillsbrad Foothills
    [56] = 1437,                                -- Wetlands
    [69] = 1444,                                -- Feralas
    [50] = 1434, [210] = 1434, [224] = 1434,    -- Northern / Cape of / Stranglethorn Vale
}

local function ToClassicMapIDs(source)
    local ids = source.mapIDs or (source.mapID and { source.mapID })
    if type(ids) ~= "table" then return end
    local out, seen = {}, {}
    for i = 1, #ids do
        local id = RETAIL_TO_CLASSIC_MAP[ids[i]] or ids[i]
        if not seen[id] then seen[id] = true; out[#out + 1] = id end
    end
    source.mapIDs, source.mapID = out, nil
end

local function ScopeSourcesToGameType(db)
    local caps = ns.Capabilities
    local forever = caps and caps.Supports and not caps:Supports("tryCounterRetailSources")
    local kept = {}
    for i = 1, #db.sources do
        local source = db.sources[i]
        if type(source) == "table" then
            if forever then
                local drops = source.drops
                local any = false
                for d = 1, (type(drops) == "table" and #drops or 0) do
                    if drops[d] and FOREVER_DROP_ITEMS[tonumber(drops[d].itemID) or 0] then any = true break end
                end
                if any then
                    source.statisticIds = nil
                    if source.sourceType == "zone_drop" or source.sourceType == "fishing" then
                        ToClassicMapIDs(source)
                    end
                    kept[#kept + 1] = source
                end
            elseif not source.foreverOnly then
                kept[#kept + 1] = source
            end
        end
    end
    db.sources = kept
    if forever then
        db.legacyNpcs = nil
        db.instanceBossSlotOutcomeRules = {}
        db.anyBossDifficultyDrops = {}  -- no Timewalking in Forever / Classic flavors
    end
end
ScopeSourcesToGameType(ns.CollectibleSourceDB)

ApplyTypedSources(ns.CollectibleSourceDB)

-- Merge deprecated legacy* tables into runtime npcs/rares/... so existing data still works.
-- Do not add to legacy*; add only to sources. Legacy tables will be removed once migrated.
-- Merge remaining legacyNpcs into runtime db.npcs.
-- Will be removed once legacyNpcs is fully migrated to sources[].
local function MergeLegacyNpcs(db)
    if not db or type(db.legacyNpcs) ~= "table" then return end
    for npcID, data in pairs(db.legacyNpcs) do
        if type(data) == "table" then
            local target = db.npcs[npcID] or {}
            MergeDropArray(target, data, data)
            db.npcs[npcID] = target
        end
    end
end
MergeLegacyNpcs(ns.CollectibleSourceDB)
ns.CollectibleSourceMerge.ApplyBossAliases(ns.CollectibleSourceDB, ns.CollectibleSourceDB_BossNpcAliases)

-- "Contained in : <container>" label. GetItemInfo returns nil until the client has the container cached;
-- the lazy indexes below used to keep the bare "Contained in" for the whole session. Now an unresolved
-- label is recorded as pending, a load is requested while building, and the lookup retries it (2026-10-22).
local function ContainerSourceLabel(containerItemID, requestLoad)
    local containerName = GetItemInfo and GetItemInfo(containerItemID)
    if not (issecretvalue and issecretvalue(containerName)) and containerName and containerName ~= "" then
        return "Contained in : " .. containerName, true
    end
    if requestLoad and C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, containerItemID)
    end
    return "Contained in", false
end

local function ResolvePendingContainerLabel(idx, pending, key)
    local containerItemID = pending and pending[key]
    if not containerItemID then return end
    local label, resolved = ContainerSourceLabel(containerItemID, false)
    if resolved then
        idx[key] = label
        pending[key] = nil
    end
end

-- TOY SOURCE LOOKUP (for Plans + Collections)
-- Returns display string when this toy is in the DB (npc/container/zone/fishing/rare).
-- Used to enrich tooltip source when Blizzard returns "Toy Collection".
-- Uses lazy-built O(1) index so repeated lookups do not scan all tables.
function ns.CollectibleSourceDB.GetSourceStringForToy(itemID)
    if not itemID or type(itemID) ~= "number" then return nil end
    local db = ns.CollectibleSourceDB
    if not db then return nil end

    -- Lazy-build index once: itemID -> sourceString (O(1) lookup, one-time O(n) build)
    if not db._toySourceByItemID then
        local dropLabel = (ns.L and ns.L["SOURCE_TYPE_DROP"]) or BATTLE_PET_SOURCE_1 or "Drop"
        local zoneDrop = (ns.L and ns.L["ZONE_DROP"]) or "Zone drop"
        local fishing = (ns.L and ns.L["FISHING"]) or "Fishing"
        local idx = {}
        local pendingContainer = {}
        local function npcIDToName(npcID)
            if not db.npcNameIndex then return nil end
            for name, ids in pairs(db.npcNameIndex) do
                if ids then
                    for i = 1, #ids do
                        if ids[i] == npcID then return name end
                    end
                end
            end
            return nil
        end
        -- Build index from all sources (first match wins; npcs/rares use name when available)
        if db.npcs then
            for npcID, list in pairs(db.npcs) do
                if type(list) == "table" then
                    for j = 1, #list do
                        local d = list[j]
                        if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                            local name = npcIDToName(npcID)
                            idx[d.itemID] = name and (dropLabel .. " : " .. name) or (dropLabel .. " (NPC " .. tostring(npcID) .. ")")
                        end
                    end
                end
            end
        end
        if db.rares then
            for npcID, list in pairs(db.rares) do
                if type(list) == "table" then
                    for j = 1, #list do
                        local d = list[j]
                        if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                            local name = npcIDToName(npcID)
                            idx[d.itemID] = name and (dropLabel .. " : " .. name) or (dropLabel .. " (NPC " .. tostring(npcID) .. ")")
                        end
                    end
                end
            end
        end
        if db.containers then
            for containerItemID, data in pairs(db.containers) do
                if data and data.drops then
                    for j = 1, #data.drops do
                        local d = data.drops[j]
                        if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                            local label, resolved = ContainerSourceLabel(containerItemID, true)
                            idx[d.itemID] = label
                            if not resolved then pendingContainer[d.itemID] = containerItemID end
                        end
                    end
                end
            end
        end
        if db.zones then
            for mapID, data in pairs(db.zones) do
                if data then
                    local drops = data.drops or data
                    if type(drops) == "table" then
                        for j = 1, #drops do
                            local d = drops[j]
                            if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                                idx[d.itemID] = zoneDrop
                            end
                        end
                    end
                end
            end
        end
        if db.fishing then
            for mapID, list in pairs(db.fishing) do
                if type(list) == "table" then
                    for j = 1, #list do
                        local d = list[j]
                        if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                            idx[d.itemID] = fishing
                        end
                    end
                end
            end
        end
        if db.objects then
            for objectID, list in pairs(db.objects) do
                if type(list) == "table" then
                    for j = 1, #list do
                        local d = list[j]
                        if d and d.type == "toy" and d.itemID and not idx[d.itemID] then
                            idx[d.itemID] = dropLabel .. " (Object " .. tostring(objectID) .. ")"  -- objectID has no colon
                        end
                    end
                end
            end
        end
        db._toySourceByItemID = idx
        db._toySourcePendingContainer = pendingContainer
    end

    ResolvePendingContainerLabel(db._toySourceByItemID, db._toySourcePendingContainer, itemID)
    return db._toySourceByItemID[itemID]
end

-- MOUNT SOURCE LOOKUP (for Plans when API returns empty)
-- Returns display string when mount is in DB (fishing, zone_drop, npc, etc.).
-- Used when C_MountJournal.GetMountInfoExtraByID returns empty (e.g. Nether-Swept Drake).
-- Lazy-builds mountID -> sourceString index via GetMountFromItem(itemID).
function ns.CollectibleSourceDB.GetSourceStringForMount(mountID)
    if not mountID or type(mountID) ~= "number" then return nil end
    local db = ns.CollectibleSourceDB
    if not db then return nil end
    if not C_MountJournal or not C_MountJournal.GetMountFromItem then return nil end

    if ns.EnsureBlizzardCollectionsLoaded then ns.EnsureBlizzardCollectionsLoaded() end

    if not db._mountSourceByMountID then
        local dropLabel = (ns.L and ns.L["SOURCE_TYPE_DROP"]) or BATTLE_PET_SOURCE_1 or "Drop"
        local zoneDrop = (ns.L and ns.L["ZONE_DROP"]) or "Zone drop"
        local fishing = (ns.L and ns.L["FISHING"]) or "Fishing"
        local idx = {}
        local pendingContainer = {}
        local currentContainer -- set while a container with an unresolved name is collected
        local function addMount(itemID, sourceStr)
            if not itemID then return end
            local mID = C_MountJournal.GetMountFromItem(itemID)
            if not (issecretvalue and issecretvalue(mID)) and mID and not idx[mID] then
                idx[mID] = sourceStr
                if currentContainer then pendingContainer[mID] = currentContainer end
            end
        end
        local function collectMountsFromDrops(drops, sourceStr)
            if not drops or type(drops) ~= "table" then return end
            for j = 1, #drops do
                local d = drops[j]
                if d then
                    if d.type == "mount" and d.itemID then
                        addMount(d.itemID, sourceStr)
                    end
                    if d.yields and type(d.yields) == "table" then
                        for k = 1, #d.yields do
                            local y = d.yields[k]
                            if y and y.type == "mount" and y.itemID then
                                addMount(y.itemID, sourceStr)
                            end
                        end
                    end
                end
            end
        end
        local function npcIDToName(npcID)
            if not db.npcNameIndex then return nil end
            for name, ids in pairs(db.npcNameIndex or {}) do
                if ids then
                    for i = 1, #ids do
                        if ids[i] == npcID then return name end
                    end
                end
            end
            return nil
        end
        if db.npcs then
            for npcID, list in pairs(db.npcs) do
                if type(list) == "table" then
                    local name = npcIDToName(npcID)
                    local src = name and (dropLabel .. " : " .. name) or (dropLabel .. " (NPC " .. tostring(npcID) .. ")")
                    collectMountsFromDrops(list, src)
                end
            end
        end
        if db.rares then
            for npcID, list in pairs(db.rares) do
                if type(list) == "table" then
                    local name = npcIDToName(npcID)
                    local src = name and (dropLabel .. " : " .. name) or (dropLabel .. " (NPC " .. tostring(npcID) .. ")")
                    collectMountsFromDrops(list, src)
                end
            end
        end
        if db.fishing then
            for mapID, list in pairs(db.fishing) do
                if type(list) == "table" then
                    collectMountsFromDrops(list, fishing)
                end
            end
        end
        if db.zones then
            for zMapID, data in pairs(db.zones) do
                local drops = data and (data.drops or data)
                if type(drops) == "table" then
                    collectMountsFromDrops(drops, zoneDrop)
                end
            end
        end
        if db.containers then
            for containerItemID, cData in pairs(db.containers) do
                if cData and cData.drops then
                    local src, resolved = ContainerSourceLabel(containerItemID, true)
                    currentContainer = (not resolved) and containerItemID or nil
                    collectMountsFromDrops(cData.drops, src)
                    currentContainer = nil
                end
            end
        end
        if db.objects then
            for objectID, list in pairs(db.objects) do
                if type(list) == "table" then
                    collectMountsFromDrops(list, dropLabel .. " (Object " .. tostring(objectID) .. ")")
                end
            end
        end
        db._mountSourceByMountID = idx
        db._mountSourcePendingContainer = pendingContainer
    end

    ResolvePendingContainerLabel(db._mountSourceByMountID, db._mountSourcePendingContainer, mountID)
    return db._mountSourceByMountID[mountID]
end

-- Drop rates LUT (per-kill/per-attempt community-documented rates).
-- Keyed by collectible itemID. Values are probabilities in (0, 1].
-- Used for "What a grind" messaging, tooltips, and cumulative probability calculation:
-- Cumulative P(obtained by N tries) = 1 - (1 - rate)^tries.
ns.CollectibleSourceDB.dropRates = {
    -- Classic / Vanilla
    [13335] = 0.01, -- Deathcharger's Reins (Baron Rivendare, Stratholme)
    [21218] = 0.1, -- Blue Qiraji Resonating Crystal (AQ40 trash)
    [21321] = 0.015, -- Red Qiraji Resonating Crystal (AQ40 rare drop)
    [21323] = 0.1, -- Green Qiraji Resonating Crystal (AQ40 trash)
    [21324] = 0.1, -- Yellow Qiraji Resonating Crystal (AQ40 trash)
    [30480] = 0.007, -- Fiery Warhorse's Reins (Attumen the Huntsman, Karazhan)
    -- TBC
    [32458] = 0.013, -- Ashes of Al'ar (Kael'thas Sunstrider, Tempest Keep)
    [32768] = 0.013, -- Reins of the Raven Lord (Anzu, Sethekk Halls Heroic)
    [35513] = 0.013, -- Swift White Hawkstrider (Kael'thas Sunstrider, Magisters' Terrace Heroic)
    -- WotLK
    [37012] = 0.005, -- The Horseman's Reins (Headless Horseman, Hallow's End)
    [37828] = 0.03, -- Great Brewfest Kodo (Coren Direbrew, Brewfest)
    [33977] = 0.03, -- Swift Brewfest Ram (Coren Direbrew, Brewfest)
    [43698] = 0.001, -- Giant Sewer Rat (Dalaran Sewers Fishing)
    [43952] = 0.04, -- Reins of the Azure Drake (Malygos, Eye of Eternity)
    [43953] = 0.04, -- Reins of the Blue Drake (Malygos, Eye of Eternity)
    [43954] = 0.04, -- Reins of the Twilight Drake (Sartharion 3D, Obsidian Sanctum)
    [43959] = 0.01, -- Reins of the Grand Black War Mammoth (Vault of Archavon Alliance)
    [43962] = 0.01, -- Reins of the White Polar Bear (Hyldnir Spoils container)
    [44083] = 0.01, -- Reins of the Grand Black War Mammoth (Vault of Archavon Horde)
    [44151] = 0.013, -- Reins of the Blue Proto-Drake (Skadi the Ruthless, Utgarde Pinnacle)
    [44707] = 0.02, -- Reins of the Green Proto-Drake (Mysterious Egg container)
    [45693] = 0.01, -- Mimiron's Head (Yogg-Saron 0-Keepers, Ulduar)
    [46109] = 0.00014, -- Sea Turtle (Northrend / Retail Fishing pools)
    [49636] = 0.015, -- Reins of the Onyxian Drake (Onyxia, Onyxia's Lair)
    [43986] = 0.04, -- Reins of the Black Drake (Sartharion 3D 10-man)
    [50250] = 0.0003, -- X-45 Heartbreaker (Apothecary Hummel, Love is in the Air)
    [50818] = 0.01, -- Invincible's Reins (The Lich King 25H, Icecrown Citadel)
    -- Cataclysm
    [63040] = 0.01, -- Reins of the Drake of the North Wind (Altairus, Vortex Pinnacle)
    [63041] = 0.01, -- Reins of the Drake of the South Wind (Al'Akir, Throne of the Four Winds)
    [63043] = 0.01, -- Reins of the Vitreous Stone Drake (Slabhide, Stonecore)
    [68823] = 0.01, -- Armored Razzashi Raptor (Bloodlord Mandokir, Zul'Gurub)
    [68824] = 0.01, -- Swift Zulian Panther (High Priestess Kilnara, Zul'Gurub)
    [69224] = 0.01, -- Smoldering Egg of Millagazor (Ragnaros, Firelands)
    [71665] = 0.01, -- Flametalon of Alysrazor (Alysrazor, Firelands)
    [77067] = 0.01, -- Reins of the Blazing Drake (Madness of Deathwing, Dragon Soul)
    [77069] = 0.01, -- Life-Binder's Handmaiden (Madness of Deathwing Heroic, Dragon Soul)
    [78919] = 0.01, -- Experiment 12-B (Ultraxion, Dragon Soul)
    -- MoP
    [87771] = 0.01, -- Reins of the Heavenly Onyx Cloud Serpent (Sha of Anger, Kun-Lai)
    [87777] = 0.01, -- Reins of the Astral Cloud Serpent (Elegon, Mogu'shan Vaults)
    [89783] = 0.01, -- Son of Galleon's Saddle (Galleon, Valley of the Four Winds)
    [93666] = 0.01, -- Spawn of Horridon (Horridon, Throne of Thunder)
    [94228] = 0.01, -- Reins of the Cobalt Primordial Direhorn (Oondasta, Isle of Giants)
    [94229] = 0.05, -- Reins of the Slate Primordial Direhorn (Zandalari Warbringer)
    [94230] = 0.05, -- Reins of the Amber Primordial Direhorn (Zandalari Warbringer)
    [94231] = 0.05, -- Reins of the Jade Primordial Direhorn (Zandalari Warbringer)
    [95057] = 0.01, -- Reins of the Thundering Cobalt Cloud Serpent (Nalak, Isle of Thunder)
    [95059] = 0.01, -- Clutch of Ji-Kun (Ji-Kun, Throne of Thunder)
    [104253] = 0.01, -- Kor'kron Juggernaut (Garrosh Hellscream Mythic, Siege of Orgrimmar)
    [104269] = 0.01, -- Reins of the Thundering Onyx Cloud Serpent (Huolon, Timeless Isle)
    -- WoD
    [116658] = 0.05, -- Tundra Icehoof (Cera rare, Frostfire Ridge)
    [116660] = 0.01, -- Ironhoof Destroyer (Blackhand Mythic, Blackrock Foundry)
    [116663] = 0.03, -- Shadowhide Pearltusk (Garrison Invasion Strongbox)
    [116669] = 0.03, -- Armored Razorback (Garrison Invasion Strongbox)
    [116673] = 0.03, -- Giant Coldsnout (Garrison Invasion Strongbox)
    [116771] = 0.01, -- Solar Spirehawk (Rukhmar, Spires of Arak)
    [116779] = 0.03, -- Garn Steelmaw (Garrison Invasion Strongbox)
    [116780] = 0.05, -- Warsong Direfang (Nakk the Thunderer type / Nagrand rares)
    [116786] = 0.03, -- Smoky Direwolf (Garrison Invasion Strongbox)
    [123890] = 0.01, -- Felsteel Annihilator (Archimonde Mythic, Hellfire Citadel)
    -- Legion
    [137574] = 0.01, -- Living Infernal Core (Gul'dan Normal/Heroic/Mythic, Nighthold)
    [137575] = 0.01, -- Fiendish Hellfire Core (Gul'dan Mythic, Nighthold)
    [142236] = 0.01, -- Midnight's Eternal Reins (Attumen the Huntsman, Return to Karazhan)
    [142552] = 0.2, -- Smoldering Ember Wyrm (Nightbane, Return to Karazhan)
    [143643] = 0.01, -- Abyss Worm (Mistress Sassz'ine, Tomb of Sargeras)
    [143764] = 0.05, -- Leywoven Flying Carpet (Nightfallen Paragon Cache)
    [147804] = 0.05, -- Wild Dreamrunner (Dreamweavers Paragon Cache)
    [147805] = 0.05, -- Valarjar Stormwing (Valarjar Paragon Cache)
    [147806] = 0.05, -- Cloudwing Hippogryph (Farondis Paragon Cache)
    [147807] = 0.05, -- Highmountain Elderhorn (Highmountain Paragon Cache)
    [152789] = 0.01, -- Shackled Ur'zul (Argus the Unmaker Mythic, Antorus)
    [152790] = 0.03, -- Vile Fiend (Houndmaster Kerrax rare, Antoran Wastes)
    [152814] = 0.03, -- Maddened Chaosrunner (Wrangler Kravos rare, Mac'Aree)
    [152816] = 0.01, -- Antoran Charhound (Felhounds of Sargeras, Antorus)
    [152840] = 0.05, -- Scintillating Mana Ray (Fel-Spotted Egg)
    [152841] = 0.05, -- Felglow Mana Ray (Fel-Spotted Egg)
    [152842] = 0.05, -- Vibrant Mana Ray (Fel-Spotted Egg)
    [152843] = 0.05, -- Darkspore Mana Ray (Fel-Spotted Egg)
    [152844] = 0.05, -- Lambent Mana Ray (Fel-Spotted Egg)
    [152903] = 0.03, -- Biletooth Gnasher (Puscilla rare, Antoran Wastes)
    [152904] = 0.03, -- Acid Belcher (Skreeg the Devourer rare, Mac'Aree)
    [152905] = 0.03, -- Crimson Slavermaw (Blistermaw rare, Antoran Wastes)
    [152912] = 0.00025, -- Pond Nettle (Argus / Legion Fishing)
    [153042] = 0.05, -- Glorious Felcrusher (Army of the Light Paragon Cache)
    [153043] = 0.05, -- Blessed Felcrusher (Army of the Light Paragon Cache)
    [153044] = 0.05, -- Avenging Felcrusher (Army of the Light Paragon Cache)
    -- BfA
    [159842] = 0.01, -- Sharkbait's Favorite Crackers (Harlan Sweete, Freehold)
    [159921] = 0.01, -- Mummified Raptor Skull (King Dazar, Kings' Rest)
    [160829] = 0.01, -- Underrot Crawg Harness (Unbound Abomination, Underrot)
    [163131] = 0.0002, -- Great Sea Ray (BfA Open Water Fishing)
    [163573] = 0.0003, -- Goldenmane's Reins (Stormsong Valley World Drop BoE)
    [163574] = 0.0003, -- Chewed-On Reins of the Terrified Pack Mule (Drustvar World Drop BoE)
    [163575] = 0.0003, -- Reins of a Tamed Bloodfeaster (Nazmir World Drop BoE)
    [163576] = 0.0003, -- Captured Dune Scavenger (Vol'dun World Drop BoE)
    [163578] = 0.03, -- Broken Highland Mustang (Knight-Captain Aldrin rare, Arathi Highlands)
    [163579] = 0.03, -- Highland Mustang (Doomrider Helgrim rare, Arathi Highlands)
    [163644] = 0.03, -- Swift Albino Raptor (Beastcaller Kraz rare, Arathi Highlands)
    [163645] = 0.03, -- Skullripper (Skullripper rare, Arathi Highlands)
    [163646] = 0.03, -- Lil' Donkey (Overseer Krix rare, Arathi Highlands)
    [163706] = 0.03, -- Witherbark Direwing (Nimar the Slayer rare, Arathi Highlands)
    [166428] = 0.03, -- Blackpaw (Agathe Wyrmwood rare, Darkshore)
    [166432] = 0.03, -- Ashenvale Chimaera (Alash'anir rare, Darkshore)
    [166434] = 0.03, -- Captured Umber Nightsaber (Athil Dewfire rare, Darkshore)
    [166435] = 0.03, -- Kaldorei Nightsaber (Shadowclaw rare, Darkshore)
    [166437] = 0.03, -- Captured Kaldorei Nightsaber (Croz Bloodrage rare, Darkshore)
    [166438] = 0.03, -- Caged Bear (Morbent Fel type / Darkshore rares)
    [166518] = 0.01, -- G.M.O.D. (High Tinker Mekkatorque / Opulence, Battle of Dazar'alor)
    [166705] = 0.01, -- Glacial Tidestorm (Lady Jaina Proudmoore Mythic, Battle of Dazar'alor)
    [166803] = 0.03, -- Umber Nightsaber (Magram rare, Darkshore)
    [168370] = 0.005, -- Rusted Keys to the Junkheap Drifter (Rustfeather rare, Mechagon)
    [168823] = 0.005, -- Rusty Mechanocrawler (Arachnoid Harvester rare, Mechagon)
    [168826] = 0.01, -- Mechagon Peacekeeper (HK-8 Aerial Oppression Unit, Operation: Mechagon)
    [169163] = 0.005, -- Silent Glider (Soundless rare, Nazjatar)
    [169198] = 0.03, -- Royal Snapdragon (Nazjatar Paragon Cache)
    [173887] = 0.03, -- Clutch of Ha-Li (Ha-Li rare, Vale of Eternal Blossoms)
    [174641] = 0.03, -- Reins of the Drake of the Four Winds (Ishak of the Four Winds rare, Uldum)
    [174653] = 0.01, -- Mail Muncher (Mailbox rare event, Horrific Visions)
    [174753] = 0.03, -- Waste Marauder (Vulture rare, Uldum Assaults)
    [174769] = 0.03, -- Malevolent Drone (Corpse Eater rare, Uldum Assaults)
    [174840] = 0.03, -- Xinlao (Anh-De the Loyal rare, Vale of Eternal Blossoms)
    [174841] = 0.03, -- Ren's Stalwart Hound (Houndmaster Ren rare, Vale of Eternal Blossoms)
    [174842] = 0.03, -- Slightly Damp Pile of Fur (Dunegorger Kraulok rare, Vol'dun)
    [174872] = 0.01, -- Ny'alotha Allseer (N'Zoth the Corruptor Mythic, Ny'alotha)
    -- Shadowlands
    [180461] = 0.02, -- Horrid Dredwing (Harika the Horrid rare, Revendreth)
    [180581] = 0.02, -- Hopecrusher Gargon (Hopecrusher rare, Revendreth)
    [180582] = 0.02, -- Endmire Flyer Tether (Famu the Infinite rare, Revendreth)
    [180583] = 0.02, -- Impressionable Gorger Spawn (Worldedge Gorger rare, Revendreth)
    [180730] = 0.02, -- Wild Glimmerfur Prowler (Valfir the Unrelenting rare, Ardenweald)
    [180773] = 0.02, -- Sundancer (Sundancer rare, Bastion)
    [181815] = 0.02, -- Armored Bonehoof Tauralus (Tahonta rare, Maldraxxus)
    [181819] = 0.01, -- Marrowfang's Reins (Nalthor the Simecaller, Necrotic Wake)
    [182075] = 0.02, -- Bonehoof Tauralus (Tahonta rare, Maldraxxus)
    [182079] = 0.02, -- Slime-Covered Reins of the Hulking Deathroc (Violet Mistake rare, Maldraxxus)
    [182080] = 0.02, -- Predatory Plagueroc (Gieger rare, Maldraxxus)
    [182081] = 0.02, -- Reins of the Colossal Slaughterclaw (Necroray / Theater of Pain rares)
    [182084] = 0.02, -- Gorespine (Nerissa Heartless rare, Maldraxxus)
    [182085] = 0.02, -- Blisterback Bloodtusk (Warbringer Mal'Korak rare, Maldraxxus)
    [182589] = 0.02, -- Loyal Gorger (Impressionable Gorger Spawn, Worldedge Gorger)
    [182650] = 0.02, -- Arboreal Gulper (Wildseed / Ardenweald rares)
    [183800] = 0.03, -- Amber Ardenmoth (Wild Hunt Paragon Cache)
    [184062] = 0.02, -- Gnawed Reins of the Battle-Bound Warhound (Theater of Pain rare elites)
    [184160] = 0.03, -- Bulbous Necroray (Oozing Necroray Egg container)
    [184161] = 0.03, -- Infested Necroray (Oozing Necroray Egg container)
    [184162] = 0.03, -- Pestilent Necroray (Oozing Necroray Egg container)
    [184167] = 0.01, -- Mawsworn Soulhunter (Gorged Shadehound rare, The Maw)
    [185996] = 0.03, -- Harvester's Dredwing Saddle (Court of Harvesters Paragon Cache)
    [186000] = 0.03, -- Legsplitter War Harness (Undying Army Paragon Cache)
    [186103] = 0.03, -- Undying Darkhound's Harness (Undying Army Paragon Cache)
    [186489] = 0.02, -- Lord of the Corpseflies (Small Corpsefly Egg, Fleshwing)
    [186638] = 0.01, -- Cartel Master's Gearglider (So'leah, Tazavesh the Veiled Market)
    [186641] = 0.03, -- Tamed Mauler Harness (Death's Advance Paragon Cache)
    [186642] = 0.01, -- Vengeance's Reins (Sylvanas Windrunner Mythic, Sanctum of Domination)
    [186644] = 0.03, -- Beryl Shardhide (Death's Advance Supplies container)
    [186645] = 0.02, -- Crimson Shardhide (Malbog rare, Korthia)
    [186649] = 0.03, -- Fierce Razorwing (Death's Advance Supplies container)
    [186652] = 0.02, -- Garnet Razorwing (Reliwik the Defiant rare, Korthia)
    [186656] = 0.01, -- Sanctum Gloomcharger's Reins (The Nine, Sanctum of Domination)
    [186657] = 0.03, -- Soulbound Gloomcharger's Reins (Maw / Korthia Supply Cache)
    [186659] = 0.01, -- Fallen Charger's Reins (Fallen Charger rare, The Maw)
    [187183] = 0.02, -- Rampaging Mauler (Konthrogz the Obliterator rare, Korthia)
    [187662] = 0.001, -- Strange Goop (Zereth Mortis Fishing)
    [190765] = 0.02, -- Iska's Mawrat Leash (Rhuv the Gorger / ZM rares)
    [190768] = 0.01, -- Fractal Cypher of the Zereth Overseer (The Jailer Mythic, Sepulcher)
    -- Dragonflight
    [192764] = 0.02, -- Verdant Skitterfly (Dragon Isles Expedition / World Object)
    [192772] = 0.02, -- Ancient Salamanther (Dragon Isles Cave rares)
    [192791] = 0.03, -- Plainswalker Bearer (Maruuk Centaur Paragon Cache)
    [201440] = 0.02, -- Reins of the Liberated Slyvern (Breezebiter rare, The Azure Span)
    [201790] = 0.01, -- Renewed Proto-Drake: Embodiment of the Storm-Eater (Raszageth Mythic, Vault of the Incarnates)
    [205203] = 0.02, -- Cobalt Shalewing (Karokta rare, Zaralek Cavern)
    [205876] = 0.01, -- Highland Drake: Embodiment of the Hellforged (Scalecommander Sarkareth Mythic, Aberrus)
    [208216] = 0.01, -- Reins of the Quantum Courser (Chrono-Lord Deios, Dawn of the Infinite)
    [210061] = 0.01, -- Reins of Anu'relos, Flame's Guidance (Fyrakk Mythic, Amirdrassil)
    [212645] = 0.02, -- Clayscale Hornstrider (Emerald Dream rare vignettes)
    -- The War Within & Season 1-2
    [221765] = 0.01, -- Stonevault Mechsuit (Speaker Brokk / E.D.N.A., The Stonevault)
    [223270] = 0.01, -- Alunira (Alunira / Storm Vessel, Isle of Dorn)
    [223315] = 0.03, -- Beledar's Spawn (Beledar's Spawn rare, Hallowfall)
    [223318] = 0.03, -- Dauntless Imperial Lynx (Hallowfall Arathi Supplies container)
    [223501] = 0.03, -- Regurgitated Mole Reins (The Ringing Deeps rare vignettes)
    [224025] = 0.01, -- Crackling Shard (Isle of Dorn Rares)
    [224147] = 0.01, -- Reins of the Sureki Skyrazor (Queen Ansurek Mythic, Nerub-ar Palace)
    [224150] = 0.01, -- Siesbarg (Tka'ktath rare, Azj-Kahet)
    [225548] = 0.01, -- Wick's Lead (The Darkness, Darkflame Cleft)
    [225952] = 0.01, -- Vial of Tka'ktath's Blood (Tka'ktath rare, Azj-Kahet)
    [226683] = 0.01, -- Malfunctioning Mechsuit (The Stonevault)
    [229937] = 0.03, -- Blackwater Bonecrusher (Undermine Blackwater Supply container)
    [229941] = 0.01, -- Innovation Investigator (Undermine Dungeon / Gallagio rare)
    [229943] = 0.03, -- Steamwheedle Supplier (Steamwheedle Supply container)
    [229949] = 0.03, -- Personalized Goblin S.C.R.A.P.per (Undermine S.C.R.A.P. container)
    [229951] = 0.03, -- Venture Co-ordinator (Venture Co. Supply container)
    [229952] = 0.01, -- Asset Advocator (Undermine Encounter drop)
    [229953] = 0.03, -- Salvaged Goblin Gazillionaire's Flying Machine (Undermine rare drops)
    [229954] = 0.01, -- Margin Manipulator (Undermine Encounter drop)
    [229955] = 0.03, -- Darkfuse Spy-Eye (Undermine rare drops)
    [229957] = 0.03, -- Bilgewater Bombardier (Bilgewater Supply container)
    [232840] = 0.02, -- Mechagopher (Undermine Rare Pet)
    [232841] = 0.02, -- Professor Punch (Undermine Rare Pet)
    [232842] = 0.02, -- Crimson Mechasaur (Undermine Rare Pet)
    [232846] = 0.02, -- Steamwheedle Flunkie (Undermine Rare Pet)
    [232849] = 0.02, -- Venture Companyman (Undermine Rare Pet)
    [232850] = 0.02, -- Blackwater Kegmover (Undermine Rare Pet)
    [233064] = 0.03, -- Bronze Goblin Waveshredder (Undermine Waveshredder container)
    [234741] = 0.02, -- Miscellaneous Mechanica (Undermine Quest/Starter item)
    [235658] = 0.01, -- Spring Butterfly (Brightly Colored Egg, Noblegarden)
    [236960] = 0.03, -- Prototype A.S.M.R. (Chrome King Gallywix, Liberation of Undermine)
    [239563] = 0.03, -- Shadowbound Leash (Hallowfall 11.1.5 Supply container)
    [242734] = 0.03, -- Curious Slateback (Karesh Curious Cache container)
    [246067] = 0.03, -- Pearlescent Krolusk (Karesh World Rare drop)
    [246160] = 0.03, -- Sthaarbs's Last Lunch (Karesh Sthaarbs rare)
    [246590] = 0.5, -- Ashes of Belo'ren (Midnight Falls Mythic raid, ~50% per-player)
    [246735] = 0.01, -- Rootstalker Grimlynx (Zul'Aman / Midnight dungeon drop)
    [247721] = 0.01, -- The Headless Horseman's Ghoulish Charger (Hallow's End modern box)
    [248761] = 0.015, -- Brewfest Bomber (Coren Direbrew Keg-Shaped Chest)
    [252012] = 0.01, -- Vibrant Petalwing (Midnight Encounter drop)
    [257085] = 0.0015, -- Augmented Stormray (Voidstorm rares; Wowhead 124 in 86000)
    [257147] = 0.01, -- Cobalt Dragonhawk (Midnight Encounter drop)
    [257152] = 0.01, -- Amani Sharptalon (Midnight Encounter drop)
    [257156] = 0.01, -- Cerulean Hawkstrider (Midnight Encounter drop)
    [257176] = 0.03, -- Duskbrute Harrower (Voidstorm Paragon container)
    [257180] = 0.03, -- Reins of the Contained Stormarion Defender (Stormarion Pinnacle Cache)
    [257200] = 0.01, -- Escaped Witherbark Pango (Midnight Encounter drop)
    [260231] = 0.03, -- Lucent Hawkstrider (Degentrius Mythic, Magisters' Terrace)
    [260635] = 0.0015, -- Sanguine Harrower (Voidstorm rares; Wowhead 137 in 86000)
    [260916] = 0.0004, -- Nether-Swept Drake (hatches from the egg below: same rate)
    [262914] = 0.03, -- Spectral Hawkstrider (Restless Heart Mythic, Windrunner Spire)
    [265030] = 0.03, -- Kai (Victorious Stormarion caches)
    [268730] = 0.0004, -- Nether-Warped Egg (Midnight fishing; Rarity lists 1 in 2500)
    [275464] = 0.03, -- Sun Festival's Painted Roc (Sun Festival event container)
    [275658] = 0.5, -- Primeval Skyfriend (Ula'tek Mythic raid, ~50% per-player)
    [275659] = 0.01, -- Hexflame Reaver (Ral'kala public event)
    [276207] = 0.02, -- Preyhunter's Masquerade (Midnight Rare Toy)
    [276234] = 0.03, -- Vibrant Venomfang (Midnight Coiled Isle Pet container)
    [276549] = 0.001, -- Topaz Skyfang (Coiled Isle daily rares; Wowhead 49 in 51000)
    [276803] = 0.001, -- Ruby Writhe (Coiled Isle daily rares; Wowhead 56 in 49000)
    [276804] = 0.008, -- The Writhing Brood (Zul'jan Mythic dungeon)
    [278572] = 0.02, -- Pale Hexscale (Midnight Rare Pet)
    [280305] = 0.02, -- Soulcoil Remnant (Midnight Boss Pet drop)
    [280540] = 0.02, -- Lil' Mon (Midnight Rare Pet)
}

-- Returns the teach-item itemID for a given mountID, or nil.
-- Resolves either from explicit mountID in sources or via C_MountJournal.GetMountFromItem.
function ns.CollectibleSourceDB.GetItemIDForMount(mountID)
    if not mountID or type(mountID) ~= "number" then return nil end
    local db = ns.CollectibleSourceDB
    if not db then return nil end
    if not db._mountItemIDByMountID then
        local idx = {}
        local function addDrop(drop)
            if not drop then return end
            if drop.type == "mount" and drop.itemID then
                if drop.mountID then
                    idx[drop.mountID] = drop.itemID
                elseif C_MountJournal and C_MountJournal.GetMountFromItem then
                    local mID = C_MountJournal.GetMountFromItem(drop.itemID)
                    if not (issecretvalue and issecretvalue(mID)) and mID then
                        idx[mID] = drop.itemID
                    end
                end
            end
            if drop.yields and type(drop.yields) == "table" then
                for i = 1, #drop.yields do
                    addDrop(drop.yields[i])
                end
            end
            if drop.questStarters and type(drop.questStarters) == "table" then
                for i = 1, #drop.questStarters do
                    addDrop(drop.questStarters[i])
                end
            end
        end
        if db.sources and type(db.sources) == "table" then
            for s = 1, #db.sources do
                local src = db.sources[s]
                if src and src.drops and type(src.drops) == "table" then
                    for d = 1, #src.drops do
                        addDrop(src.drops[d])
                    end
                end
            end
        end
        db._mountItemIDByMountID = idx
    end
    return db._mountItemIDByMountID[mountID]
end

for itemID, rate in pairs(ns.CollectibleSourceDB_VerifiedRates or {}) do
    ns.CollectibleSourceDB.dropRates[itemID] = rate
end
ns.CollectibleSourceDB_VerifiedRates = nil

-- Returns the known per-attempt drop rate for a collectible item, or nil.
-- @param itemID number collectible itemID
-- @return number|nil rate in (0, 1]
function ns.CollectibleSourceDB.GetDropRate(itemID)
    if not itemID then return nil end
    local id = tonumber(itemID)
    if not id then return nil end
    local rate = ns.CollectibleSourceDB.dropRates[id]
    if type(rate) ~= "number" or rate <= 0 or rate > 1 then return nil end
    return rate
end

-- Cumulative probability of obtaining a drop in N independent attempts.
-- P(obtained by N tries) = 1 - (1 - rate)^tries
-- @param itemID number collectible itemID
-- @param tries number number of attempts (>= 0)
-- @return number|nil P in [0, 1], or nil when rate unknown
function ns.CollectibleSourceDB.GetCumulativeProbability(itemID, tries)
    local rate = ns.CollectibleSourceDB.GetDropRate(itemID)
    if not rate then return nil end
    local n = tonumber(tries) or 0
    if n <= 0 then return 0 end
    return 1 - (1 - rate) ^ n
end

-- Formats a per-attempt drop rate as a clean percentage string (e.g. 0.01 -> "1%", 0.0003 -> "0.03%").
-- @param rate number rate in (0, 1]
-- @return string|nil
function ns.CollectibleSourceDB.FormatDropRate(rate)
    if type(rate) ~= "number" or rate <= 0 then return nil end
    local pct = rate * 100
    if pct >= 1 then
        if pct == math.floor(pct) then
            return string.format("%d%%", pct)
        else
            return string.format("%.1f%%", pct)
        end
    elseif pct >= 0.01 then
        return string.format("%.2f%%", pct)
    else
        return string.format("%.3f%%", pct)
    end
end

-- Formats cumulative probability as percentage string (e.g. 0.14 -> "~14%").
-- @param cumP number probability in [0, 1]
-- @return string|nil
function ns.CollectibleSourceDB.FormatCumulativeProbability(cumP)
    if type(cumP) ~= "number" or cumP < 0 then return nil end
    local pct = cumP * 100
    if pct >= 99.9 then
        return ">99.9%"
    elseif pct >= 1 then
        return string.format("~%d%%", math.floor(pct + 0.5))
    elseif pct > 0 then
        return string.format("~%.1f%%", pct)
    else
        return "0%"
    end
end
