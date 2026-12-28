local _, ns = ...

--[[
    Pets, toys and mounts found missing in the source check of 2026-12-25 (CollectibleSourceDB satellite:
    adds to the rows of CollectibleSourceDB_Verified, which is loaded before it).

    Why they were missing: Rarity gives items tracked by boss statistic the placeholder npc 99999, and the
    Backfill import skipped those rows. Items and difficulties: JournalEncounterItem / JournalItemXDifficulty
    12.1.7.71586. Statistics: Achievement.db2. Creature ids: BigWigs, LittleWigs, AllTheThings. Chest ids:
    AllTheThings, TrinityCore and Wowhead. Rates: Rarity, or the Wowhead loot count where there is one.
]]
local rows = assert(ns.CollectibleSourceDB_VerifiedSources, "CollectibleSourceDB_Verified must load first")
local rates = {}
ns.CollectibleSourceDB_VerifiedRates = rates

local function Drop(kind, itemID, name, speciesID, rate)
    if rate then rates[itemID] = rate end
    return { type = kind, itemID = itemID, name = name, speciesID = speciesID }
end
local function Pet(itemID, name, speciesID, rate) return Drop("pet", itemID, name, speciesID, rate) end
local function Toy(itemID, name, rate) return Drop("toy", itemID, name, nil, rate) end
local function Mount(itemID, name) return Drop("mount", itemID, name) end

