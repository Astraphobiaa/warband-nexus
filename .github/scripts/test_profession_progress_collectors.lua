#!/usr/bin/env lua
--[[
    Regression test: the profession progress counters show what the character really did.

    - First Craft counts only recipes with a first-craft bonus (client tables 12.1.7.71586), not every
      learned recipe; gathering professions read hidden quests.
    - Recipes leaves out journal terms, recrafting and salvage.
    - Knowledge leaves out the free unlock rank of every node.
    - Uniques know the Coiled Isle books, the weekly quest knows every variant.
    - A weekly "done" is only a completed quest, and a wrong one does not stay for the week; logout and
      early-login answers ("nothing completed") are still no reading.
]]
local T = dofile(".github/scripts/profession_test_env.lua")
local eq, pair, phase = T.eq, T.pair, T.phase

local ALCH, BLACK, HERB, SKIN = 2906, 2907, 2912, 2917

local function NewSession(name, base, extra)
    local row = extra or {}
    row.name = "T"
    row.professions = { [1] = { name = name, skillLine = base } }
    T.quests, T.readyToTurnIn = {}, nil
    local addon, ns = T.session({ [T.KEY] = row })
    return addon, ns, row
end
local function Knowledge(addon, row, sl) return addon:GetCharacterWeeklyKnowledge(row, sl) or {} end

phase("Phase 1: shipped first-craft sets", function()
    local _, ns = NewSession("Alchemy", 171)
    local totals = ns.ProfessionMidnightData and ns.ProfessionMidnightData.firstCraftTotal or {}
    local expected = { [2906] = 37, [2907] = 92, [2909] = 80, [2910] = 96, [2912] = 35, [2913] = 67, [2914] = 72,
        [2915] = 95, [2916] = 24, [2917] = 0, [2918] = 73 }
    for sl, n in pairs(expected) do eq(totals[sl], n, "first-craft recipes of " .. sl) end
end)

phase("Phase 2: recipe scan", function()
    local addon, _, row = NewSession("Alchemy", 171)
    local recipes = {
        [1230856] = { learned = true, firstCraft = false },                   -- crafted once
        [1230887] = { learned = true, firstCraft = true },                    -- learned, bonus open
        [1230854] = { learned = false, firstCraft = true },                   -- not learned
        [1233137] = { learned = true, firstCraft = false },                   -- decor, no bonus
        [1265667] = { learned = true, firstCraft = false },                   -- journal term, only by ID
        [999001] = { learned = true, firstCraft = false, isDummyRecipe = true },
        [471040] = { learned = true, firstCraft = false, isRecraft = true },
        [1233129] = { learned = true, firstCraft = false, isSalvageRecipe = true },
        [999002] = { learned = true, firstCraft = false, line = 2871 },       -- another expansion
    }
    T.window(ALCH, recipes)
    T.scan(addon)
    local r = row.recipes[ALCH]
    eq(r.knownCount .. "/" .. r.totalCount, "3/4", "only real recipes count, also when learned")
    eq(#r.recipeList, 4, "the stored list holds the same recipes")
    eq(tostring(r.firstCraftDoneCount) .. "/" .. tostring(r.firstCraftTotalCount), "1/37", "one bonus used of the whole set")
    eq(r.firstCraftAvailableCount, 1, "one learned recipe still has its bonus")
    eq(pair(Knowledge(addon, row, ALCH).firstCraft), "1/37", "the progress entry says the same")

    -- Dropped and relearned: the recipes are gone, the used bonus is not.
    recipes[1230856].learned = false
    T.scan(addon)
    eq(pair(Knowledge(addon, row, ALCH).firstCraft), "1/37", "an unlearned recipe keeps its used bonus")
    recipes[1230856].learned = true

    recipes[1230887] = "unreadable"
    T.scan(addon)
    eq(pair(Knowledge(addon, row, ALCH).firstCraft), "1/37", "an unreadable recipe keeps the last complete count")

    local fresh, _, freshRow = NewSession("Alchemy", 171)
    T.scan(fresh)
    eq(freshRow.recipes[ALCH].firstCraftTotalCount, nil, "an incomplete first scan stores no count at all")
    eq(pair(Knowledge(fresh, freshRow, ALCH).firstCraft), "unknown", "and its progress is unknown, not 0")
end)

phase("Phase 3: a level 1 crafter who never opened the window, and one who learned nothing", function()
    local addon, _, row = NewSession("Leatherworking", 165)
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, 2915).firstCraft), "unknown", "First Craft is unknown before the first scan")
    T.window(2915, { [1265657] = { learned = true, firstCraft = false }, [1265672] = { learned = true, firstCraft = false } })
    T.scan(addon)
    eq(pair(Knowledge(addon, row, 2915).firstCraft), "0/95", "journal terms are no first crafts")
    eq(row.recipes[2915].knownCount, 0, "journal terms are no known recipes")
end)

