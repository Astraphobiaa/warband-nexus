--[[
    Warband Nexus - Which season, track and rank an item belongs to, read from its link.

    Item levels repeat across seasons (276 is Season 1 Hero 6/6 and Season 2 Adventurer 4/6), so a level
    alone cannot place an item. The bonus IDs in the link can: every upgrade rank and every crafting crest
    or spark leaves its own bonus (SeasonData trackBonusIDs / craftedBonusIDs). The link is saved with the
    gear row, so this works for offline characters and corrects rows stored with a wrong track.

    Loaded after Modules\Data\SeasonData.lua, before Modules\GearService.lua.
]]

local _, ns = ...
local issecretvalue = issecretvalue

local SeasonData = ns.SeasonData
assert(SeasonData, "GearService_ItemSeason: ns.SeasonData missing - check TOC order (Modules\\Data\\SeasonData.lua must load first)")

local QUALITY_RARE, QUALITY_EPIC = 3, 4
-- itemID, enchant, 4 gems, suffix, unique, link level, spec, modifier mask and context precede the count.
local BONUS_COUNT_FIELD = 13

local trackByBonus = {}    -- bonusID -> { season, trackName, rank }
local craftedByBonus = {}  -- bonusID -> { season, recipe quality }
for season, data in pairs(SeasonData.SEASONS) do
    for trackName, ids in pairs(data.trackBonusIDs) do
        for rank = 1, #ids do
            trackByBonus[ids[rank]] = { season, trackName, rank }
        end
    end
    for bonusID, quality in pairs(data.craftedBonusIDs) do
        craftedByBonus[bonusID] = { season, quality }
    end
end

local function ActiveSeason()
    return SeasonData.current or SeasonData.LATEST_SEASON
end

---First entry of `map` for a bonus ID on the link. Only the link's bonus list is read: gem, enchant and
---modifier numbers never match by accident.
---@return table|nil
local function FindBonus(itemLink, map)
    if issecretvalue and issecretvalue(itemLink) then return nil end
    if type(itemLink) ~= "string" then return nil end
    local body = itemLink:match("item:([%-%d:]+)")
    if not body then return nil end
    local field, bonusCount = 0, 0
    for value in (body .. ":"):gmatch("([^:]*):") do
        field = field + 1
        if field == BONUS_COUNT_FIELD then
            bonusCount = tonumber(value) or 0
        end
        if field > BONUS_COUNT_FIELD + bonusCount then break end
        if field > BONUS_COUNT_FIELD then
            local hit = map[tonumber(value)]
            if hit then return hit end
        end
    end
    return nil
end

---Upgrade track the link proves.
---@param itemLink string|nil
---@return boolean known the link carries an upgrade-rank bonus (any season)
---@return string|nil trackName nil when the item belongs to another season: no crest of this season fits it
---@return number|nil rank capped at the track's last crest rank (ranks above it cannot be upgraded)
---@return number|nil maxRank
local function GetLinkTrack(itemLink)
    local hit = FindBonus(itemLink, trackByBonus)
    if not hit then return false end
    if hit[1] ~= ActiveSeason() then return true end
    local maxRank = #SeasonData.SEASONS[hit[1]].trackIlvls[hit[2]]
    return true, hit[2], math.min(hit[3], maxRank), maxRank
end
ns.Gear_GetLinkTrack = GetLinkTrack

---Same reading, also written to the gear row: fields an older scan derived from the item level alone
---(wrong season, wrong rank, locked although it can be upgraded) are replaced by what the link proves.
---@param slot table gear row (db.global.gearData[key].slots[id])
---@return boolean known, string|nil trackName, number|nil rank, number|nil maxRank
function ns.Gear_ApplyLinkTrack(slot)
    local known, trackName, rank, maxRank = GetLinkTrack(slot.itemLink)
    if not known then
        -- A crest or spark bonus proves a crafted item, also on rows saved before isCrafted existed.
        if not slot.isCrafted and FindBonus(slot.itemLink, craftedByBonus) then slot.isCrafted = true end
        return false
    end
    slot.upgradeTrack, slot.currUpgrade, slot.maxUpgrade = trackName, rank, maxRank
    slot.noUpgradeTrack = nil
    -- Crafted items never carry an upgrade-rank bonus.
    if slot.isCrafted then slot.isCrafted = false end
    if not trackName then
        slot.notUpgradeable = true
    elseif rank < maxRank and slot.itemUpgradeable ~= false then
        slot.notUpgradeable = nil
    end
    return true, trackName, rank, maxRank
