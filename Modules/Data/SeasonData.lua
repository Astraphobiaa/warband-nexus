--[[
    Warband Nexus - Season-scoped gearing data (crests, upgrade tracks, key currencies).

    Why this file exists: crest currency IDs, upgrade-track ilvls and "key currency"
    highlights all roll over every season. Before this, they were hardcoded in
    Constants.lua / GearService_UpgradeTracks.lua / GearService.lua and went stale
    the moment a season flipped. Now every season is one entry in SEASONS below and
    the rest of the addon reads whichever one is active.

    Contract for consumers: NEVER reassign the tables you get from a rebuild callback.
    GearService and friends capture them as chunk-level locals at load time, so a
    season switch must mutate them in place (table.wipe + refill).

    Loaded after Modules\Constants.lua, before Modules\GearService_UpgradeTracks.lua.
]]

local _, ns = ...

local SeasonData = {}
ns.SeasonData = SeasonData

-- SEASON TABLES
--
-- trackIlvls: full rank progression per upgrade track. Adjacent tracks overlap so the
--   last ranks of track N equal the first ranks of track N+1 (the reverse ilvl lookup
--   in GearService_UpgradeTracks resolves overlaps in favour of the higher track).
-- craftedTiers: crafted gear does NOT use the crest track — it recrafts to a tier cap.
--   Ordered high -> low; GearService walks it top-down.
--   quality is the base quality of the recipe that accepts the crest: Epic spark recipes (4) take only
--   Hero / Myth, Rare recipes (3) take only Adventurer / Veteran. No recipe takes the Champion crest
--   (its ModifiedCraftingCategory is the unused "Test Currency Reagent").

-- weeklyCapPerTier: kept at 100 because that is the crests' MaxQty, but CurrencyTypes.db2
-- reads MaxEarnablePerWeek = 0 with MaxQtyWorldStateID set (30934 for Myth Mistcrest) - the cap
-- is a total that Blizzard raises weekly through a world state, not a fixed per-week allowance.
-- Nothing reads Constants.CREST_UI.WEEKLY_CAP_PER_TIER yet, so this is a note, not a behaviour.

-- Gold for one rank, in copper, per track. ItemExtendedCost.Money of upgrade groups 608-612 (Season 1)
-- and 614-618 (Season 2), the same in both.
local STEP_GOLD_COPPER = {
    Adventurer = 10 * 10000,
    Veteran    = 20 * 10000,
    Champion   = 30 * 10000,
    Hero       = 40 * 10000,
    Myth       = 50 * 10000,
}