phase("Phase 4: gathering professions read hidden quests, without the window", function()
    local addon, _, row = NewSession("Herbalism", 182)
    C_TradeSkillUI = nil
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, HERB).firstCraft), "0/35", "nothing gathered yet")
    T.quests[87729], T.quests[97229] = true, true
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, HERB).firstCraft), "2/35", "two first gathers")
    T.quests = {}
    addon:FlushProfessionOnLogout()
    eq(pair(Knowledge(addon, row, HERB).firstCraft), "2/35", "logout does not take them back")

    local skin, _, skinRow = NewSession("Skinning", 393)
    skin:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(skin, skinRow, SKIN).firstCraft), "0/0", "Skinning has no first crafts")
end)

-- Nodes per specialization tree by maximum rank, client tables 12.1.7.71586 (TraitNode, TraitNodeEntry).
local TREES = {
    [2906] = { max = 520, { [1] = 41, [21] = 4, [31] = 3 }, { [1] = 41, [21] = 4, [31] = 3 },
        { [1] = 22, [21] = 3, [31] = 1 }, { [1] = 22, [21] = 3, [31] = 1 } },
    [2907] = { max = 775, { [1] = 25, [26] = 3, [31] = 1 }, { [1] = 29, [21] = 4, [41] = 1 },
        { [1] = 82, [26] = 9, [31] = 4 }, { [1] = 49, [26] = 7, [31] = 1 } },
    [2910] = { max = 570, { [1] = 54, [31] = 6, [11] = 2, [26] = 1 }, { [1] = 38, [36] = 4, [26] = 1 },
        { [1] = 22, [21] = 3, [31] = 1 }, { [1] = 21, [31] = 3 } },
}
phase("Phase 5: knowledge maximum and tab ranks", function()
    local _, ns = NewSession("Blacksmithing", 164)
    for sl, trees in pairs(TREES) do
        local nodes, maxRanks = {}, {}
        for t = 1, #trees do
            nodes[t] = {}
            for ranks, count in pairs(trees[t]) do
                for _ = 1, count do
                    local id = #maxRanks + 1
                    maxRanks[id] = ranks
                    nodes[t][#nodes[t] + 1] = id
                end
            end
        end
        C_ProfSpecs = {
            GetConfigIDForSkillLine = function() return 1 end,
            GetSpecTabIDsForSkillLine = function() return { 1, 2, 3, 4 } end,
            GetTabInfo = function(tab) return { name = "Tab " .. tab, rootNodeID = tab } end,
            GetStateForTab = function() return 1 end,
            GetSpendCurrencyForPath = function() return 7 end,
        }
        C_Traits = {
            GetTreeNodes = function(tree) return nodes[tree] end,
            GetNodeInfo = function(_, id) return { maxRanks = maxRanks[id], currentRank = maxRanks[id] } end,
            GetTreeCurrencyInfo = function()
                return { { traitCurrencyID = 7, quantity = 0, spent = trees.max, maxQuantity = 0 } }
            end,
        }
        local result = ns.ProfessionServiceShared.CollectKnowledgeForSkillLine(sl, "x")
        eq(result.maxPoints, trees.max, "maximum of " .. sl .. " is what the tree can take")
        local spent = 0
        for _, tab in ipairs(result.specTabs) do spent = spent + tab.spentRanks end
        eq(spent, trees.max, "a fully bought tree of " .. sl .. " has as many ranks as points spent")
        if sl == BLACK then
            eq(result.specTabs[1].totalRanks, 105, "first Blacksmithing tab holds 105 points")
        end
    end
end)

phase("Phase 6: source lists", function()
    local addon, ns = NewSession("Engineering", 202)
    local sources = ns.ProfessionServiceShared.MIDNIGHT_WEEKLY_SOURCES
    local books = { [2906] = 96459, [2907] = 96511, [2909] = 96512, [2910] = 96513, [2912] = 96514, [2913] = 96515,
        [2914] = 96516, [2915] = 96517, [2916] = 96518, [2917] = 96519, [2918] = 96520 }
    local function Has(list, id)
        for i = 1, #list do if list[i] == id then return true end end
        return false
    end
    for sl, id in pairs(books) do eq(Has(sources[sl].uniques, id), true, "Coiled Isle book of " .. sl) end
    eq(#sources[2910].uniques, 10, "Engineering has 10 one-time sources")
    for sl, id in pairs({ [2909] = 93697, [2912] = 93701, [2916] = 93707, [2917] = 93713 }) do
        eq(Has(sources[sl].weeklyQuest, id), true, "weekly quest variant of " .. sl)
    end
    local herb, _, row = NewSession("Herbalism", 182)
    T.quests[93701] = true
    herb:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(herb, row, HERB).weeklyQuest), "1/1", "Brittle and Brilliant counts as this week's quest")
    if ns.ProfessionMidnightData then
        local missing = 0
        for _, source in pairs(sources) do
            for _, key in ipairs({ "uniques", "treatise", "weeklyQuest", "treasure", "gathering" }) do
                for _, id in ipairs(source[key] or {}) do
                    if not (ns.ProfessionMidnightData.sourceItem[id] and ns.ProfessionMidnightData.sourcePoints[id]) then
                        missing = missing + 1
                    end
                end
            end
        end
        eq(missing, 0, "every listed quest has its item and points")
    end
    eq(type(addon.GetProfessionKnowledgeSources), "function", "source reader exists")
end)