end

---Gold for one rank on a track, in copper; nil when the track is unknown.
---@return number|nil
function ns.Gear_GetStepGoldCopper(trackName)
    return trackName and ns.UPGRADE_GOLD_PER_LEVEL_COPPER[trackName] or nil
end

-- CRAFTED GEAR

---@return number|nil recipeQuality 3 = Rare recipe, 4 = Epic spark recipe, nil = unknown
---@return number|nil season nil when no crest / spark bonus is on the link
local function ReadCraftedRecipe(slot)
    local hit = FindBonus(slot.itemLink, craftedByBonus)
    if hit then return hit[2], hit[1] end
    local quality = tonumber(slot.quality)
    if quality == QUALITY_RARE or quality == QUALITY_EPIC then return quality, nil end
    return nil, nil
end

---True when this season's crests do not fit the item. Crafted tooltips have no "Upgrade Level" line, so
---noUpgradeTrack says something only when the link cannot answer.
local function IsRecraftBlocked(slot, recipeQuality, season)
    if not recipeQuality then return true end
    if season then
        -- Rare recipes take the outdoor crests of either season; Epic ones need this season's spark.
        return recipeQuality == QUALITY_EPIC and season ~= ActiveSeason()
    end
    -- An Epic made with this season's spark carries the spark's bonus; without one it is older gear.
    if recipeQuality == QUALITY_EPIC and slot.itemLink then return true end
    return slot.noUpgradeTrack == true
end

---Crest tier the item level falls in, among the crests its recipe takes, in the season it was made.
local function CraftedTierName(tiers, recipeQuality, itemLevel)
    local name = "Crafted"
    for i = 1, #tiers do
        local tier = tiers[i]
        if tier.quality == recipeQuality then
            if name ~= "Crafted" and itemLevel > tier.maxIlvl then break end
            name = tier.name
        end
    end
    return name
end

---Upgrade row of a crafted item. It has no rank steps: crests recraft it up to a tier cap, and which
---crests fit depends on the recipe (GearUI GetCraftedIlvlRange compares recipeQuality with the tier).
---@return table
function ns.Gear_BuildCraftedUpgradeRow(slot, itemLevel, watermarkIlvl)
    local recipeQuality, season = ReadCraftedRecipe(slot)
    local blocked = IsRecraftBlocked(slot, recipeQuality, season)
    local tiers = ns.CRAFTED_CREST_TIERS
    local cap
    for i = 1, #tiers do
        if tiers[i].quality == recipeQuality then
            cap = tiers[i].maxIlvl
            break
        end
    end
    local tierName = "Crafted"
    if season or not (blocked and slot.itemLink) then
        tierName = CraftedTierName(season and SeasonData.SEASONS[season].craftedTiers or tiers, recipeQuality, itemLevel)
    end
    return {
        canUpgrade       = not blocked and cap ~= nil and itemLevel < cap,
        isCrafted        = true,
        craftedNoRecraft = blocked or nil,
        recipeQuality    = recipeQuality,
        currentIlvl      = itemLevel,
        nextIlvl         = itemLevel,
        maxIlvl          = cap or itemLevel,
        currUpgrade      = 0,
        maxUpgrade       = 0,
        trackName        = "Crafted",
        craftedTierName  = tierName,
        currencyID       = 0,
        crestCost        = 0,
        moneyCost        = 0,
        watermarkIlvl    = watermarkIlvl,
    }
end
