--[[
    Warband Nexus - Professions: readers of the stored profession values.

    One answer per value for the Professions tab (cell, sort, tooltip), the profession info window and
    the Characters row, so that they can not disagree. nil = never read: shown as "--", never as 0 and
    never as done. Only the Midnight line of a profession counts: another expansion's pool is not shown
    in its place.
]]
local ADDON_NAME, ns = ...
ns.ProfessionsUI = ns.ProfessionsUI or {}
local ProfUI = ns.ProfessionsUI
local format, floor, max = string.format, math.floor, math.max

local function L(key, fallback)
    local tbl = ns.L
    return (tbl and tbl[key]) or fallback
end

local function IsMidnight(slID)
    return ProfUI.IsMidnightSkillLineID(slID)
end

--- Row of a table keyed by child skill line. Old data also has rows under the profession name; such a
--- row only counts when it names a Midnight line itself.
function ProfUI.GetLineRow(tbl, slID, profName)
    if type(tbl) ~= "table" then return nil end
    if not slID then
        for key, row in pairs(tbl) do
            if type(row) == "table" and profName and row.professionName == profName
                and IsMidnight(tonumber(row.skillLineID or key)) then
                return row
            end
        end
        return nil
    end
    slID = tonumber(slID)
    if not IsMidnight(slID) then return nil end
    local row = tbl[slID] or tbl[tostring(slID)]
    if type(row) == "table" then return row end
    row = profName and tbl[profName]
    if type(row) == "table" and tonumber(row.skillLineID) == slID then return row end
    return nil
end

---@return table|nil row with a cap above 0
function ProfUI.GetConcentration(char, profName, slID)
    local row = ProfUI.GetLineRow(char.concentration, slID, profName)
    return row and (tonumber(row.max) or 0) > 0 and row or nil
end

function ProfUI.GetKnowledge(char, profName, slID)
    return ProfUI.GetLineRow(char.knowledgeData, slID, profName)
end

---@return number|nil current spent + unspent points; nil when neither was read
---@return number|nil maximum
function ProfUI.GetKnowledgePoints(row)
    if not row or (row.spentPoints == nil and row.unspentPoints == nil) then return nil, nil end
    local cap = tonumber(row.maxPoints) or 0
    return (tonumber(row.spentPoints) or 0) + (tonumber(row.unspentPoints) or 0), cap > 0 and cap or nil
end

function ProfUI.GetRecipes(char, slID)
    return slID and ProfUI.GetLineRow(char.recipes, slID) or nil
end

---Current and total of one counter column.
---@param key string recipes, firstCraft, uniques, treatise, weeklyQuest, treasure, gathering, catchUp
---@return number|nil current nil: never read
---@return number|nil total 0: the profession has no such source
---@return boolean|nil stale the reading is older than the last weekly reset and may be outdated
function ProfUI.GetCounter(char, slID, key)
    if not slID or not IsMidnight(slID) then return nil, nil end
    if key == "recipes" then
        local row = ProfUI.GetRecipes(char, slID)
        if not row or not row.knownCount or not row.totalCount then return nil, nil end
        return row.knownCount, row.totalCount
    end
    local PS, data = ns.ProfessionServiceShared, ns.ProfessionMidnightData
    if key == "firstCraft" then
        if data and data.firstCraftTotal[slID] == 0 then return 0, 0 end
        local row = ProfUI.GetRecipes(char, slID)
        if row and row.firstCraftDoneCount and row.firstCraftTotalCount then
            return row.firstCraftDoneCount, row.firstCraftTotalCount
        end
    elseif key ~= "catchUp" then
        local sources = PS and PS.MIDNIGHT_WEEKLY_SOURCES and PS.MIDNIGHT_WEEKLY_SOURCES[slID]
        if sources and not sources[key] then return 0, 0 end
    end
    local progress = ns.GetCharacterWeeklyKnowledge and ns.GetCharacterWeeklyKnowledge(char, slID)
    local entry = progress and progress[key]
    local current, total = entry and tonumber(entry.current), entry and tonumber(entry.total)
    if not current or not total then return nil, nil end
    return math.min(current, total), total, entry.stale == true
