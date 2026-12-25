--[[
    Warband Nexus - Profession SavedVariables migrations (MigrationService satellite)

    Corrects what older versions counted wrong, for every character and without a login. What the stored
    data cannot answer becomes unknown (nil), never 0 and never "done".
]]
local ADDON_NAME, ns = ...
local MigrationService = ns.MigrationService
assert(MigrationService, "MigrationService_Professions.lua: load MigrationService.lua first")

local max = math.max

--- totalRanks / spentRanks counted the free unlock rank of every node; the node counts say how many.
---@param seen table [specTabs] = its sums: the knowledge row and the bucket can share one table
local function CorrectKnowledgeRow(row, seen)
    local tabs = type(row) == "table" and row.specTabs
    if type(tabs) ~= "table" or #tabs == 0 then return end
    local sums = seen[tabs]
    if not sums then
        sums = { old = 0, new = 0, known = true }
        seen[tabs] = sums
        for i = 1, #tabs do
            local tab = tabs[i]
            if type(tab) ~= "table" then
                sums.known = false
            else
                local total, nodes = tonumber(tab.totalRanks), tonumber(tab.totalNodes)
                local spent, allocated = tonumber(tab.spentRanks), tonumber(tab.allocatedNodes)
                if total and nodes then
                    tab.totalRanks = max(0, total - nodes)
                    sums.old, sums.new = sums.old + total, sums.new + tab.totalRanks
                else
                    tab.totalRanks = nil
                    sums.known = false
                end
                tab.spentRanks = spent and allocated and max(0, spent - allocated) or nil
            end
        end
    end
    local maxPoints = tonumber(row.maxPoints)
    if not maxPoints then return end
    if not sums.known then
        row.maxPoints = nil
    elseif maxPoints == sums.old then
        -- Another value came from the game itself or from the points the character has.
        row.maxPoints = max(sums.new, (tonumber(row.spentPoints) or 0) + (tonumber(row.unspentPoints) or 0))
    end
end