SeasonData.SEASONS = {
    -- MIDNIGHT SEASON 1 (12.0.x) - Dawncrests
    [1] = {
        label = "Midnight Season 1",
        crestPerLevel = 20,
        goldPerLevelCopper = STEP_GOLD_COPPER,
        weeklyCapPerTier = 100,
        crestIDs = {
            Adventurer = 3383,
            Veteran    = 3341,
            Champion   = 3343,
            Hero       = 3345,
            Myth       = 3347,
        },
        crestNames = {
            [3383] = "Adventurer Dawncrest",
            [3341] = "Veteran Dawncrest",
            [3343] = "Champion Dawncrest",
            [3345] = "Hero Dawncrest",
            [3347] = "Myth Dawncrest",
        },
        -- Increment pattern per track: +4, +3, +3, +3, +4
        trackIlvls = {
            Adventurer = { 220, 224, 227, 230, 233, 237 },
            Veteran    = { 233, 237, 240, 243, 246, 250 },
            Champion   = { 246, 250, 253, 256, 259, 263 },
            Hero       = { 259, 263, 266, 269, 272, 276 },
            Myth       = { 272, 276, 279, 282, 285, 289 },
        },
        -- Bonus IDs an item link carries at ranks 1..n (ItemBonusListGroupEntry groups 608-612). Ranks past
        -- the sixth are above the crest cap (Nebulous Voidcore and similar): no further upgrade.
        trackBonusIDs = {
            Adventurer = { 12769, 12770, 12771, 12772, 12773, 12774, 12775, 12776 },
            Veteran    = { 12777, 12778, 12779, 12780, 12781, 12782, 12783, 12784 },
            Champion   = { 12785, 12786, 12787, 12788, 12789, 12790, 12791, 12792 },
            Hero       = { 12793, 12794, 12795, 12796, 12797, 12798, 12799, 12800, 13653 },
            Myth       = { 12801, 12802, 12803, 12804, 12805, 12806, 12807, 12808, 13654 },
        },
        -- Bonus IDs crafting reagents leave on the link -> base quality of the recipe that takes them
        -- (4 = Epic spark recipe, 3 = Rare recipe). 12066 is the season spark (seen on saved links), the
        -- rest are the crest bonuses (MCRCurrency.ItemBonusTreeID -> ItemBonusTreeNode).
        craftedBonusIDs = {
            [12066] = 4, [13621] = 4, [13622] = 4,
            [13623] = 3, [13620] = 3,
        },
        craftedTiers = {
            { crestID = 3347, name = "Myth",       maxIlvl = 285, cost = 80, quality = 4 },
            { crestID = 3345, name = "Hero",       maxIlvl = 272, cost = 80, quality = 4 },
            { crestID = 3341, name = "Veteran",    maxIlvl = 246, cost = 80, quality = 3 },
            { crestID = 3383, name = "Adventurer", maxIlvl = 233, cost = 80, quality = 3 },
        },
        -- Corrected 2026-08-31 against CurrencyTypes.db2 (wago.tools): 3312 has no row at all,
        -- and 3313 / 3314 are "Raid Renown - Gallagio" tracker rows, not Radiant crest currencies.
        -- The real S1 spark currency is Radiant Spark Dust (3212), matching S2's Tidal Spark Dust.
        keyCurrencies = {
            [3378] = { name = "Dawnlight Manaflux", category = "catalyst" },
            [3212] = { name = "Radiant Spark Dust", category = "spark" },
        },
        -- "Where to farm" tooltip copy: the activity list in each crest's CurrencyTypes.Description_lang.
        crestSources = {
            [3383] = {
                "Repeatable Outdoor Events",
                "Tier 4 Delves",
                "Prey Hunts (Normal)",
            },
            [3341] = {
                "Repeatable Outdoor Events",
                "Raid Finder Voidspire, The Dreamrift, March On Quel\226\128\153Danas",
                "Heroic Season Dungeons",
                "Delves (Tiers 5 to 6)",
                "Trovehunter\226\128\153s Bounty (Tiers 4 to 5)",
                "Prey Hunts (Hard)",
            },
            [3343] = {
                "Weekly Outdoor Events",
                "Normal Voidspire, The Dreamrift, March On Quel\226\128\153Danas",
                "Mythic Season Dungeons",
                "Mythic Keystone Dungeons (+2 to +3)",
                "Delves (Tiers 7 to 10)",
                "Trovehunter\226\128\153s Bounty (Tiers 6 to 7)",
                "Prey Hunts (Nightmare)",
            },
            [3345] = {
                "Heroic Voidspire, The Dreamrift, March On Quel\226\128\153Danas",
                "Mythic Keystone Dungeons (+4 to +8)",
                "Delves (Tier 11)",
                "Trovehunter\226\128\153s Bounty (Tiers 8 and up)",
                "Prey Hunts (Nightmare)",
            },
            [3347] = {
                "Mythic Voidspire, The Dreamrift, March On Quel\226\128\153Danas",
                "Mythic Keystone Dungeons (+9 and up)",
            },
        },
    },

    -- MIDNIGHT SEASON 2 (12.1 "Curse of Ula'tek") - Mistcrests
    -- Season opens 2026-08-18; patch 12.1 shipped 2026-08-11, so both seasons coexist
    -- in the client for a week. ResolveFromAPI below picks the live one at runtime.
    [2] = {
        label = "Midnight Season 2",
        crestPerLevel = 20,
        goldPerLevelCopper = STEP_GOLD_COPPER,
        weeklyCapPerTier = 100,
        -- Currency IDs verified on Wowhead 12.1.0 (currency=3442..3446).
        crestIDs = {
            Adventurer = 3442,
            Veteran    = 3443,
            Champion   = 3444,
            Hero       = 3445,
            Myth       = 3446,
        },
        crestNames = {
            [3442] = "Adventurer Mistcrest",
            [3443] = "Veteran Mistcrest",
            [3444] = "Champion Mistcrest",
            [3445] = "Hero Mistcrest",
            [3446] = "Myth Mistcrest",
        },
        -- Item level of ranks 1..6, from the client's own upgrade groups (12.1.7.71586, read 2026-12-25):
        -- ItemBonusListGroupEntry groups 614-618 -> ItemBonus type 49 -> ItemScalingConfig.ItemLevel.
        -- Step pattern per track: +3, +3, +4, +3, +3. The crest descriptions in CurrencyTypes name
        -- ranks 2 and 6 and agree. Saved item links agree as well (rank 1 = 305, rank 4 = 315 on Hero).
        -- 276 and 289 are also Season 1 Hero / Myth 6/6, so the item level alone does not tell the
        -- season: trackBonusIDs below does.
        trackIlvls = {
            Adventurer = { 266, 269, 272, 276, 279, 282 },
            Veteran    = { 279, 282, 285, 289, 292, 295 },
            Champion   = { 292, 295, 298, 302, 305, 308 },
            Hero       = { 305, 308, 311, 315, 318, 321 },
            Myth       = { 318, 321, 324, 328, 331, 334 },
        },
        -- Same reading as Season 1, groups 614-618.
        trackBonusIDs = {
            Adventurer = { 12817, 12818, 12819, 12820, 12821, 12822, 12823, 12824 },
            Veteran    = { 12825, 12826, 12827, 12828, 12829, 12830, 12831, 12832 },
            Champion   = { 12833, 12834, 12835, 12836, 12837, 12838, 12839, 12840 },
            Hero       = { 12841, 12842, 12843, 12844, 12845, 12846, 12847, 12848 },
            Myth       = { 12849, 12850, 12851, 12852, 12853, 12854, 12855, 12856, 13848 },
        },
        -- 13751 is the season spark. The Veteran crest turns a Rare craft Epic, so the quality on the
        -- finished item does not tell which recipe made it; the bonus does.
        craftedBonusIDs = {
            [13751] = 4, [13835] = 4, [13836] = 4,
            [13849] = 3, [13850] = 3,
        },
        -- Caps are the top of "sets the item level of the resulting item to X-Y based on Quality" in the
        -- crest descriptions. Costs: ModifiedCraftingSpellSlot.ReagentCount is 80 on every recipe that
        -- takes a crest (slot 392 for Hero / Myth, 469 and 470 for Adventurer / Veteran).
        craftedTiers = {
            { crestID = 3446, name = "Myth",       maxIlvl = 331, cost = 80, quality = 4 },
            { crestID = 3445, name = "Hero",       maxIlvl = 318, cost = 80, quality = 4 },
            { crestID = 3443, name = "Veteran",    maxIlvl = 292, cost = 80, quality = 3 },
            { crestID = 3442, name = "Adventurer", maxIlvl = 279, cost = 80, quality = 3 },
        },
        -- Both verified against CurrencyTypes.db2 on 2026-08-31 (wago.tools).
        -- "Spark of Tides" does not exist - the S2 spark currency is Tidal Spark Dust (3509),
        -- the direct counterpart of S1's Radiant Spark Dust (3212). Ascendant Venomstone is not
        -- a currency at all: no CurrencyTypes row under that name, so it does not belong here.
        keyCurrencies = {
            [3465] = { name = "Venomblight Manaflux", category = "catalyst" },
            [3509] = { name = "Tidal Spark Dust", category = "spark" },
        },
        -- Straight from each crest's Description_lang in CurrencyTypes.db2 (2026-08-31), so
        -- these are the client's own lists, not preview copy. Note the keystone bands: Hero is
        -- +4 to +8 and Myth is +9 and up, both of which the previews had wrong.
        crestSources = {
            [3442] = {
                "Repeatable Outdoor Events",
                "Tier 4 Delves",
            },
            [3443] = {
                "Repeatable Outdoor Events",
                "Raid Finder The Venomous Abyss",
                "Heroic Season Dungeons",
                "Delves (Tiers 5 to 6)",
                "Trovehunter\226\128\153s Bounty (Tiers 4 to 5)",
            },
            [3444] = {
                "Weekly Outdoor Events",
                "Normal The Venomous Abyss",
                "Mythic Season Dungeons",
                "Mythic Keystone Dungeons (+2 to +3)",
                "Delves (Tiers 7 to 10)",
                "Trovehunter\226\128\153s Bounty (Tiers 6 to 7)",
            },
            [3445] = {
                "Heroic The Venomous Abyss",
                "Mythic Keystone Dungeons (+4 to +8)",
                "Delves (Tier 11)",
                "Trovehunter\226\128\153s Bounty (Tiers 8 and up)",
            },
            [3446] = {
                "Mythic The Venomous Abyss",
                "Mythic Keystone Dungeons (+9 and up)",
            },
        },
    },
}