phase("Phase 7: done means turned in, and a wrong done does not stay", function()
    local addon, _, row = NewSession("Alchemy", 171)
    T.readyToTurnIn = 93690
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).weeklyQuest), "0/1", "objectives done but not turned in is still open")
    T.readyToTurnIn = nil

    -- An old version stored 1/1 for that quest; it was abandoned since.
    Knowledge(addon, row, ALCH).weeklyQuest = { current = 1, total = 1 }
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    T.stub.Advance(15)
    eq(pair(Knowledge(addon, row, ALCH).weeklyQuest), "0/1", "a stored done is corrected by a repeated reading, without an event")

    -- Online over the weekly reset: the first pass still sees last week's flag.
    addon, _, row = NewSession("Alchemy", 171)
    for _, q in ipairs({ 89115, 89117, 95127 }) do T.quests[q] = true end
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    T.now = T.now + T.WEEK
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "late flag of last week is read as done")
    T.quests[95127] = nil
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "0/1", "and corrected as soon as the client clears it")
    eq(pair(Knowledge(addon, row, ALCH).uniques), "2/10", "one-time sources stay")
end)

phase("Phase 8: the same with every one-time source collected", function()
    local addon, ns, row = NewSession("Alchemy", 171)
    for _, q in ipairs(ns.ProfessionServiceShared.MIDNIGHT_WEEKLY_SOURCES[ALCH].uniques) do T.quests[q] = true end
    T.quests[95127] = true
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    T.quests[95127] = nil
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "0/1", "full uniques prove the client has its quest data")
    T.quests[95127] = true
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    T.quests = {}
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "no completed quest at all is a client without data")
end)

phase("Phase 8b: no one-time source collected, so an empty answer proves nothing by itself", function()
    local addon, _, row = NewSession("Alchemy", 171)
    local function Refresh() addon:RefreshCurrentCharacterKnowledgeProgress(true) end
    T.quests[95127] = true
    Refresh()
    local readAt = Knowledge(addon, row, ALCH).readAt
    T.now = T.now + 60
    T.quests = {} -- client without quest data
    Refresh()
    T.stub.Advance(3)
    Refresh()
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "empty answers within a few seconds do not lower it")
    eq(Knowledge(addon, row, ALCH).doneQuests[95127], true, "nor the stored answer of the quest")
    eq(Knowledge(addon, row, ALCH).readAt, readAt, "and are no reading")
    T.quests[95127] = true -- quest data arrived
    T.stub.Advance(15)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "still done once the data is there")
    T.quests = {}
    Refresh()
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "the wait starts again after a good answer")
    T.stub.Advance(15)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "0/1", "the same answer later is accepted: a late weekly flag")
    eq(Knowledge(addon, row, ALCH).doneQuests[95127], false, "and stored for the quest")
end)

phase("Phase 9: logout with an open window reads nothing back to 0", function()
    local addon, _, row = NewSession("Alchemy", 171)
    for _, q in ipairs({ 89115, 95127 }) do T.quests[q] = true end
    T.window(ALCH, { [1230856] = { learned = true, firstCraft = false }, [1230887] = { learned = true, firstCraft = false } })
    T.scan(addon)
    T.stub.Advance(5)
    local readAt = Knowledge(addon, row, ALCH).readAt
    T.now = T.now + 60
    addon:OnTradeSkillListUpdate() -- a scan is owed, so the logout flush runs the collectors
    T.quests = {}
    T.window(ALCH, { [1230856] = { learned = true, firstCraft = true }, [1230887] = { learned = true, firstCraft = true } })
    addon:FlushProfessionOnLogout()
    local wk = Knowledge(addon, row, ALCH)
    eq(pair(wk.treatise), "1/1", "treatise survives the collectors run at logout")
    eq(pair(wk.uniques), "1/10", "uniques survive it")
    eq(pair(wk.firstCraft), "2/37", "first crafts survive it")
    eq(wk.readAt, readAt, "and the reading keeps its own time")
end)

phase("Phase 10: unread is unknown", function()
    local addon, _, row = NewSession("Alchemy", 171)
    T.quests[95127] = "unreadable"
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "unknown", "a failed first read is not 0/1")
    T.quests[95127] = true
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    T.quests[95127] = "unreadable"
    addon:RefreshCurrentCharacterKnowledgeProgress(true)
    eq(pair(Knowledge(addon, row, ALCH).treatise), "1/1", "a later failed read keeps what was read")
end)

T.finish("Profession progress collectors suite")
