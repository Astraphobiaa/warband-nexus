local _, ns = ...

--[[
    Treasure chests, gathering nodes and boxes missing until 2026-12-28 (CollectibleSourceDB satellite: adds to
    the rows of CollectibleSourceDB_Verified, which is loaded before it).

    Rarity detects these by the localized node name, so the import that reads its ids never saw them.
    That an item comes out of a chest of that name stands in at least two places that do not copy each other:
    the client's own source text (Mount / BattlePetSpecies / Toy, 12.1.7.71586), warcraft.wiki.gg, AllTheThings,
    zarillion's HandyNotes plugins, SilverDragon, Rarity.
    The object ids of those chests have a second source (RareScanner, warcraft.wiki.gg, TrinityCore) except:
      AllTheThings only: most Timeless Chests, the Forgotten Chests, about half of the Zskera Vaults ids
      RareScanner only: 353336, 353690, 353867
    Rates: Rarity, only where it does not call the number an estimate or a guess.

    Left out because the id has a single source: the Corrupted Chests of the Horrific Visions (which chest
    belongs to which boss) and the Dirty Glinting Object (Lucy's Lost Collar).
]]
local rows = assert(ns.CollectibleSourceDB_VerifiedSources, "CollectibleSourceDB_Verified must load first")
local rates = assert(ns.CollectibleSourceDB_VerifiedRates, "CollectibleSourceDB_Bosses must load first")

---@param oneIn number|nil the item drops once in this many openings
local function Drop(kind, itemID, name, oneIn, extra)
    if oneIn then rates[itemID] = 100 / oneIn end
    local drop = { type = kind, itemID = itemID, name = name }
    for field, value in pairs(extra or {}) do drop[field] = value end
    return drop
end
local function Pet(itemID, name, speciesID, oneIn, extra)
    local drop = Drop("pet", itemID, name, oneIn, extra)
    drop.speciesID = speciesID
    return drop
end
local function Toy(itemID, name, oneIn) return Drop("toy", itemID, name, oneIn) end
local function Mount(itemID, name, mountID, oneIn) return Drop("mount", itemID, name, oneIn, { mountID = mountID }) end

local function Add(sourceType, idField, ids, drops)
    for i = 1, #ids do rows[#rows + 1] = { sourceType = sourceType, [idField] = ids[i], drops = drops } end
end
local function Object(objectIDs, drops) Add("object", "objectID", objectIDs, drops) end
local function Container(itemIDs, drops) Add("container", "containerItemID", itemIDs, drops) end

-- Gathering -------------------------------------------------------------------------------------------------
-- gather: the drop comes out of a gathering window, which the other lanes ignore (TryCounterService_Gathering).
Object({ 202738, 202741 }, {  -- Elementium Vein, Rich Elementium Vein
    Pet(67282, "Elementium Geode", 293, 2000, { gather = "node" }),
})
Object({ 272782, 273052, 273053 }, {  -- Argus: Astral Glory, Fel-Encrusted Herb, Fel-Encrusted Herb Cluster
    Pet(153045, "Fel Lasher", 2117, 4000, { gather = "node" }),
})
rows[#rows + 1] = { sourceType = "fishing", mapIDs = { 830, 882, 885 }, drops = {  -- any corpse skinned on Argus
    Pet(153057, "Fossorial Bile Larva", 2121, 2000, { gather = "skinning" }),
} }

Object({ 398778 }, { Pet(193853, "Emmah", 3331, nil, { gather = "vat" }) })  -- Disgusting Vat (Zskera Vaults), fished

