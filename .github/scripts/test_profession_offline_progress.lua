#!/usr/bin/env lua
--[[
    Regression test: characters that are not logged in show correct progress.

    MigrateProfessionProgressV2 corrects the saved First Craft, Recipes, Knowledge and cooldown rows once,
    the reader raises totals when a source was added, marks an old Catch Up pair as stale, and tells per
    source whether it is done, open or unknown.
]]
local T = dofile(".github/scripts/profession_test_env.lua")
local eq, pair, phase = T.eq, T.pair, T.phase

local ALCH, HERB, ENCH = 2906, 2912, 2909
local OLD_ALCH_UNIQUES = { 89115, 89117, 89114, 89116, 89113, 89112, 89111, 89118, 93794 }

local function Migrate(characters)
    local addon, ns = T.session(characters)
    local db = addon.db
    if ns.MigrationService.MigrateProfessionProgressV2 then ns.MigrationService:MigrateProfessionProgressV2(db) end
    return addon, ns, db
end

local function Tabs()
    return { { tabID = 1, totalRanks = 214, totalNodes = 48, spentRanks = 100, allocatedNodes = 20, state = "1" },
        { tabID = 2, totalRanks = 454, totalNodes = 100, spentRanks = 60, allocatedNodes = 25, state = "1" } }
end

phase("Phase 1: knowledge ranks are corrected once", function()
    local shared = Tabs()
    local characters = {
        -- Same session: both stores hold one table. After a reload: two tables.
        One = { knowledgeData = { [ALCH] = { specTabs = shared, maxPoints = 668, spentPoints = 115, unspentPoints = 3 } },
            professionData = { bySkillLine = { [ALCH] = { knowledge = { specTabs = shared, maxPoints = 668, spentPoints = 115, unspentPoints = 3 } } } } },
        Two = { knowledgeData = { [ALCH] = { specTabs = Tabs(), maxPoints = 668, spentPoints = 115, unspentPoints = 3 } },
            professionData = { bySkillLine = { [ALCH] = { knowledge = { specTabs = Tabs(), maxPoints = 668, spentPoints = 115, unspentPoints = 3 } } } } },
        Game = { knowledgeData = { [ALCH] = { specTabs = Tabs(), maxPoints = 500, spentPoints = 1, unspentPoints = 0 } } },
        Over = { knowledgeData = { [ALCH] = { specTabs = Tabs(), maxPoints = 668, spentPoints = 530, unspentPoints = 0 } } },
        NoNodes = { knowledgeData = { [ALCH] = { specTabs = { { totalRanks = 214 } }, maxPoints = 214, spentPoints = 5, unspentPoints = 0 } } },
    }
    local _, ns, db = Migrate(characters)
    for _, who in ipairs({ "One", "Two" }) do
        local row, bucket = characters[who].knowledgeData[ALCH], characters[who].professionData.bySkillLine[ALCH].knowledge
        eq(row.maxPoints, 520, who .. ": Alchemy maximum")
        eq(bucket.maxPoints, 520, who .. ": maximum of the copy")
        eq(row.specTabs[1].totalRanks, 166, who .. ": tab total")
        eq(bucket.specTabs[1].totalRanks, 166, who .. ": tab total of the copy")
        eq(row.specTabs[1].spentRanks + row.specTabs[2].spentRanks, 115, who .. ": spent ranks equal the points spent")
        eq(row.specTabs[1].totalNodes, 48, who .. ": node counts stay")
    end
    eq(characters.Game.knowledgeData[ALCH].maxPoints, 500, "a maximum from the game itself stays")
    eq(characters.Over.knowledgeData[ALCH].maxPoints, 530, "never below the points the character has")
    eq(characters.NoNodes.knowledgeData[ALCH].maxPoints, nil, "without node counts the maximum is unknown")
    ns.MigrationService:MigrateProfessionProgressV2(db)
    eq(characters.One.knowledgeData[ALCH].maxPoints, 520, "a second run changes nothing")
end)