--- Before the first-craft correction: it counts the learned recipes that are left.
local function DropNonRecipes(rd, nonRecipe)
    if type(rd.recipeList) ~= "table" then
        if type(rd.knownRecipes) == "table" then
            for recipeID in pairs(nonRecipe) do rd.knownRecipes[recipeID] = nil end
        end
        rd.totalCount, rd.knownCount = nil, nil -- the counts of such an old row cannot be split
        return
    end
    local kept, removed, removedKnown = {}, 0, 0
    for i = 1, #rd.recipeList do
        local recipe = rd.recipeList[i]
        if type(recipe) == "table" and nonRecipe[recipe.recipeID] then
            removed = removed + 1
            if recipe.learned then removedKnown = removedKnown + 1 end
        else
            kept[#kept + 1] = recipe
        end
    end
    if removed == 0 then return end
    rd.recipeList = kept
    rd.totalCount = max(0, (tonumber(rd.totalCount) or 0) - removed)
    rd.knownCount = max(0, (tonumber(rd.knownCount) or 0) - removedKnown)
end

--- done = learned recipes with a bonus - those the game still offered the bonus for.
---@return number|nil done, number|nil total nil when the row cannot answer
local function CorrectFirstCraft(rd, skillLineID, data)
    local total, bonusRecipes = data.firstCraftTotal[skillLineID], data.firstCraft[skillLineID]
    local available = tonumber(rd.firstCraftAvailableCount)
    rd.firstCraftCount = nil
    local done
    if total and total > 0 and available and type(rd.recipeList) == "table"
        and not data.firstCraftByQuestOnly[skillLineID] then
        local learned = 0
        for i = 1, #rd.recipeList do
            local recipe = rd.recipeList[i]
            if type(recipe) == "table" and recipe.learned and bonusRecipes[recipe.recipeID] then learned = learned + 1 end
        end
        if learned >= available then done = learned - available end
    end
    if done then
        rd.firstCraftDoneCount, rd.firstCraftTotalCount = done, total
        return done, total
    end
    rd.firstCraftDoneCount, rd.firstCraftTotalCount, rd.firstCraftAvailableCount = nil, nil, nil
end

--- The scan stored cooldowns of every expansion under the open skill line; the recipe list knows better.
local function DropForeignCooldowns(charData, skillLineID, rd)
    if type(rd.recipeList) ~= "table" or #rd.recipeList == 0 then return end
    local own = {}
    for i = 1, #rd.recipeList do
        local recipe = rd.recipeList[i]
        if type(recipe) == "table" and recipe.recipeID then own[recipe.recipeID] = true end
    end
    local bucket = charData.professionData and charData.professionData.bySkillLine
        and charData.professionData.bySkillLine[skillLineID]
    local rows = { charData.professionCooldowns and charData.professionCooldowns[skillLineID] or {},
        bucket and bucket.cooldowns or {} }
    for i = 1, #rows do
        for recipeID in pairs(rows[i]) do
            if not own[recipeID] then rows[i][recipeID] = nil end
        end
    end
    local ids = charData.cooldownRecipeIDs and charData.cooldownRecipeIDs[skillLineID]
    if type(ids) == "table" then
        local kept = {}
        for i = 1, #ids do
            if own[ids[i]] then kept[#kept + 1] = ids[i] end
        end
        charData.cooldownRecipeIDs[skillLineID] = #kept > 0 and kept or nil
    end
end

--- duration held the seconds that were left when it was read. Only a daily cooldown had the real one.
local function ClearFalseDurations(byRecipe)
    for _, cd in pairs(type(byRecipe) == "table" and byRecipe or {}) do
        if type(cd) == "table" and cd.duration ~= 86400 then cd.duration = nil end
    end
end

---@param db table AceDB root
function MigrationService:MigrateProfessionProgressV2(db)
    if not db or not db.global or db.global.professionProgressV2 then return end
    db.global.professionProgressV2 = true -- first: a second run would subtract the ranks again
    local data = ns.ProfessionMidnightData -- nil on Forever, which has no such rows
    local seenTabs = {}
    for _, charData in pairs(db.global.characters or {}) do
        if type(charData) == "table" then
            local pd = type(charData.professionData) == "table" and charData.professionData or {}
            local buckets = type(pd.bySkillLine) == "table" and pd.bySkillLine or {}
            local mirror = type(charData.professionWeeklyKnowledge) == "table" and charData.professionWeeklyKnowledge or {}
            local recipes = type(charData.recipes) == "table" and charData.recipes or {}

            for _, row in pairs(type(charData.knowledgeData) == "table" and charData.knowledgeData or {}) do
                CorrectKnowledgeRow(row, seenTabs)
            end
            for _, byRecipe in pairs(type(charData.professionCooldowns) == "table" and charData.professionCooldowns or {}) do
                ClearFalseDurations(byRecipe)
            end
            for _, bucket in pairs(buckets) do
                if type(bucket) == "table" then
                    CorrectKnowledgeRow(bucket.knowledge, seenTabs)
                    ClearFalseDurations(bucket.cooldowns)
                end
            end

            for skillLineID in pairs(data and data.firstCraftTotal or {}) do
                local rd, done, total = recipes[skillLineID], nil, nil
                if type(rd) == "table" then
                    DropForeignCooldowns(charData, skillLineID, rd)
                    DropNonRecipes(rd, data.nonRecipe)
                    done, total = CorrectFirstCraft(rd, skillLineID, data)
                end
                local bucket = buckets[skillLineID]
                local progress = type(bucket) == "table" and bucket.weeklyKnowledge or mirror[skillLineID]
                if type(progress) == "table" then
                    progress.firstCraft = done and { current = done, total = total, source = "api_recipe" } or nil
                end
            end
        end
    end
end