-- Season-independent currencies that stay highlighted across rollovers.
SeasonData.SHARED_KEY_CURRENCIES = {
    [3028] = { name = "Restored Coffer Key", category = "delves" },
}

SeasonData.LATEST_SEASON = 2

-- Locale keys for track labels. Keyed by ENGLISH TRACK NAME (not currency ID) so
-- NormalizeUpgradeTrackName can map a localized track string back to its English name.
SeasonData.TRACK_LABEL_KEYS = {
    Adventurer = "PVE_CREST_ADV",
    Veteran    = "PVE_CREST_VET",
    Champion   = "PVE_CREST_CHAMP",
    Hero       = "PVE_CREST_HERO",
    Myth       = "PVE_CREST_MYTH",
}

-- Canonical track order, low -> high. Stable across seasons so far.
SeasonData.TRACK_ORDER = { "Adventurer", "Veteran", "Champion", "Hero", "Myth" }

-- ACTIVE SEASON

SeasonData.current = nil

local rebuildCallbacks = {}

---Get the data table for the currently applied season (falls back to the latest).
function SeasonData:GetActive()
    return self.SEASONS[self.current or self.LATEST_SEASON] or self.SEASONS[self.LATEST_SEASON]
end

---Register a callback that refills derived tables when the season changes.
---The callback fires IMMEDIATELY once so load-time consumers get populated tables,
---then again on every Apply(). It receives the active season table and its number.
function SeasonData:RegisterRebuild(fn)
    if type(fn) ~= "function" then return end
    rebuildCallbacks[#rebuildCallbacks + 1] = fn
    fn(self:GetActive(), self.current or self.LATEST_SEASON)
end

---Switch the active season and refill every registered consumer. No-op if unchanged.
function SeasonData:Apply(seasonNumber)
    if not self.SEASONS[seasonNumber] then return false end
    if self.current == seasonNumber then return false end
    self.current = seasonNumber
    local active = self.SEASONS[seasonNumber]
    for i = 1, #rebuildCallbacks do
        local ok, err = pcall(rebuildCallbacks[i], active, seasonNumber)
        if not ok and ns.DebugPrint then
            ns.DebugPrint("|cffFF6B6B[SeasonData]|r rebuild callback failed: " .. tostring(err))
        end
    end
    if ns.DebugPrint then
        ns.DebugPrint("|cff9370DB[SeasonData]|r Active season -> " .. tostring(seasonNumber) .. " (" .. tostring(active.label) .. ")")
    end
    return true
end

---Does this season's crest currency look live to the client right now?
---A crest only gets a season cap / weekly cap while its season is running, and a player
---who has played the season will also have quantity or totalEarned on it.
---Confirmed against live 12.1 SavedVariables: the active character holds Adventurer/Veteran/
---Champion Mistcrest (30/55/80) while every Dawncrest sits at 0, so the quantity signal already
---separates the seasons before the 2026-08-18 flip. maxQuantity is kept as the leading check for
---fresh characters who hold no crests yet.
local function SeasonLooksActive(season)
    if not C_CurrencyInfo or not C_CurrencyInfo.GetCurrencyInfo then return false end
    for _, currencyID in pairs(season.crestIDs) do
        local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, currencyID)
        if ok and info then
            if (info.maxQuantity or 0) > 0 then return true end
            if (info.quantity or 0) > 0 then return true end
            if (info.totalEarned or 0) > 0 then return true end
        end
    end
    return false