phase("Phase 2: recipes and first craft from the stored list", function()
    local characters = { Alt = {
        recipes = {
            [ALCH] = { totalCount = 8, knownCount = 6, firstCraftDoneCount = 5, firstCraftTotalCount = 6, firstCraftAvailableCount = 1,
                recipeList = { { recipeID = 1230856, learned = true }, { recipeID = 1230857, learned = true }, { recipeID = 1230887, learned = true },
                    { recipeID = 1230854 }, { recipeID = 1233137, learned = true }, { recipeID = 1265667, learned = true },
                    { recipeID = 471040, learned = true }, { recipeID = 1230855 } } },
            [HERB] = { totalCount = 2, knownCount = 2, firstCraftDoneCount = 42, firstCraftTotalCount = 42, firstCraftAvailableCount = 0,
                recipeList = { { recipeID = 1223099, learned = true }, { recipeID = 1225137, learned = true } } },
            [2907] = { knownCount = 9, totalCount = 20, firstCraftCount = 4, knownRecipes = { [1265652] = true, [1229598] = true } },
        },
        professionData = { bySkillLine = {
            [ALCH] = { weeklyKnowledge = { firstCraft = { current = 5, total = 6 }, lastUpdate = T.now } },
            [HERB] = { weeklyKnowledge = { firstCraft = { current = 42, total = 42 }, lastUpdate = T.now } } } },
    } }
    local addon = Migrate(characters)
    local alt = characters.Alt
    local r = alt.recipes[ALCH]
    eq(r.knownCount .. "/" .. r.totalCount, "4/6", "journal terms and recrafting leave the counts")
    eq(#r.recipeList, 6, "and the list")
    eq(tostring(r.firstCraftDoneCount) .. "/" .. tostring(r.firstCraftTotalCount), "2/37", "learned bonus recipes minus the open one")
    eq(pair(addon:GetCharacterWeeklyKnowledge(alt, ALCH).firstCraft), "2/37", "progress entry corrected")
    eq(pair(addon:GetCharacterWeeklyKnowledge(alt, HERB).firstCraft), "unknown", "Herbalism waits for its quests")
    eq(alt.recipes[HERB].firstCraftTotalCount, nil, "and its recipe row says nothing either")
    eq(alt.recipes[HERB].totalCount, 1, "gathering entries are kept, Overload is not")
    eq(alt.recipes[2907].totalCount, nil, "a row without a list cannot be split: unknown")
    eq(alt.recipes[2907].knownRecipes and alt.recipes[2907].knownRecipes[1229598], true, "its known recipes stay")
end)

phase("Phase 3: cooldown rows", function()
    local function Rows()
        return { [1230891] = { cooldownEnd = 100, duration = 40, charges = 1, maxCharges = 2, lastUpdate = 60 },
            [430315] = { cooldownEnd = 100, duration = 86400, lastUpdate = 60 } }
    end
    local characters = { Alt = {
        recipes = { [ALCH] = { totalCount = 1, knownCount = 1, recipeList = { { recipeID = 1230891, learned = true } } } },
        professionCooldowns = { [ALCH] = Rows(), [2871] = Rows() }, cooldownRecipeIDs = { [ALCH] = { 1230891, 430315 } },
        professionData = { bySkillLine = { [ALCH] = { cooldowns = Rows() } } },
    } }
    Migrate(characters)
    local alt = characters.Alt
    eq(alt.professionCooldowns[ALCH][430315], nil, "a transmute of another expansion leaves the Midnight line")
    eq(alt.professionData.bySkillLine[ALCH].cooldowns[430315], nil, "also in the copy")
    eq(#alt.cooldownRecipeIDs[ALCH], 1, "and in the ID list")
    eq(alt.professionCooldowns[ALCH][1230891].duration, nil, "remaining seconds are no duration")
    eq(alt.professionCooldowns[2871][430315].duration, 86400, "a daily duration is right")
end)

phase("Phase 4: a new one-time source opens for a character that was full, without a login", function()
    local characters = {
        Full = { professionData = { bySkillLine = { [ALCH] = { weeklyKnowledge = {
            uniques = { current = 9, total = 9 }, treatise = { current = 1, total = 1 }, treasure = { current = 1, total = 2 }, lastUpdate = T.now } } } } },
        Part = { professionData = { bySkillLine = { [ALCH] = { weeklyKnowledge = { uniques = { current = 4, total = 9 }, lastUpdate = T.now } } } } },
        None = { professionData = { bySkillLine = { [ALCH] = { weeklyKnowledge = { uniques = { current = 0, total = 9 }, lastUpdate = T.now } } } } },
    }
    local addon = Migrate(characters)
    eq(pair(addon:GetCharacterWeeklyKnowledge(characters.Full, ALCH).uniques), "9/10", "9/9 becomes 9/10")
    local function Groups(who)
        local out = {}
        for _, g in ipairs(addon:GetProfessionKnowledgeSources(characters[who], ALCH).groups) do out[g.key] = g end
        return out
    end
    local full = Groups("Full")
    local allDone = true
    for i = 1, #OLD_ALCH_UNIQUES do allDone = allDone and full.uniques.sources[i].done == true end
    eq(allDone, true, "the nine old sources are known to be done")
    local book = full.uniques.sources[10]
    eq(book.questID .. "," .. book.itemID .. "," .. book.points .. "," .. tostring(book.done), "96459,274500,10,nil", "the new book is listed as unknown")
    eq(full.uniques.pointsTotal, 44, "Alchemy one-time sources give 44 points")
    eq(full.uniques.pointsDone, nil, "points earned are unknown while a source is")
    eq(full.treatise.sources[1].done, true, "a full counter answers for its only quest")
    eq(full.treasure.sources[1].done, nil, "1 of 2 does not say which")
    eq(Groups("Part").uniques.sources[1].done, nil, "4 of 9 does not say which")
    eq(Groups("None").uniques.sources[1].done, false, "0 of 9 says none")
    eq(Groups("None").uniques.sources[10].done, nil, "but nothing about the new one")

    -- The companion export reads the stored rows, so the login sweep corrects every character.
    local sweep = Migrate({ Alt = { professionData = { bySkillLine = { [ALCH] = { weeklyKnowledge = {
        uniques = { current = 9, total = 9 }, lastUpdate = T.now } } } } } })
    sweep:CollectMidnightKnowledgeOnLogin()
    eq(pair(sweep.db.global.characters.Alt.professionData.bySkillLine[ALCH].weeklyKnowledge.uniques), "9/10", "login sweep corrects the stored row")
end)

phase("Phase 5: which source is open, after a real reading", function()
    local row = { professions = { [1] = { name = "Enchanting", skillLine = 333 } } }
    local addon = Migrate({ [T.KEY] = row })
    T.quests = { [89100] = true, [95129] = true, [93698] = true, [95048] = true }
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    local function Read()
        local out = {}
        for _, g in ipairs(addon:GetProfessionKnowledgeSources(row, ENCH).groups) do out[g.key] = g end
        return out
    end
    local g = Read()
    eq(g.uniques.sources[1].done, true, "collected source")
    eq(g.uniques.sources[2].done, false, "open source")
    eq(#g.weeklyQuest.sources, 1, "three weekly variants are one source")
    eq(tostring(g.weeklyQuest.sources[1].questID) .. tostring(g.weeklyQuest.sources[1].done), "93698true", "with the finished variant")
    eq(g.gathering.pointsDone .. "/" .. g.gathering.pointsTotal, "1/9", "gathering points")

    -- The character is offline for a week.
    T.quests = {}
    T.now = T.now + T.WEEK
    g = Read()
    eq(g.uniques.sources[1].done, true, "one-time sources stay done")
    eq(g.gathering.sources[1].done, false, "weekly sources are open again")
    eq(tostring(g.weeklyQuest.sources[1].questID) .. tostring(g.weeklyQuest.sources[1].done), "nilfalse", "so is the weekly quest")
    eq(addon:GetProfessionKnowledgeSources(row, 2871), nil, "no answer for another expansion")
    local never = addon:GetProfessionKnowledgeSources({}, ENCH)
    eq(never.groups[1].sources[1].done, nil, "a character never read: unknown")
    eq(never.groups[1].current, nil, "without a count")
end)

phase("Phase 6: Catch Up of an earlier week is stale", function()
    local row = { professions = { [1] = { name = "Alchemy", skillLine = 171 } } }
    local addon = Migrate({ [T.KEY] = row })
    T.quests = {}
    local currency = { quantity = 702, maxQuantity = 702 }
    C_CurrencyInfo.GetCurrencyInfo = function(id) if id == 3189 then return currency end end
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    local readAt = T.now
    local catchUp = addon:GetCharacterWeeklyKnowledge(row, ALCH).catchUp
    eq(pair(catchUp), "702/702", "live pair")
    eq(catchUp.readAt, readAt, "with its own time")
    eq(catchUp.stale, nil, "current in its week")
    T.now = T.now + 3600
    currency = nil
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(addon:GetCharacterWeeklyKnowledge(row, ALCH).catchUp.readAt, readAt, "an unreadable currency keeps the old time")
    T.now = T.now + T.WEEK
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    catchUp = addon:GetCharacterWeeklyKnowledge(row, ALCH).catchUp
    eq(catchUp.stale, true, "a reset passed since the reading: stale, although the row was refreshed")
    eq(pair(catchUp), "702/702", "the pair itself is not invented anew")
    C_CurrencyInfo.GetCurrencyInfo = function() end
end)

phase("Phase 7: a scan that lists nothing of the line keeps an old-shape row", function()
    local shapes = {
        { knownRecipes = { [1230856] = true }, totalCount = 20, knownCount = 9 },
        { recipeList = { { recipeID = 1230856, learned = true } } },
        { recipeList = {}, totalCount = 20, knownCount = 9 },
    }
    for i = 1, #shapes do
        local stored = shapes[i]
        local row = { name = "T", professions = { [1] = { name = "Test", skillLine = 171 } }, recipes = { [ALCH] = stored } }
        local addon = Migrate({ [T.KEY] = row })
        T.window(ALCH, { [430315] = { line = 2871 } })
        T.scan(addon)
        eq(row.recipes[ALCH] == stored, true, "shape " .. i .. " is not replaced by 0/0")
        T.window(ALCH, { [1230856] = { learned = true, firstCraft = false } })
        T.scan(addon)
        eq(row.recipes[ALCH].totalCount, 1, "shape " .. i .. " is replaced by the first real scan")
    end
    C_TradeSkillUI = nil
end)

T.finish("Profession offline progress suite")