end

---@return number|nil time() of the reading behind the First Craft value: bonuses that all have a quest are
---read with the weekly progress, the others come from the recipe scan, which a login does not repeat
function ProfUI.GetFirstCraftReadTime(char, slID)
    local data = ns.ProfessionMidnightData
    if data and data.firstCraftByQuestOnly[slID] then
        local progress = ns.GetCharacterWeeklyKnowledge(char, slID)
        return progress and progress.readAt
    end
    local recipes = ProfUI.GetRecipes(char, slID)
    return recipes and recipes.lastScan
end

---@return number|nil time() of the last read of the profession's equipment slots, also of empty ones
function ProfUI.GetEquipmentReadTime(char, profName)
    local store = type(char.professionEquipment) == "table" and char.professionEquipment or {}
    local row = store[profName]
    return store._scannedAt and store._scannedAt[profName] or type(row) == "table" and row.lastUpdate or nil
end

---@return number|nil time() of the newest reading of the stored cooldowns
function ProfUI.GetCooldownReadTime(char, slID)
    local readAt
    for _, info in pairs(slID and ProfUI.GetLineRow(char.professionCooldowns, slID) or {}) do
        readAt = max(readAt or 0, tonumber(info.lastUpdate) or 0)
    end
    return readAt
end

---@return number ready recipes that can be crafted now
---@return number total recipes with a stored cooldown
function ProfUI.GetCooldownCounts(char, slID)
    local rows = slID and ProfUI.GetLineRow(char.professionCooldowns, slID)
    local ready, total = 0, 0
    if rows then
        local GetState, now = ns.ProfessionServiceShared.GetCooldownState, time()
        for _, info in pairs(rows) do
            total = total + 1
            if GetState(info, now) then ready = ready + 1 end
        end
    end
    return ready, total
end

function ProfUI.FormatDuration(seconds)
    local minutes = max(1, floor(seconds / 60))
    local hours, days = floor(minutes / 60), floor(minutes / 1440)
    if days > 0 then
        return format(L("PROF_CONCENTRATION_DAYS_HOURS_MIN", "%d Days %d Hours %d Min"), days, hours % 24, minutes % 60)
    elseif hours > 0 then
        return format(L("PROF_CONCENTRATION_HOURS_MIN", "%d Hours %d Min"), hours, minutes % 60)
    end
    return format(L("PROF_CONCENTRATION_MINUTES_ONLY", "%d Min"), minutes)
end

---Status of one stored cooldown: "7 / 10  16 Hours 5 Min", "Ready", ...
---@return string text
---@return boolean ready
function ProfUI.FormatCooldown(info, now)
    local ready, charges, maxCharges, left = ns.ProfessionServiceShared.GetCooldownState(info, now)
    local text = charges and format("%d / %d", charges, maxCharges) or nil
    if left and left > 0 then
        text = (text and text .. "  " or "") .. ProfUI.FormatDuration(left)
    elseif not text then
        text = ready and L("PROF_INFO_READY", "Ready") or "--"
    end
    return text, ready
end

function ProfUI.FormatAge(timestamp)
    local seconds = max(0, time() - timestamp)
    if seconds < 60 then return L("COLLECTIONS_RECENT_JUST_NOW", "Just now") end
    if seconds < 3600 then return format(L("COLLECTIONS_RECENT_MINUTES_AGO", "%d min ago"), floor(seconds / 60)) end
    if seconds < 86400 then return format(L("COLLECTIONS_RECENT_HOURS_AGO", "%d hr ago"), floor(seconds / 3600)) end
    return format(L("COLLECTIONS_RECENT_DAYS_AGO", "%d days ago"), floor(seconds / 86400))
end