end

---Detect the live season from the currency API and apply it.
---Walks newest -> oldest so a fresh season wins over leftover crests from the old one.
---Safe to call repeatedly; Apply() no-ops when nothing changed.
function SeasonData:ResolveFromAPI()
    -- Preferred: Blizzard tells us outright. Confirmed live in 12.1 (returns 2, and PvECacheService
    -- already persists it as pveCache.delves.season). Only fall through to the crest heuristic when
    -- this API is missing or returns something we have no data for.
    if C_DelvesUI and C_DelvesUI.GetCurrentDelvesSeasonNumber then
        local ok, seasonNum = pcall(C_DelvesUI.GetCurrentDelvesSeasonNumber)
        if ok and type(seasonNum) == "number" and self.SEASONS[seasonNum] then
            self:Apply(seasonNum)
            return seasonNum
        end
    end

    for seasonNumber = self.LATEST_SEASON, 1, -1 do
        local season = self.SEASONS[seasonNumber]
        if season and SeasonLooksActive(season) then
            self:Apply(seasonNumber)
            return seasonNumber
        end
    end
    -- Nothing readable yet (API not warm, or brand-new character): keep whatever is applied.
    return self.current or self.LATEST_SEASON
end

---Debug/manual override, e.g. to preview next season's tables before it opens.
function SeasonData:ForceSeason(seasonNumber)
    return self:Apply(seasonNumber)