-- Timeless Isle ---------------------------------------------------------------------------------------------
Object({ 222685 }, { Pet(104157, "Azure Crane Chick", 1321, 50) })  -- Crane Nest
Object({  -- Timeless Chest (Kukuru's Grotto, one key each)
    220994, 220995, 220996, 220997, 220998, 220999, 221000, 221001, 221002, 221003, 221004, 221005, 221006, 221007,
    221008, 221009, 221010, 221013, 221014, 221015, 221016, 221017, 221018, 221019, 221020, 221021, 221022, 221023,
    221024, 221026,
}, { Pet(104202, "Bonkers", 1343, 70) })

-- Feast of Winter Veil, Frostfire Ridge
Object({ 243911 }, { Pet(128770, "Grumpling", 1725, 20) })  -- Snow Mound

-- Legion ----------------------------------------------------------------------------------------------------
local prowler = { type = "mount", itemID = 137573, name = "Reins of the Llothien Prowler", mountID = 656 }
local invitation = Drop("item", 140495, "Torn Invitation", 200,  -- starts the quest line of the mount
    { repeatable = false, questStarters = { prowler }, tryCountReflectsTo = prowler })
Object({ 252452 }, {  -- Glimmering Treasure Chest, the last one of Withered Army Training
    invitation,
    Toy(141297, "Arcano-Shower", 33), Toy(141298, "Displacer Meditation Stone", 33), Toy(140780, "Fal'dorei Egg", 33),
    Toy(141299, "Kaldorei Light Globe", 33), Toy(140786, "Ley Spider Eggs", 33), Toy(141301, "Unstable Powder Box", 33),
    Toy(141306, "Wisp in a Bottle", 33),
})
Container({ 157826, 152105 }, { invitation })  -- Nightfallen Hoard (emissary), Nightfallen Cache (paragon)

-- Battle for Azeroth ----------------------------------------------------------------------------------------
Object({ 322413, 327576, 327577, 327578 }, { Pet(169351, "Sandclaw Nestseeker", 2685, 250) })  -- Glimmering Chest (Nazjatar)
Object({ 322020 }, { Pet(170072, "Armored Vaultbot", 2766, 75) })                               -- Pile of Coins (Mechagon)

-- Shadowlands -----------------------------------------------------------------------------------------------
Object({ 356818 }, { Mount(180762, "Phalynx of Humility", 1395, 50) })        -- Penitence of Purity
Object({ 354175 }, { Mount(183741, "Ascended Skymane", 1426, 20) })           -- Cache of the Ascended
Object({ 344588 }, { Pet(180856, "Silvershell Snapper", 2932, 20) })          -- Stewart's Stewpendous Stew
Object({  -- Silver Strongbox, last one Gilded Chest
    352754, 352998, 353019, 353205, 353252, 353314, 353325, 353500, 353503, 353516, 353643, 363825,
    353234,
}, { Toy(184418, "Acrobatic Steward", 20) })
Object({ 353687, 353688, 353689, 353690, 353691, 353867 }, { Toy(184415, "Soothing Vesper", 12) })  -- Broken / Skyward Bell
Object({  -- Bastion: the bells and strongboxes above, Hidden Hoard, Gift of Thenios and the like
    334345, 352754, 352998, 353019, 353205, 353234, 353252, 353314, 353325, 353500, 353503, 353516, 353643, 353650,
    353687, 353688, 353689, 353690, 353691, 353867, 353868, 353869, 353870, 353871, 353872, 353873, 353943, 354202,
    355286,
    354108, 354111, 354186, 354188, 354189, 354191, 354193, 354211,  -- Revendreth: Stoneborn Satchel, Greed's Reward
}, { Pet(180866, "Gilded Wader", 2938) })
Object({ 353232 }, { Pet(180592, "Trapped Stonefiend", 2901, 10) })           -- Bleakwood Chest
Object({ 351487, 351540, 351541, 351542, 351543, 351544, 351545, 353336 }, {  -- Secret Treasure (Revendreth)
    Pet(180589, "Soullocked Sinstone", 2894, 20),
})
Object({  -- Forgotten Chest: one behind each of the twelve Broken Mirrors (Venthyr)
    351948, 357228, 357229, 357230, 357231, 357232, 357233, 357234, 357235, 357236, 357237, 357238,
}, { Mount(183798, "Silessa's Battle Harness", 1389, 100), Pet(183855, "Stony's Infused Ruby", 3012) })
Object({ 352596, 354852, 354853 }, { Pet(181173, "Skittering Venomspitter", 2949, 75) })  -- Sprouting Growth
Object({ 354856 }, {  -- Slime-Coated Crate
    Pet(181262, "Bubbling Pustule", 2952, 33), Toy(184447, "Kevin's Party Supplies", 11),
})
Object({ 352433 }, { Pet(181171, "Luminous Webspinner", 2947) })              -- Cache of Eyes
Object({ 352086 }, { Toy(184318, "Battlecry of Krexus", 25) })                -- Blackhound Cache
Object({ 369262 }, { Toy(187113, "Personal Ball and Chain"), Toy(187416, "Jailer's Cage") })  -- Zovaal's Vault
Object({ 375404 }, { Toy(190734, "Makaris's Satchel of Mines") })             -- Sandworn Chest

-- Dragonflight ----------------------------------------------------------------------------------------------
Object({  -- Zskera Vaults: every chest, strongbox and goo that holds loot
    384980, 385008, 385010, 385398, 385401, 385799, 385826, 385937, 386353, 386354, 386424, 386425, 386427, 386430,
    386432, 386451, 386452, 386453, 386454, 386455, 386456, 386457, 386588, 386589, 387853, 388908, 389471, 389540,
    389545, 389564, 390258, 392571, 392572, 392573, 392583, 393222, 398200, 398786, 398787, 398788, 398789, 398790,
}, {
    Pet(193363, "Bunbo", 3290, 20), Pet(193854, "Berylmane", 3333, 20), Pet(193835, "Brightfeather", 3323, 20),
    Toy(204687, "Obsidian Battle Horn", 50),
})
Object({ 388712 }, {  -- Opera Chest
    Toy(204257, "Holoviewer: The Lady of Dreams", 5), Toy(204256, "Holoviewer: The Scarlet Queen"),
    Toy(204262, "Holoviewer: The Timeless One", 5),
})
Object({ 398828 }, { Pet(205114, "Brul", 3533, 35) })                         -- Chest of Massive Gains
Container({ 210219 }, {  -- Gigantic Dreamy Bounty (Emerald Bounty)
    Mount(210775, "Reins of the Snowfluff Dreamtalon", 1835, 10),
    Mount(210769, "Reins of the Springtide Dreamtalon", 1833, 10),
    Mount(210058, "Reins of the Evening Sun Dreamsaber", 1816, 10),
    Mount(210057, "Reins of the Morning Flourish Dreamsaber", 1817, 10),
    Mount(209947, "Reins of the Blossoming Dreamstag", 1808, 10),
    Mount(209950, "Reins of the Rekindled Dreamstag", 1810, 10),
})