--- One row per source id with the same drops.
local function Add(sourceType, idField, ids, drops, gate)
    for i = 1, #ids do
        local row = { sourceType = sourceType, drops = drops }
        row[idField] = ids[i]
        for field, value in pairs(gate or {}) do row[field] = value end
        rows[#rows + 1] = row
    end
end
local function Npc(npcIDs, drops, gate) Add("npc", "npcID", npcIDs, drops, gate) end
local function Object(objectIDs, drops, gate) Add("object", "objectID", objectIDs, drops, gate) end
local function Container(itemIDs, drops) Add("container", "containerItemID", itemIDs, drops) end
local function Fishing(mapIDs, drops) rows[#rows + 1] = { sourceType = "fishing", mapIDs = mapIDs, drops = drops } end

--- stats: the kill statistics that can drop it. difficultyIDs: only where the item is not on every difficulty.
local function Boss(npcIDs, stats, drops, difficultyIDs)
    Npc(npcIDs, drops, { statisticIds = stats, difficultyIDs = difficultyIDs })
end
--- Only for encounters no other row lists: an encounter row replaces the list of an earlier one.
local function Encounter(encounterID, npcIDs)
    rows[#rows + 1] = { sourceType = "encounter", encounterID = encounterID, npcIDs = npcIDs }
end

-- Pets added to raids years after the raids (7.1 Ulduar and Icecrown, 7.3 Cataclysm): the lifetime kill
-- statistic holds kills that could not drop them, so it never sets their count. Source: Rarity
-- doNotUpdateToHighestStat, checked 2026-12-27. Rarity lacks the last four: Stormforged Rune (7.1 Ulduar) and
-- Celestial Gift, Azure Cloud Serpent Egg, Spirit of the Spring (8.x Pandaria raids), dated on warcraft.wiki.gg.
ns.CollectibleSourceDB_KillsPredateDrop = {
    [142090] = true, [142091] = true, [142092] = true, [142093] = true, [142095] = true, [142098] = true,
    [142099] = true, [152966] = true, [152967] = true, [152968] = true, [152969] = true, [152970] = true,
    [152972] = true, [152973] = true, [152974] = true, [152979] = true, [152980] = true, [152981] = true,
    [142088] = true, [167049] = true, [167051] = true, [167052] = true,
}

-- Classic / Wrath
Encounter(272, { 9736 })    -- Quartermaster Zigris
Npc({ 9736 }, { Pet(12264, "Worg Carrier", 89, 0.81) })
Encounter(270, { 10596 })   -- Mother Smolderweb
Npc({ 10596 }, { Pet(68673, "Smolderweb Egg", 90, 0.82) })
local ironCouncil = { 32857, 32867, 32927 }
Encounter(1140, ironCouncil)
Boss(ironCouncil, { 2860, 2885 }, { Pet(142088, "Stormforged Rune", 1957, 0.1) })

-- Cataclysm raids
local omnotron = { 42166, 42178, 42179, 42180 }
Encounter(1027, omnotron)
Boss(omnotron, { 5557, 5558 }, { Pet(152966, "Rough-Hewn Remote", 2078, 0.1) })
Encounter(1025, { 41378 })  -- Maloriak
Boss({ 41378 }, { 5559, 5560 }, { Pet(152967, "Experiment-In-A-Jar", 2079, 0.1) })
local nefarian = { 41376, 41270 }
Encounter(1026, nefarian)
Boss(nefarian, { 5565, 5566 }, { Pet(152968, "Shadowy Pile of Bones", 2080, 0.1) })
local valionaTheralion = { 45992, 45993 }
Encounter(1032, valionaTheralion)
Boss(valionaTheralion, { 5567, 5568 }, { Pet(152969, "Odd Twilight Egg", 2081, 0.1) })
local ascendantCouncil = { 43686, 43687, 43688, 43689, 43735 }
Encounter(1028, ascendantCouncil)
Boss(ascendantCouncil, { 5569, 5570 }, { Pet(152970, "Lesser Circle of Binding", 2082, 0.1) })
Encounter(1029, { 43324 })  -- Cho'gall
Boss({ 43324 }, { 5571, 5572 }, { Pet(152972, "Twilight Summoning Portal", 2083, 0.1) })
local conclaveOfWind = { 45870, 45871, 45872 }
Encounter(1035, conclaveOfWind)
Boss(conclaveOfWind, { 5574, 5575 }, { Pet(152974, "Breezy Essence", 2085, 0.1) })
Boss({ 46753 }, { 5576, 5577 }, { Pet(152973, "Zephyr's Call", 2084, 0.1) })              -- Al'Akir
Encounter(1295, { 55312 })  -- Yor'sahj the Unsleeping
Boss({ 55312 }, { 6157, 6158 }, { Pet(152979, "Puddle of Black Liquid", 2090, 0.1) })
Encounter(1291, { 53879 })  -- Spine of Deathwing
Boss({ 53879 }, { 6165, 6166 }, { Pet(152980, "Elementium Back Plate", 2091, 0.1) })
Boss({ 56173 }, { 6167, 6168 }, { Pet(152981, "Severed Tentacle", 2092, 0.1) })           -- Madness of Deathwing

-- Pandaria
Npc({ 59369 }, { Toy(88566, "Krastinov's Bag of Horrors", 0.91) }, { dropDifficulty = "Heroic/Timewalking" })  -- Timewalking: AllTheThings
Boss({ 60410 }, { 6797, 6798, 6987, 7923, 7924 }, { Pet(167049, "Celestial Gift", 2581, 0.25) })  -- Elegon
Encounter(1505, { 62442 })  -- Tsulong
Boss({ 62442 }, { 6815, 6816, 6998, 7967, 7968 }, { Pet(167051, "Azure Cloud Serpent Egg", 2583, 0.33) })
Encounter(1506, { 62983 })  -- Lei Shi
Boss({ 62983 }, { 6817, 6818, 6999, 7969, 7970 }, { Pet(167052, "Spirit of the Spring", 2584, 0.25) })
Boss({ 68476 }, { 8148, 8149, 8150, 8151, 8152 }, { Pet(94574, "Pygmy Direhorn", 1200, 0.02) })   -- Horridon
Boss({ 69712 }, { 8168, 8169, 8170, 8171, 8172 }, { Pet(94835, "Ji-Kun Hatchling", 1202, 0.005) })
Encounter(1574, { 69017 })  -- Primordius
Boss({ 69017 }, { 8178 }, { Pet(97959, "Quivering Blob", 1243, 0.02) }, { 7 })
Boss({ 69017 }, { 8179, 8180, 8181, 8182 }, { Pet(97960, "Dark Quivering Blob", 1244, 0.02) }, { 3, 4, 5, 6 })
Encounter(1576, { 69427 })  -- Dark Animus
Boss({ 69427 }, { 8183, 8184, 8185, 8186, 8187 }, { Pet(94152, "Son of Animus", 1328, 0.005) })
Encounter(1604, { 71734 })  -- Sha of Pride
Boss({ 71734 }, { 8567, 8568, 8569, 8570, 8571, 8573 }, { Pet(104162, "Droplet of Y'Shaarj", 1331, 0.01) })
Boss({ 71734 }, { 8567, 8568 }, { Pet(104163, "Gooey Sha-ling", 1332, 0.01) }, { 14, 17 })
Encounter(1601, { 71504 })  -- Siegecrafter Blackfuse
Boss({ 71504 }, { 8620, 8621, 8622, 8623, 8624, 8625 }, { Pet(104158, "Blackfuse Bombling", 1322, 0.01) })
local paragons = { 71152, 71153, 71154, 71155, 71156, 71157, 71158, 71160, 71161 }
Encounter(1593, paragons)
Boss(paragons, { 8626, 8627, 8628, 8629, 8630, 8631 }, { Pet(104165, "Kovok", 1334, 0.01) })
Npc({ 71824 }, { Pet(104160, "Dandelion Frolicker", 1329) })                                      -- Angry Sprite
Npc({ 70997, 70999, 71000, 71001 }, { Pet(97821, "Gahz'rooki's Summoning Stone", 1237) })

-- Draenor
Encounter(1788, { 90316 })  -- Shadow-Lord Iskar
Boss({ 90316 }, { 10225, 10226, 10227, 10228 }, { Pet(127749, "Corrupted Nest Guardian", 1672, 0.01) })
Npc({ 87352 }, { Toy(119180, "Goren \"Log\" Roller", 0.13) })                                     -- Gibblette the Cowardly
rows[#rows + 1] = { sourceType = "lockout_quest", npcID = 87352, questID = 37380 }

-- Legion
local jaraxxusCard = { Toy(119211, "Golden Hearthstone Card: Lord Jaraxxus", 0.0075) }
Boss({ 104154, 105503, 111022 }, { 10977, 10978, 10979, 10980 }, jaraxxusCard)                    -- Gul'dan
Object({ 266483 }, jaraxxusCard)                                                                  -- Gift of the Nightborne
Encounter(1854, { 102679 }) -- Dragons of Nightmare
Boss({ 102679 }, { 10928, 10929, 10930, 10931 }, { Pet(136903, "Nightmare Whelpling", 1723, 0.008) })
local wyrmtongueCaches = {}  -- Curious Wyrmtongue Cache: 268532-268572 (268562 is another object)
for id = 268532, 268572 do if id ~= 268562 then wyrmtongueCaches[#wyrmtongueCaches + 1] = id end end
Object(wyrmtongueCaches, { Pet(146953, "Scraps", 2042, 0.03), Toy(147867, "Pilfered Sweeper", 0.01) })
Fishing({ 619 }, {  -- Broken Isles
    Toy(142528, "Crate of Bobbers: Can of Worms"), Toy(142529, "Crate of Bobbers: Cat Head"),
    Toy(142530, "Crate of Bobbers: Tugboat"), Toy(142531, "Crate of Bobbers: Squeaky Duck"),
    Toy(142532, "Crate of Bobbers: Murloc Head"), Toy(143662, "Crate of Bobbers: Wooden Pepe"),
})

-- Battle for Azeroth
local conclaveOfTheChosen = { 144747, 144767, 144941, 144963 }
Encounter(2268, conclaveOfTheChosen)
Boss(conclaveOfTheChosen, { 13364, 13365, 13366 }, {
    Pet(165846, "Enchanted Talon of Pa'ku", 2527, 0.02), Pet(165847, "Thundering Scale of Akunda", 2529, 0.05),
}, { 14, 15, 16 })
Boss(conclaveOfTheChosen, { 13366 }, { Pet(165848, "Spawn of Krag'wa", 2528, 0.05) }, { 16 })
Encounter(2289, { 150653 }) -- Blackwater Behemoth
Boss({ 150653 }, { 13591, 13592, 13593, 13594 }, { Pet(169360, "Mindlost Bloodfrenzy", 2694, 0.125) })
Encounter(2304, { 152236 }) -- Lady Ashvane
Boss({ 152236 }, { 13600, 13601, 13602, 13603 }, { Pet(169358, "Lightless Ambusher", 2692, 0.125) })
Encounter(2293, { 150859 }) -- Za'qul
Boss({ 150859 }, { 13612, 13613, 13614, 13615 }, { Pet(169362, "Nameless Octopode", 2696, 0.125) })
Encounter(2299, { 152910 }) -- Queen Azshara
Boss({ 152910 }, { 13616, 13617, 13618, 13619 }, { Pet(169348, "Zanj'ir Poker", 2680, 0.1) })
Encounter(2327, { 156523 }) -- Maut
Boss({ 156523 }, { 14089, 14091, 14093, 14094 }, { Pet(174446, "Fractured Obsidian Claw", 2832, 0.2) })
Encounter(2331, { 156866 }) -- Ra-den
Boss({ 156866 }, { 14127, 14128, 14129, 14130 }, { Pet(174447, "Void-Scarred Anubisath", 2833, 0.125) })
local hivemind = { 157253, 157254 }
Encounter(2333, hivemind)
Boss(hivemind, { 14107, 14108, 14109, 14110 }, {
    Pet(174448, "Aqir Hivespawn", 2834, 0.1), Pet(174449, "Ra'kim", 2835, 0.1),
})
Boss({ 158041 }, { 14135, 14136, 14137, 14138 }, { Pet(174452, "Eye of Corruption", 2836, 0.1) }) -- N'Zoth
Fishing({ 1527, 1530 }, { Pet(174456, "Bottle of Gloop", 2837, 0.002) })                          -- Uldum, Vale (N'Zoth)
-- Vision of the Twisting Sands: Acolytes, Guardians, Summoners, elites and King Phaoris
Npc({ 161110, 161112, 161134, 161139, 161141, 161157, 161291, 161451, 161463, 161467, 161532, 161683 },
    { Pet(174462, "Void Cocoon", 2843, 0.015) })
Npc({ 126807, 126846, 127142, 127921, 136296, 136303 }, { Mount(163575, "Reins of a Tamed Bloodfeaster") })
Npc({ 135511, 140528 }, { Mount(163573, "Goldenmane's Reins") })

-- Shadowlands
Encounter(2386, { 164267 }) -- Margrave Stradama
Boss({ 164267 }, { 14398 }, { Pet(181271, "Sludge Feeler", 2961, 0.01) }, { 23 })
Encounter(2393, { 164517 }) -- Tred'ova
Boss({ 164517 }, { 14395 }, { Pet(183623, "Spinemaw Gormling", 3044, 0.01) }, { 23, 8 })
local denathrius = { 167406, 168938 }
Encounter(2407, denathrius)
Boss(denathrius, { 14455, 14456, 14457, 14458 }, { Pet(183395, "Pommel Jewel of Remornia", 3036, 0.038) })
Encounter(2422, { 175559 }) -- Kel'Thuzad
Boss({ 175559 }, { 15169, 15170, 15171, 15172 }, { Pet(186550, "Mawsworn Minion", 3131, 0.01) })
Encounter(2433, { 175725 }) -- Eye of the Jailer
Boss({ 175725 }, { 15140, 15141, 15142, 15143 }, { Pet(186554, "Eye of Allseeing", 3128, 0.01) })
Boss({ 175725 }, { 15143 }, { Pet(186555, "Eye of Extermination", 3129, 0.01) }, { 16 })
Encounter(2434, { 175727 }) -- Soulrender Dormazain
Boss({ 175727 }, { 15152, 15153, 15154, 15155 }, { Pet(186558, "Irongrasp", 3122, 0.01) })
Npc({ 170418 }, { Pet(183117, "Severs", 3028) })                                                  -- Goxul the Devourer
Npc({ 179735, 178789, 180111, 180104, 179852, 178757, 178820, 179851, 179832 },
    { Toy(187174, "Shaded Judgment Stone") })

-- Dragonflight
Encounter(2731, { 208445 }) -- Larodar, Keeper of the Flame
Boss({ 208445 }, { 19355, 19364, 19373, 19382 }, { Toy(209035, "Hearthstone of the Flame", 0.78) })

-- Greater Paracausal Chest (item 208006, rows in Backfill): about 1 in 250 for each of the nine
for _, itemID in ipairs({ 206678, 206679, 206680, 208008, 208009, 208010, 208012, 208013, 208138 }) do rates[itemID] = 0.004 end

-- The War Within
Encounter(3012, { 230322 }) -- Stix Bunkjunker
Boss({ 230322 }, { 41311, 41312, 41313, 41314 }, { Toy(236687, "Explosive Hearthstone", 0.83) })
Boss({ 233824 }, { 41661, 41662, 41663, 41664 }, { Toy(246565, "Cosmic Hearthstone", 0.76) })     -- Dimensius
Object({ 464938, 465241, 465242, 465243 }, { Drop("mount", 223269, "Machine Defense Unit 1-11", nil, 0.057) })  -- Awakened Cache

-- Midnight
Encounter(3179, { 240432 }) -- Fallen-King Salhadaar
Boss({ 240432 }, { 61284, 61285, 61286, 61287 }, { Toy(264672, "Cosmic Ritual Stone") })
Encounter(3159, { 238693 }) -- Rotmire
Boss({ 238693 }, { 63233, 63234, 63235, 63236 }, {
    Toy(264313, "Madcap Redcap", 0.48), Toy(264367, "Mycomancer's Hearthspore", 0.56),
})
Encounter(3513, { 267861 }) -- Kith'ix
Boss({ 267861 }, { 63839, 63840, 63841, 63842 }, { Toy(281615, "Shadeweaver's Hearthstone", 0.9) })
Boss({ 267861 }, { 63842 }, {
    { type = "toy", itemID = 284159, name = "Libram of the Matriarch", classID = 2 },
}, { 233 })
rates[284159] = 0.0015
Encounter(3202, { 247676 }) -- Ziekket
Boss({ 247676 }, { 61661 }, { Toy(268728, "Saptor Salve", 0.016) }, { 23, 8 })
Npc({ 259971 }, { Pet(269999, "Overloaded Manaling", 5020, 0.07) })                               -- Mana-Gorged Greatwyrm
Fishing({ 2395, 2413, 2437, 2405, 2444, 2424, 2541 }, { Pet(260942, "Bubbly Snapling", 4951, 0.002) })
-- Stormarion Assault bosses drop the mounts of the Voidstorm rares
Add("world_rare", "npcID", { 248068, 248459, 248700, 248791, 248823 }, {
    Mount(257085, "Augmented Stormray"), Mount(260635, "Sanguine Harrower"),
})
Container({ 270932, 271221, 270247 }, {  -- Void Assault pouches
    Pet(270988, "Wriggling Capybara", 5038), Pet(270990, "Curious Lynx Kitten", 5040),
})

-- Delves: trunks, strongboxes and coffers at the end of a run
local bouncer = Pet(222971, "Bouncer", 4489, 0.006)
local mrDelver = Pet(232848, "Mr. DELVER", 4647, 0.007)
local sneef, violetSporbit = Pet(223624, "Sneef", 4575, 0.003), Pet(225337, "Violet Sporbit", 4506, 0.003)
local wriggle = Pet(221496, "Wriggle", 4496, 0.002)
Object({ 464729, 464761, 503868, 503869, 503870 }, { bouncer, mrDelver, sneef, violetSporbit, wriggle })
Object({ 503871 }, { bouncer, mrDelver, sneef, violetSporbit })
Object({ 413563, 451830 }, { bouncer, mrDelver })
Object({ 503870 }, { Pet(245256, "Sao'rhon", 4843, 0.002) })
Object({ 413590, 461482 }, { Pet(221820, "Chester", 4537, 0.011) })
local spormilian, sporbie = Pet(262342, "Spormilian", 4956, 0.004), Pet(262390, "Sporbie", 4953, 0.004)
local hexedBunny = Pet(262395, "Hexed Bunny", 4959, 0.004)
local nibblesworth = Pet(262392, "Nibblesworth", 4961, 0.007)
local ziorgpharon, lostStar = Pet(262394, "Ziorg'pharon", 4954, 0.007), Pet(262396, "Lost Star", 4957, 0.007)
Object({ 584515, 584518, 584508, 584509, 584511, 658087, 658088 },
    { spormilian, sporbie, hexedBunny, nibblesworth, ziorgpharon, lostStar })
Object({ 584512 }, { spormilian, sporbie, hexedBunny, ziorgpharon, lostStar })
Object({ 584517, 584519 }, { spormilian, sporbie, hexedBunny })
Object({ 623258 }, { spormilian, sporbie, hexedBunny, nibblesworth, ziorgpharon, lostStar })
Object({ 623259 }, { sporbie, hexedBunny, nibblesworth, ziorgpharon, lostStar })
Object({ 584514, 581922 }, { Pet(262343, "Treja'saka", 4960, 0.008) })

-- Raid chests that exist once per raid size or difficulty (TrinityCore gameobject names)
Object({ 193967 }, {  -- Alexstrasza's Gift (25)
    Mount(43952, "Reins of the Azure Drake"), Mount(43953, "Reins of the Blue Drake"),
})
Object({ 210217, 210218, 210219 }, { Mount(77067, "Reins of the Blazing Drake") }, { difficultyIDs = { 3, 4, 5, 6 } })  -- Elementium Fragment
Object({ 210217, 210218, 210219 }, { Mount(77069, "Life-Binder's Handmaiden") }, { dropDifficulty = "Heroic" })
Object({ 214384, 214385, 214386, 214387 }, { Mount(87777, "Reins of the Astral Cloud Serpent") }, { difficultyIDs = { 3, 4, 5, 6 } })  -- Cache of Pure Energy
Object({ 214383, 214384, 214385, 214386, 214387 }, { Pet(167049, "Celestial Gift", 2581) })

-- Containers
Container({ 39883 }, {  -- Cracked Egg (was Mysterious Egg)
    Pet(39896, "Tickbird Hatchling", 194, 0.18), Pet(39898, "Cobra Hatchling", 197),
    Pet(39899, "White Tickbird Hatchling", 195), Pet(44721, "Proto-Drake Whelp", 196, 0.07),
})
Container({ 113258 }, { Toy(123851, "Photo B.O.M.B.", 0.005) })                                   -- Blingtron 5000 Gift Package
Container({ 52676 }, { Mount(43953, "Reins of the Blue Drake") })                                 -- Cache of the Ley-Guardian
local timereaver = Mount(133543, "Reins of the Infinite Timereaver")
Container({ 208091 }, {  -- Cache of Timewarped Treasures (Burning Crusade)
    Mount(32458, "Ashes of Al'ar"), timereaver,
    Pet(97554, "Dripping Strider Egg", 1232), Pet(97555, "Tiny Fel Engine Key", 1233),
    Pet(122110, "Sultry Grimoire", 1628), Pet(122112, "Hyjal Wisp", 1631),
})
Container({ 208094 }, {  -- Wrath of the Lich King
    Mount(45693, "Mimiron's Head"), Mount(50818, "Invincible's Reins"), timereaver,
    Pet(142085, "Nerubian Relic", 1954), Pet(142086, "Red-Hot Coal", 1955), Pet(142093, "Wriggling Darkness", 1962),
    Pet(142098, "Drudge Remains", 1967), Pet(142099, "Call of the Frozen Blade", 1968),
})
Container({ 208095 }, {  -- Cataclysm
    Mount(69224, "Smoldering Egg of Millagazor"), Mount(71665, "Flametalon of Alysrazor"),
    Mount(77067, "Reins of the Blazing Drake"), Mount(77069, "Life-Binder's Handmaiden"),
    Mount(78919, "Experiment 12-B"), timereaver,
    Pet(152966, "Rough-Hewn Remote", 2078), Pet(152969, "Odd Twilight Egg", 2081), Pet(152973, "Zephyr's Call", 2084),
    Pet(152978, "Fandral's Pet Carrier", 2089), Pet(152980, "Elementium Back Plate", 2091),
})

-- Kill statistics that do not count some difficulty of their raid (client tables CriteriaTree, ModifierTree
-- and MapDifficulty, 12.1.7). They ask for the old 10 / 25 player sizes; Firelands got a Normal and Heroic
-- entry when it became flexible, Ulduar did not. Kills on these difficulties are counted live.
local blind = {}
ns.CollectibleSourceDB_StatisticBlindDifficulties = blind
local function Blind(difficultyIDs, statisticIDs)
    local set = {}
    for _, id in ipairs(difficultyIDs) do set[id] = true end
    for _, id in ipairs(statisticIDs) do blind[id] = set end
end
Blind({ 14, 33 }, { 2860, 2862, 2864, 2865, 2869, 2879, 2883, 2885, 3256, 3258 })                 -- Ulduar
Blind({ 33 }, { 5970, 5971, 5976, 5977 })                                                         -- Firelands Timewalking
Blind({ 7 }, { 6157, 6158, 6165, 6166, 6167, 6168 })                                              -- Dragon Soul Raid Finder