end

-- CONSTANTS BRIDGE
--
-- Constants.lua no longer owns the season block. Populate it here so every existing
-- Constants.CREST_UI / Constants.MIDNIGHT_KEY_CURRENCIES reader keeps working, and
-- mutate in place because Constants is captured as an upvalue all over the addon.

local Constants = ns.Constants
if Constants then
    Constants.CREST_UI = Constants.CREST_UI or {
        COLUMN_IDS = {},
        DISPLAY_NAMES = {},
        PVE_LABEL_KEYS = {},
        SOURCES = {},
        WEEKLY_CAP_PER_TIER = 100,
    }
    -- Back-compat alias: older call sites still say DAWNCREST_UI.
    Constants.DAWNCREST_UI = Constants.CREST_UI
    Constants.MIDNIGHT_KEY_CURRENCIES = Constants.MIDNIGHT_KEY_CURRENCIES or {}

    SeasonData:RegisterRebuild(function(season)
        local ui = Constants.CREST_UI
        local order = SeasonData.TRACK_ORDER
        local labelKeys = SeasonData.TRACK_LABEL_KEYS

        table.wipe(ui.COLUMN_IDS)
        table.wipe(ui.DISPLAY_NAMES)
        table.wipe(ui.PVE_LABEL_KEYS)
        table.wipe(ui.SOURCES)
        for i = 1, #order do
            local trackName = order[i]
            local currencyID = season.crestIDs[trackName]
            if currencyID then
                ui.COLUMN_IDS[#ui.COLUMN_IDS + 1] = currencyID
                ui.DISPLAY_NAMES[currencyID] = season.crestNames[currencyID]
                ui.PVE_LABEL_KEYS[currencyID] = labelKeys[trackName]
                ui.SOURCES[currencyID] = season.crestSources and season.crestSources[currencyID]
            end
        end
        ui.WEEKLY_CAP_PER_TIER = season.weeklyCapPerTier or 100

        local keys = Constants.MIDNIGHT_KEY_CURRENCIES
        table.wipe(keys)
        for currencyID, entry in pairs(SeasonData.SHARED_KEY_CURRENCIES) do
            keys[currencyID] = entry
        end
        for currencyID, entry in pairs(season.keyCurrencies or {}) do
            keys[currencyID] = entry
        end
    end)
end
