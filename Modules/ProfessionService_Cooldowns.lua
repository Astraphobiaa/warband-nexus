--[[
    Warband Nexus - Profession recipe cooldowns (split from ProfessionService.lua, 2026-12-23)

    Read for the open profession, and again after every craft. bucket.cooldownsReadAt is the time of a
    reading that covered the whole skill line, also when nothing is on cooldown. A craft removes that
    time at once: until a reading after the craft covers the crafted recipe, a cooldown just used
    could still be stored as ready.

    API (Blizzard_APIDocumentationGenerated, live 12.1.7.71586, 2026-12-23): TRADE_SKILL_CRAFT_BEGIN
    (recipeSpellID); TRADE_SKILL_ITEM_CRAFTED_RESULT / TRADE_SKILL_CURRENCY_REWARD_RESULT (data, names
    no recipe); UPDATE_TRADESKILL_CAST_STOPPED (isScrapping); UNIT_SPELLCAST_SUCCEEDED / _INTERRUPTED /
    _FAILED (unitTarget, castGUID, spellID; can be secret). GetRecipeCooldown is not in the generated
    docs; Blizzard_Professions.lua reads cooldown (nil: none), isDayCooldown, charges, maxCharges.

    Loaded after ProfessionService_Readings.lua; publishes on ns.ProfessionServiceShared (PS).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local issecretvalue = issecretvalue
local PS = ns.ProfessionServiceShared

assert(PS and PS.NewReadingWatch, "ProfessionService_Cooldowns.lua loaded before ProfessionService_Readings.lua - check the TOC")

local SafeNumber = PS.SafeNumber

local FULL_COOLDOWN_RESCAN_INTERVAL = 3600  -- Full rescan every 1 hour
local lastFullCooldownScan = {}             -- [skillLineID] = time() of a scan that read every recipe

local cooldownWatch
local craft = nil          -- the last craft begun: { line = skillLineID|nil, recipe = recipeID|nil }
local crafting = false     -- begun and not ended yet
local uncovered = {}       -- [skillLineID] = { [recipeID] = true }: crafted, not read since

local function CooldownStateFingerprint(entries)
    local parts = {}
    for recipeID, entry in pairs(entries) do
        local remaining = 0
        if entry.cooldownEnd and entry.lastUpdate then
            remaining = entry.cooldownEnd - entry.lastUpdate
        end
        parts[#parts + 1] = tostring(recipeID) .. ":"
            .. tostring(entry.charges or 0) .. ":"
            .. tostring(entry.maxCharges or 0) .. ":"
            .. tostring(remaining)
    end
    table.sort(parts)
    return table.concat(parts, ";")
end

---@return table|nil { seconds, isDay, charges, maxCharges }; nil when unreadable, seconds 0 without a cooldown
local function ReadRecipeCooldown(recipeID)
    local ok, cooldown, isDayCooldown, charges, maxCharges = pcall(C_TradeSkillUI.GetRecipeCooldown, recipeID)
    if not ok then return nil end
    if issecretvalue and (issecretvalue(cooldown) or issecretvalue(isDayCooldown)
        or issecretvalue(charges) or issecretvalue(maxCharges)) then
        return nil
    end
    return { seconds = SafeNumber(cooldown) or 0, isDay = isDayCooldown == true,
        charges = SafeNumber(charges), maxCharges = SafeNumber(maxCharges) }
end

local function ReadRecipeNameAndIcon(recipeID)
    local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeID)
    if not ok or type(info) ~= "table" then return nil, nil end
    return PS.SafeAPIString(info.name), info.icon
end

--[[
    Collect recipe cooldown data for the currently open profession.

    Dynamically scans all known recipes for cooldowns (no hardcoded list).
    Stores per expansion (keyed by skillLineID):
    {
        [recipeID] = {
            recipeName   = string,
            recipeIcon   = number,
            cooldownEnd  = number,       -- time() + remaining cooldown (0 = ready)
            duration     = number,       -- Full cooldown duration in seconds
            charges      = number|nil,   -- Current charges
            maxCharges   = number|nil,   -- Max charges
            lastUpdate   = number,
        },
    }

    Optimization: After first full scan, stores cooldownRecipeIDs[skillLineID]
    so subsequent opens only check known-cooldown recipes + periodic full rescan.
]]
function PS.CollectCooldownData()
    if not WarbandNexus.db or not C_TradeSkillUI or not C_TradeSkillUI.GetRecipeCooldown then return end
    if not PS.IsProfessionTradeWindowReady() or PS.IsForeignTradeSkillWindow() then return end

    local charKey = PS.ResolveTrackedCharactersTableKey()
    local charData = charKey and WarbandNexus.db.global.characters and WarbandNexus.db.global.characters[charKey]
    local skillLineID = PS.GetOpenTradeSkillChildSkillLineID()
    if not charData or not skillLineID then return end

    if not charData.professionCooldowns then charData.professionCooldowns = {} end
    if not charData.cooldownRecipeIDs then charData.cooldownRecipeIDs = {} end
    if not charData.professionCooldowns[skillLineID] then charData.professionCooldowns[skillLineID] = {} end

    -- Decide: full scan vs targeted scan of known cooldown recipes
    local now = time()
    local knownIDs = charData.cooldownRecipeIDs[skillLineID]
    local needFullScan = not knownIDs or not lastFullCooldownScan[skillLineID]
        or (now - lastFullCooldownScan[skillLineID]) >= FULL_COOLDOWN_RESCAN_INTERVAL

    local recipeIDsToCheck, inCheck = {}, {}
    local function Check(recipeID)
        if inCheck[recipeID] then return end
        inCheck[recipeID] = true
        recipeIDsToCheck[#recipeIDsToCheck + 1] = recipeID
    end
    if needFullScan then
        local ok, allIDs = pcall(C_TradeSkillUI.GetAllRecipeIDs)
        if not ok or type(allIDs) ~= "table" or #allIDs == 0 then return end
        for i = 1, #allIDs do Check(allIDs[i]) end
    else
        for i = 1, #knownIDs do Check(knownIDs[i]) end
    end
    -- A recipe crafted since the last reading may never have been seen on cooldown.
    for recipeID in pairs(uncovered[skillLineID] or {}) do Check(recipeID) end

    local entries = charData.professionCooldowns[skillLineID]
    local prevFingerprint = CooldownStateFingerprint(entries)
    local onCooldownIDs = {}
    local readAll = true

    for i = 1, #recipeIDsToCheck do
        local recipeID = recipeIDsToCheck[i]
        local cd = ReadRecipeCooldown(recipeID)
        local prev = entries[recipeID]
        if not cd then
            readAll = false
            if prev then onCooldownIDs[#onCooldownIDs + 1] = recipeID end
        elseif prev or cd.seconds > 0 or (cd.maxCharges and cd.charges and cd.charges < cd.maxCharges) then
            local recipeName, recipeIcon = ReadRecipeNameAndIcon(recipeID)
            entries[recipeID] = {
                recipeName  = recipeName or (prev and prev.recipeName) or ((ns.L and ns.L["UNKNOWN"]) or "Unknown"),
                recipeIcon  = recipeIcon or (prev and prev.recipeIcon) or 134400,
                cooldownEnd = cd.seconds > 0 and (now + cd.seconds) or 0,
                duration    = cd.seconds > 0 and (cd.isDay and 86400 or cd.seconds) or 0,
                charges     = cd.charges,
                maxCharges  = cd.maxCharges,
                lastUpdate  = now,
            }
            onCooldownIDs[#onCooldownIDs + 1] = recipeID
        end
    end

    -- Known cooldown recipe IDs for targeted future scans
    if #onCooldownIDs > 0 then charData.cooldownRecipeIDs[skillLineID] = onCooldownIDs end

    if needFullScan then
        if readAll then lastFullCooldownScan[skillLineID] = now end
        -- Clean up entries that are no longer in the recipe list (profession dropped, etc.)
        for recipeID in pairs(entries) do
            if not inCheck[recipeID] then entries[recipeID] = nil end
        end
    end

    local bucket = PS.EnsureSkillLineBucket(charData, skillLineID, PS.GetOpenBaseProfessionName(), nil)
    if bucket then
        bucket.cooldowns = entries
        -- During a craft, or right after it, the client may still hold the state before it.
        if readAll and not crafting and cooldownWatch.IsSettled() then
            bucket.cooldownsReadAt = now
            uncovered[skillLineID] = nil
        end
    end

    if CooldownStateFingerprint(entries) ~= prevFingerprint then
        PS.NotifyCollectorUpdate("cooldowns", E.PROFESSION_COOLDOWNS_UPDATED, charKey)
    end
end

cooldownWatch = PS.NewReadingWatch(function()
    if not ns.Utilities:IsModuleEnabled("professions") or not PS.IsCurrentCharacterTracked() then return end
    PS.CollectCooldownData()
end)

---A craft may have used the recipe's cooldown: no reading before now covers it.
---Runs whatever the module or tracking state is, because the stored time is wrong either way.
local function DropCoveredBy(skillLineID, recipeID)
    if skillLineID and recipeID then
        uncovered[skillLineID] = uncovered[skillLineID] or {}
        uncovered[skillLineID][recipeID] = true
    else
        -- Unknown recipe or line: only a scan of every recipe covers it.
        wipe(lastFullCooldownScan)
    end
    local charKey = PS.ResolveTrackedCharactersTableKey()
    local chars = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters
    local charData = charKey and chars and chars[charKey]
    local buckets = charData and charData.professionData and charData.professionData.bySkillLine or {}
    for line, bucket in pairs(buckets) do
        if type(bucket) == "table" and (not skillLineID or line == skillLineID) then
            bucket.cooldownsReadAt = nil
        end
    end
end

-- Unit events are only heard during a craft, so other spells never wake this file.
local castFrame
local CAST_EVENTS = { "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED" }

---@param crafted boolean false when the cast ended without a craft
local function OnCraftEnded(crafted)
    crafting = false
    if castFrame then
        for i = 1, #CAST_EVENTS do castFrame:UnregisterEvent(CAST_EVENTS[i]) end
    end
    if crafted then
        DropCoveredBy(craft and craft.line, craft and craft.recipe)
    end
    cooldownWatch.Changed()
end

local function OnCraftBegin(_, recipeSpellID)
    local line
    if PS.IsProfessionTradeWindowReady() and not PS.IsForeignTradeSkillWindow() then
        line = PS.GetOpenTradeSkillChildSkillLineID()
    end
    craft = { line = line, recipe = SafeNumber(recipeSpellID) }
    crafting = true
    DropCoveredBy(craft.line, craft.recipe)
    if not castFrame then
        castFrame = CreateFrame("Frame")
        castFrame:SetScript("OnEvent", function(_, event, _, _, spellID)
            spellID = SafeNumber(spellID)
            -- An unreadable spell can be the craft; ending it early is safe, its result is still heard.
            if spellID and craft and craft.recipe and spellID ~= craft.recipe then return end
            OnCraftEnded(event == "UNIT_SPELLCAST_SUCCEEDED")
        end)
    end
    for i = 1, #CAST_EVENTS do castFrame:RegisterUnitEvent(CAST_EVENTS[i], "player") end
end

local function OnCraftResult() OnCraftEnded(true) end
local function OnCraftCastStopped() if crafting then OnCraftEnded(false) end end

local CooldownEvents = {} -- AceEvent listener object
local EVENT_HANDLERS = {
    TRADE_SKILL_CRAFT_BEGIN = OnCraftBegin,
    TRADE_SKILL_ITEM_CRAFTED_RESULT = OnCraftResult,
    TRADE_SKILL_CURRENCY_REWARD_RESULT = OnCraftResult,
    UPDATE_TRADESKILL_CAST_STOPPED = OnCraftCastStopped,
}
for event, handler in pairs(EVENT_HANDLERS) do
    pcall(WarbandNexus.RegisterEvent, CooldownEvents, event, handler) -- unknown on some clients
end
