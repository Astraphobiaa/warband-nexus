#!/usr/bin/env lua
--[[
    Behaviour test of the Professions tab cells, column sort, hover details and header sentences, and
    that the profession info window shows the same numbers.

    Rules: only the Midnight line counts, "--" means unknown or not applicable, a real 0 is "0", an
    outdated Catch Up is dimmed, unknown values sort last in both directions, Recharge sorts by the pool
    that caps first, and every column explains itself on hover.

    Loads the shipped services and UI files over inert widgets; WN_ROOT points it at another checkout.
]]
local T = dofile(".github/scripts/profession_test_env.lua")
local eq, phase = T.eq, T.phase
local ROOT = os.getenv("WN_ROOT") or "."
local ALCH, TAILOR, HERB, SKIN = 2906, 2918, 2912, 2917
local OLD_ALCH = 2871
local MOXIE_ALCH = 3256
local DIM, GREEN = "|cff777777", "|cff4ce54c"

-- WIDGETS

local auto
auto = setmetatable({}, {
    __index = function() return auto end, __newindex = function() end, __call = function() return auto end,
    __concat = function() return "" end, __len = function() return 0 end,
    __add = function() return 0 end, __sub = function() return 0 end, __mul = function() return 0 end,
    __div = function() return 0 end, __unm = function() return 0 end,
    __lt = function() return false end, __le = function() return false end,
})

local texts = {} -- font strings in creation order (info window)
local Frame = {}
Frame.__index = function(_, key)
    local own = rawget(Frame, key)
    if own then return own end
    if type(key) == "string" and key:match("^%u") and not key:match("^[A-Z_]+$") then return function() end end
end
local function New(parent) return setmetatable({ _shown = true, _scripts = {}, _parent = parent }, Frame) end
function Frame:Show() self._shown = true end
function Frame:Hide() self._shown = false end
function Frame:SetShown(v) self._shown = v and true or false end
function Frame:IsShown() return self._shown end
function Frame:IsVisible() return self._shown end
function Frame:GetParent() return self._parent end
function Frame:SetParent(p) self._parent = p end
function Frame:SetScript(k, fn) self._scripts[k] = fn; self._sets = (self._sets or 0) + 1 end
function Frame:GetScript(k) return self._scripts[k] end
function Frame:HasScript() return true end
function Frame:SetText(t) self._text = t; self._order = #texts + 1; texts[#texts + 1] = self end
function Frame:GetText() return self._text end
function Frame:GetStringWidth() return 40 end
function Frame:GetStringHeight() return 12 end
function Frame:GetHeight() return 64 end
function Frame:GetWidth() return 800 end
function Frame:GetFrameLevel() return 1 end
function Frame:SetAlpha(a) self._alpha = a end
function Frame:CreateTexture() return New(self) end
function Frame:CreateFontString() return New(self) end

local function Plain(s) return s and (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) or nil end

-- LOADING

local tooltip, itemNames, itemCallbacks
local handlers -- [message] = functions the loaded UI files registered

local function Wipe(t) for k in pairs(t) do t[k] = nil end return t end

local function LoadUI(ns, withWindow)
    local env = setmetatable({
        format = string.format, wipe = Wipe, table = setmetatable({ wipe = Wipe }, { __index = table }),
        min = math.min, max = math.max, floor = math.floor, issecretvalue = function() return false end,
        CreateFrame = function(_, _, parent) return New(parent) end, UIParent = New(),
        UISpecialFrames = {}, InCombatLockdown = function() return false end,
        C_Item = { GetItemNameByID = function(id) return itemNames[id] end, GetItemIconByID = function() return nil end },
        Item = { CreateFromItemID = function(_, id)
            return { ContinueOnItemLoad = function(_, fn) itemCallbacks[id] = fn end }
        end },
    }, { __index = function(_, k)
        local v = rawget(_G, k)
        if v == nil and k ~= "C_CVar" then return auto end
        return v
    end })
    env._G = env
    local own = {
        ColumnOrder = false,
        UI_GetCharKey = function(char) return char._key end,
        UI_GetTextRoleHex = function(role) return role == "Dim" and DIM or "|cffeeeeee" end,
        UI_GetTextRoleRGB = function(role) if role == "Dim" then return 0.47, 0.47, 0.47 end return 0.93, 0.93, 0.93 end,
        UI_GetSemanticGreenColor = function() return 0, 1, 0 end,
        UI_GetSemanticGoldColor = function() return 1, 0.8, 0 end,
        UI_GetSemanticRedColor = function() return 1, 0, 0 end,
        UI_GetTooltipDescColor = function() return 0.7, 0.7, 0.7 end,
        UI_COLORS = setmetatable({ textBright = { 1, 1, 1 }, textDim = { 0.47, 0.47, 0.47 }, gold = { 1, 0.8, 0 }, green = { 0.3, 0.9, 0.3 },
            accent = { 0.5, 0.4, 0.9 }, accentDark = { 0.2, 0.2, 0.4 }, bg = { 0, 0, 0 }, border = { 0, 0, 0 } },
            { __index = function() return { 0.5, 0.5, 0.5, 1 } end }),
        UI_IsLightMode = function() return false end,
        UI_TableKit = setmetatable({ ResolveWidths = function(cols, _, widths, offsets, x, gap)
            for i = 1, #cols do widths[i], offsets[i], x = cols[i].width, x, x + cols[i].width + gap end
        end }, { __index = function() return auto end }),
        UI_ResolveSurfaceTierColor = function() return { 0.1, 0.1, 0.1, 1 } end,
        UI_ShouldUseBlizzardChrome = function() return false end,
        UI_SetIcon = function() end,
        UI_ShowTooltip = function(owner, data) tooltip = { owner = owner, data = data } end,
        UI_HideTooltip = function() tooltip = nil end,
        UI_CreateButton = function(parent) return New(parent) end,
        UI_CreateIcon = function(parent) local f = New(parent); f.texture = New(f); return f end,
        FontManager = { CreateFontString = function(_, parent) return New(parent) end,
            CreateBarOverlayFontString = function(_, parent) return New(parent) end, ApplyReadableEdge = function() end, GetFontSize = function() return 12 end,
            GetFontRole = function(_, role) return role end },
        UI = { Factory = setmetatable({
            CreateButton = function(_, parent) return New(parent) end,
            CreateContainer = function(_, parent) return New(parent) end,
            CreateScrollFrame = function(_, parent)
                local scroll = New(parent)
                scroll.SetScrollChild = function(self, child) self._child = child end
                return scroll
            end,
            CreateBareScrollBarColumn = function(_, parent) return New(parent) end,
        }, { __index = function() return function() end end }) },
    }
    local view = setmetatable(own, { __index = function(_, k)
        local v = ns[k]
        if v == nil and type(k) == "string" and k:match("^UI_") then return auto end
        return v
    end })
    local function Load(rel)
        local fh = io.open(ROOT .. "/" .. rel, "rb")
        if not fh then return end
        local src = fh:read("*a"):gsub("^\239\187\191", "")
        fh:close()
        local chunk = assert(loadstring(src, "@" .. rel))
        setfenv(chunk, env)
        chunk("WarbandNexus", view)
    end
    if withWindow then Load("Modules/UI/ProfessionInfoWindow.lua") end
    Load("Modules/UI/ProfessionsUI.lua")
    Load("Modules/UI/ProfessionsUI_Readers.lua")
    Load("Modules/UI/ProfessionsUI_Tooltips.lua")
    for _, fn in pairs(view.ProfessionsUI) do
        for i = 1, type(fn) == "function" and 60 or 0 do
            local name, value = debug.getupvalue(fn, i)
            if not name then break end
            if name == "PUI" then return value, view.ProfessionsUI, view end
        end
    end
    error("PUI not reachable")
end

local currency
local PARENT = { Alchemy = 171, Tailoring = 197, Herbalism = 182, Skinning = 393 }
local CHILD = { Alchemy = ALCH, Tailoring = TAILOR, Herbalism = HERB, Skinning = SKIN }

--- A stored character with the Midnight line of each profession.
local function Char(key, professions, fields)
    local char = { _key = key, name = key, professions = {}, professionExpansions = {} }
    for i, name in ipairs(professions) do
        char.professions[i] = { name = name, skillLine = PARENT[name], icon = 100 + i, skill = 50, maxSkill = 100 }
        char.professionExpansions[name] = { { name = "Midnight " .. name, skillLineID = CHILD[name], skillLevel = 50, maxSkillLevel = 100 } }
    end
    for k, v in pairs(fields or {}) do char[k] = v end
    return char
end

local function Session(characters, withWindow, isForever)
    tooltip, itemNames, itemCallbacks, currency = nil, {}, {}, {}
    local addon, ns = T.session(characters)
    handlers = {}
    addon.RegisterMessage = function(_, message, fn)
        handlers[message] = handlers[message] or {}
        table.insert(handlers[message], fn)
    end
    ns.db = addon.db
    ns.Utilities.SafeLower = function(_, s) return type(s) == "string" and s:lower() or "" end
    ns.Constants.IS_FOREVER_BUILD = isForever or false
    addon.db.profile.professionVisibleColumns = { cooldowns = true }
    addon.GetCurrencyData = function(_, id, key) return currency[key] and currency[key][id] end
    local PUI, ProfUI, view = LoadUI(ns, withWindow)
    return addon, PUI, ProfUI, view
end

local function Paint(addon, char, row)
    row = row or New()
    addon:DrawProfessionLine(row, char, char.professions[1], 1, 14, false)
    addon:DrawProfessionLine(row, char, char.professions[2], 2, -14, false)
    return row
end

local function Weekly(slID, values)
    values.lastUpdate = values.lastUpdate or T.now
    return { bySkillLine = { [slID] = { weeklyKnowledge = values } } }
end

local function Hover(cell)
    tooltip = nil
    local fn = cell and cell._shown and cell:GetScript("OnEnter")
    if fn then fn(cell) end
    return tooltip and tooltip.data
end

--- "left=right" of all lines.
local function Lines(data)
    local out = {}
    for _, line in ipairs(data and data.lines or {}) do
        out[#out + 1] = line.type or line.text or (tostring(line.left) .. "=" .. tostring(line.right))
    end
    return table.concat(out, "\n")
end
local function Has(data, text) return Lines(data):find(text, 1, true) ~= nil end

-- CELLS

phase("Phase 1: only the Midnight line is shown", function()
    local old = { current = 700, max = 1000, lastUpdate = T.now, skillLineID = OLD_ALCH, professionName = "Alchemy" }
    local char = Char("A", { "Alchemy" }, {
        concentration = { [OLD_ALCH] = old, Alchemy = old },
        knowledgeData = { Alchemy = { spentPoints = 90, unspentPoints = 7, maxPoints = 100, skillLineID = OLD_ALCH } },
    })
    local addon, PUI = Session({ A = char })
    local row = Paint(addon, char)
    eq(Plain(row.l1Recharge._text), "--", "no Midnight pool: Recharge is unknown")
    eq(Plain(row.l1ConcBar.valueText._text), "--", "and so is the bar")
    eq(Plain(row.l1Know._text), "--", "old knowledge is not shown")
    eq(Has(Hover(row.l1Icon), "Midnight Alchemy=50 / 100"), true, "icon tooltip: skill")
    eq(Has(Hover(row.l1Icon), "700"), false, "icon tooltip: no old concentration")
    eq(Has(Hover(row.l1Icon), "Unspent"), false, "icon tooltip: no old unspent points")
    eq(PUI.GetCharSortValue(char, "conc"), nil, "sort: unknown")
    char.concentration.Alchemy = { current = 1000, max = 1000, lastUpdate = T.now, skillLineID = ALCH }
    eq(PUI.GetCharSortValue(char, "conc"), 1, "a name row that says it is Midnight counts")
end)

phase("Phase 2: 0 is 0, unknown is --", function()
    local char = Char("A", { "Alchemy", "Skinning" }, {
        professionData = Weekly(ALCH, { firstCraft = { current = 0, total = 37 }, uniques = { current = 0, total = 10 },
            treatise = { current = 0, total = 1 }, weeklyQuest = { current = 0, total = 1 }, treasure = { current = 2, total = 2 } }),
        knowledgeData = { [ALCH] = { spentPoints = 0, unspentPoints = 0 } },
        recipes = { [ALCH] = { knownCount = 12, totalCount = 60 }, [SKIN] = {} },
    })
    local addon = Session({ A = char })
    currency.A = { [MOXIE_ALCH] = { quantity = 0, name = "Moxie" } }
    local row = Paint(addon, char)
    eq(Plain(row.l1Moxie._text), "0", "Moxie 0")
    eq(Plain(row.l2Moxie._text), "--", "Moxie never read")
    eq(Plain(row.l1Uniques._text), "0 / 10", "no unique done")
    eq(Plain(row.l1Treasure._text), "2 / 2", "treasures done")
    eq(Plain(row.l1Gathering._text), "--", "Alchemy has no gathering source")
    eq(row.l1Gathering._text:sub(1, 10), DIM, "not applicable is dimmed")
    eq(Plain(row.l1CatchUp._text), "--", "Catch Up never read")
    eq(Plain(row.l1Know._text), "0 / --", "0 points, maximum unknown")
    eq(Plain(row.l1Recipes._text), "12 / 60", "recipes")
    eq(Plain(row.l2Recipes._text), "--", "a recipe row without counts is unknown")
    eq(Plain(row.l2FirstCraft._text), "--", "Skinning has no first craft bonus")
    eq(Plain(row.l1Recharge._text), "--", "Recharge never read")
end)

phase("Phase 3: an outdated Catch Up is never green", function()
    local values = { catchUp = { current = 20, total = 20 }, lastUpdate = T.now - T.WEEK }
    local char = Char("A", { "Alchemy" }, { professionData = Weekly(ALCH, values) })
    local addon, PUI = Session({ A = char })
    local row = Paint(addon, char)
    eq(row.l1CatchUp._text, DIM .. "20 / 20|r", "stale 20 / 20 is dimmed")
    eq(PUI.GetCharSortValue(char, "catchUp"), nil, "and sorts as unknown")
    local tip = Hover(row.l1CatchUpHit)
    eq(Has(tip, "Read before the last weekly reset"), true, "the tooltip says why")
    eq(Has(tip, "Last Updated=7 days ago"), true, "and how old the reading is")
    values.lastUpdate = T.now
    Paint(addon, char, row)
    eq(row.l1CatchUp._text:sub(1, 10), GREEN, "a reading of this week may be green")
end)

phase("Phase 4: cooldowns with charges", function()
    local cooldowns = {
        [1] = { recipeName = "Daily", cooldownEnd = T.now + 7200, duration = 86400, lastUpdate = T.now },
        [2] = { recipeName = "Charged", cooldownEnd = T.now + 3600, duration = 57600, charges = 7, maxCharges = 10, lastUpdate = T.now },
    }
    local char = Char("A", { "Alchemy" }, { professionCooldowns = { [ALCH] = cooldowns } })
    local addon, PUI = Session({ A = char })
    local row = Paint(addon, char)
    eq(Plain(row.l1Cooldowns._text), "1 / 2", "a recipe with charges left is ready")
    eq(PUI.GetCharSortValue(char, "cooldowns"), 0.5, "sort counts the same")
    local tip = Hover(row.l1CdHit)
    eq(Has(tip, "Charged=7 / 10"), true, "tooltip shows the charges")
    eq(Has(tip, "Daily=2 Hours 0 Min"), true, "and the time left")
end)

-- SORT

phase("Phase 5: Recharge sorts by the pool that caps first, unknown last", function()
    local function Pool(current) return { current = current, max = 1000, lastUpdate = T.now } end
    local characters = {
        Full = Char("Full", { "Alchemy", "Tailoring" }, { concentration = { [ALCH] = Pool(1000), [TAILOR] = Pool(100) } }),
        Soon = Char("Soon", { "Alchemy", "Herbalism" }, { concentration = { [ALCH] = Pool(900) } }),
        Late = Char("Late", { "Alchemy", "Tailoring" }, { concentration = { [ALCH] = Pool(200), [TAILOR] = Pool(100) } }),
        None = Char("None", { "Alchemy" }),
        Gather = Char("Gather", { "Herbalism" }),
    }
    local addon, PUI = Session(characters)
    local function Order(col, dir, cached)
        addon.db.profile.professionSort = { col = col, dir = dir }
        PUI.GetColumnSortState = function() return { col = col, dir = dir } end
        local list = { characters.None, characters.Late, characters.Gather, characters.Soon, characters.Full }
        for _, char in ipairs(list) do
            char._wnProfSortKey = nil
            if cached then char._wnProfSortKey = PUI.GetCharSortValue(char, col) or false end
        end
        table.sort(list, PUI.GetColumnSortCharComparator())
        return list[1].name .. " " .. list[2].name .. " " .. list[3].name
    end
    eq(Order("recharge", "asc"), "Full Soon Late", "ascending: full first")
    eq(Order("recharge", "desc"), "Late Soon Full", "descending: unknown still last")
    eq(Order("recharge", "desc", true), "Late Soon Full", "same with precomputed keys")
    eq(PUI.GetCharSortValue(characters.Full, "recharge"), 0, "a full pool needs 0 seconds")
    eq(PUI.GetCharSortValue(characters.None, "recharge"), nil, "no pool: no value")
    eq(PUI.GetCharSortValue(characters.None, "moxie"), nil, "Moxie never read: no value")
    currency.None = { [MOXIE_ALCH] = { quantity = 0 } }
    eq(PUI.GetCharSortValue(characters.None, "moxie"), 0, "Moxie 0 is a value")
end)

-- HOVER

phase("Phase 6: every column has hover details", function()
    local char = Char("A", { "Alchemy" }, {
        professionData = Weekly(ALCH, { treatise = { current = 1, total = 1 }, weeklyQuest = { current = 0, total = 1 },
            treasure = { current = 1, total = 2 }, uniques = { current = 1, total = 10 }, firstCraft = { current = 5, total = 37 },
            catchUp = { current = 5, total = 20 }, doneQuests = { [95127] = true, [93690] = false, [93528] = true, [93529] = false,
                [89115] = true, [89117] = false } }),
        knowledgeData = { [ALCH] = { spentPoints = 40, unspentPoints = 3, maxPoints = 520, lastUpdate = T.now - 7200, specTabs = {
            { name = "Mastery", state = "1", spentRanks = 40, totalRanks = 166 }, { name = "Later", state = "0" },
            { name = "Next", state = "2" } } } },
        recipes = { [ALCH] = { knownCount = 12, totalCount = 60, firstCraftDoneCount = 5, firstCraftTotalCount = 37, lastScan = T.now - 60 } },
        concentration = { [ALCH] = { current = 500, max = 1000, lastUpdate = T.now } },
    })
    local addon, _, _, view = Session({ A = char })
    currency.A = { [MOXIE_ALCH] = { quantity = 250, name = "Alchemist's Moxie" } }
    local row = Paint(addon, char)

    local tip = Hover(row.l1KnowHit)
    eq(Has(tip, "Spent=40") and Has(tip, "Unspent Points=3") and Has(tip, "Maximum=520"), true, "Knowledge: spent, unspent, maximum")
    eq(Has(tip, "Mastery=40 / 166") and Has(tip, "Later=Locked") and Has(tip, "Next=Can be unlocked"), true, "Knowledge: every tab")
    eq(Has(tip, "Last Updated=2 hr ago"), true, "Knowledge: age")
    tip = Hover(row.l1FirstCraftHit)
    eq(Has(tip, "Done=5") and Has(tip, "Remaining=32") and Has(tip, "Maximum=37"), true, "First Craft: done, remaining, maximum")
    tip = Hover(row.l1RecipesHit)
    eq(Has(tip, "Known=12") and Has(tip, "Unlearned=48"), true, "Recipes: known, unlearned")
    tip = Hover(row.l1CatchUpHit)
    eq(Has(tip, "Earned=5") and Has(tip, "Available=15"), true, "Catch Up: earned, available")
    eq(Has(Hover(row.l1MoxieHit), "Alchemist's Moxie=250"), true, "Moxie")
    eq(Has(Hover(row.l1ConcHit), "Concentration=500 / 1000"), true, "Concentration")
    eq(Has(Hover(row.l1TreatiseHit), "Done=1 / 1"), true, "Treatise")
    eq(Has(Hover(row.l1WeeklyQuestHit), "Done=0 / 1"), true, "Weekly Quest")
    eq(Has(Hover(row.l1GatheringHit), "does not have this"), true, "Gathering: not applicable")

    -- Open sources first; names arrive later and repaint the hovered tooltip once.
    local info = addon:GetProfessionKnowledgeSources(char, ALCH)
    local open, done
    for _, group in ipairs(info.groups) do
        if group.key == "treasure" then
            for _, source in ipairs(group.sources) do
                if source.done then done = source else open = source end
            end
        end
    end
    tip = Hover(row.l1TreasureHit)
    local text = Lines(tip)
    local openAt = text:find("Item " .. open.itemID .. "=Open", 1, true)
    local doneAt = text:find("Item " .. done.itemID .. "=Done", 1, true)
    eq(openAt ~= nil and doneAt ~= nil and openAt < doneAt, true, "Treasure: open before done, readable names meanwhile")
    itemNames[open.itemID], itemNames[done.itemID] = "Lost Flask", "Old Vial"
    if itemCallbacks[open.itemID] then itemCallbacks[open.itemID]() end
    if itemCallbacks[done.itemID] then itemCallbacks[done.itemID]() end
    T.stub.Advance(0.1)
    eq(tooltip and Has(tooltip.data, "Lost Flask=Open") and Has(tooltip.data, "Old Vial=Done"), true, "loaded names refresh the tooltip")
    row.l1TreasureHit:GetScript("OnLeave")(row.l1TreasureHit)
    eq(tooltip, nil, "leaving hides it")
    if itemCallbacks[open.itemID] then itemCallbacks[open.itemID]() end
    T.stub.Advance(0.1)
    eq(tooltip, nil, "a late name does not bring it back")

    -- Uniques whose answers were never read are not called done.
    eq(Has(Hover(row.l1UniquesHit), "=--"), true, "Uniques: an unknown source is --")
    eq(view.ProfessionsUI.GetHeaderTip ~= nil, true, "header sentences exist")
end)

phase("Phase 7: a pooled row keeps its handlers and shows the new character", function()
    local a = Char("A", { "Alchemy" }, { recipes = { [ALCH] = { knownCount = 1, totalCount = 9 } } })
    local b = Char("B", { "Alchemy" }, { recipes = { [ALCH] = { knownCount = 8, totalCount = 9 } } })
    local addon = Session({ A = a, B = b })
    local row = Paint(addon, a)
    local cell = row.l1RecipesHit
    local sets, handler = cell._sets, cell:GetScript("OnEnter")
    Paint(addon, b, row)
    eq(cell:GetScript("OnEnter") == handler and cell._sets == sets, true, "no script is set again on redraw")
    eq(Has(Hover(cell), "Known=8"), true, "the tooltip follows the painted character")
    addon:DrawProfessionLine(row, b, nil, 1, 14, false)
    eq(cell._shown, false, "an empty slot has no hover cells")
    eq(Hover(row.l1Icon), nil, "and its icon no tooltip")
end)

phase("Phase 8: header sentences", function()
    local _, _, ProfUI = Session({})
    for _, key in ipairs({ "equipment", "skill", "conc", "recharge", "knowledge", "recipes", "firstCraft", "uniques", "treatise",
        "weeklyQuest", "treasure", "gathering", "catchUp", "moxie", "cooldowns", "cooking" }) do
        local tip = ProfUI.GetHeaderTip and ProfUI.GetHeaderTip(key)
        eq(type(tip) == "string" and #tip > 15, true, "header " .. key)
    end
end)

-- INFO WINDOW

phase("Phase 9: the info window shows the same numbers", function()
    local char = Char("A", { "Alchemy" }, {
        professionData = Weekly(ALCH, { catchUp = { current = 20, total = 20 }, uniques = { current = 3, total = 10 }, lastUpdate = T.now - T.WEEK }),
        knowledgeData = { [ALCH] = { spentPoints = 40, unspentPoints = 0, specTabs = { { name = "Mastery", state = "1" } } } },
        recipes = { [ALCH] = {} },
        professionCooldowns = { [ALCH] = { [2] = { recipeName = "Charged", cooldownEnd = T.now + 3600, duration = 57600,
            charges = 7, maxCharges = 10, lastUpdate = T.now } } },
    })
    local addon = Session({ A = char }, true)
    texts = {}
    addon:ShowProfessionInfo("A", "Alchemy", char.professions[1])
    local all = {}
    for _, fs in ipairs(texts) do all[#all + 1] = tostring(fs._text) end
    local raw = table.concat(all, "\n")
    local plain = Plain(raw)
    eq(plain:find("3 / 10", 1, true) ~= nil, true, "uniques")
    eq(raw:find("|cff77777720", 1, true) ~= nil, true, "stale Catch Up is dimmed")
    eq(plain:find("40 / --", 1, true) ~= nil, true, "unknown knowledge maximum")
    eq(plain:find("0/0", 1, true), nil, "unknown ranks are not 0/0")
    eq(plain:find("0 / 0", 1, true), nil, "unknown recipes are not 0 / 0")
    eq(plain:find("7 / 10", 1, true) ~= nil, true, "charges of the cooldown")
end)

-- WOW FOREVER

phase("Phase 10: Forever keeps one tooltip for the classic skill line", function()
    local char = Char("A", { "Alchemy" })
    char.professionExpansions.Alchemy = { { name = "Alchemy", skillLineID = 2485, skillLevel = 28, maxSkillLevel = 75 } }
    local addon = Session({ A = char }, false, true)
    local row = Paint(addon, char)
    for _, cell in ipairs({ "l1Icon", "l1SkillHit", "l1RecipesHit" }) do
        eq(Has(Hover(row[cell]), "=28 / 75"), true, "skill tooltip on " .. cell)
    end
    eq(row.l1KnowHit, nil, "no hover cell for a retail column")
end)

-- REPORTED FAULTS, 2026-12-25

local function Fire(message, ...)
    for _, fn in ipairs(handlers[message] or {}) do fn(message, ...) end
    T.stub.Advance(0.1)
end

local function OpenWindow(addon, char)
    addon:ShowProfessionInfo(char._key, "Alchemy", char.professions[1])
end

--- Paints everything again and returns what the window shows: "text\ntext...".
local function WindowText()
    local all = {}
    for i = 1, #texts do
        if texts[i]._shown and texts[i]._order == i then all[#all + 1] = Plain(tostring(texts[i]._text)) end
    end
    return table.concat(all, "\n")
end
local function Shows(text) return WindowText():find(text, 1, true) ~= nil end

phase("Phase 11: another expansion's skill is not the Midnight skill", function()
    local old = Char("Old", { "Alchemy" })
    old.professions[1].skill, old.professions[1].maxSkill = 100, 100
    old.professionExpansions.Alchemy = { { name = "Khaz Algar Alchemy", skillLineID = OLD_ALCH, skillLevel = 100, maxSkillLevel = 100 } }
    local base = Char("Base", { "Alchemy" })
    base.professions[1].skill, base.professions[1].maxSkill = 1, 175
    base.professionExpansions = {}
    local addon, PUI = Session({ Old = old, Base = base })
    for _, char in ipairs({ old, base }) do
        local row = Paint(addon, char)
        eq(Plain(row.l1Skill._text), "--", char.name .. ": skill cell")
        eq(PUI.GetCharSortValue(char, "skill"), nil, char.name .. ": sorts as unknown")
        eq(Has(Hover(row.l1SkillHit), "Midnight skill was not read"), true, char.name .. ": the tooltip says why")
    end
    eq(Has(Hover(Paint(addon, old).l1SkillHit), "Khaz Algar Alchemy=100 / 100"), true, "the old line keeps its own name")
    local new = Char("New", { "Alchemy" })
    addon.db.global.characters.New = new
    local row = Paint(addon, new)
    eq(Plain(row.l1Skill._text), "50 / 100", "a Midnight line is shown")
    eq(Has(Hover(row.l1SkillHit), "not read"), false, "without the note")
end)

phase("Phase 12: a catch-up maximum of 0 is unknown", function()
    local char = Char("A", { "Alchemy" }, { professionData = Weekly(ALCH, { catchUp = { current = 0, total = 0 } }) })
    local addon = Session({ A = char }, true)
    local row = Paint(addon, char)
    eq(Plain(row.l1CatchUp._text), "--", "cell")
    eq(row.l1CatchUp._text:sub(1, 10) == DIM, false, "not dimmed as 'does not have this'")
    local tip = Hover(row.l1CatchUpHit)
    eq(Has(tip, "does not have this"), false, "tooltip does not deny the source")
    eq(Has(tip, "Not read yet"), true, "tooltip: not read")
    texts = {}
    OpenWindow(addon, char)
    eq(Shows("Catch Up"), true, "the info window keeps the row")
end)

phase("Phase 13: Profession sorts by the whole name", function()
    T.stub.Advance(1)
    local characters = {}
    local addon, PUI = Session(characters)
    local list = {}
    for i, name in ipairs({ "Engineering", "Enchanting", "Engineering", "Enchanting" }) do
        list[i] = { _key = "C" .. i, name = "C" .. i, level = 90 - i, professions = { { name = name }, { name = "Mining" } } }
    end
    PUI.GetColumnSortState = function() return { col = "profName", dir = "asc" } end
    table.sort(list, PUI.GetColumnSortCharComparator())
    local names = {}
    for i = 1, #list do names[i] = list[i].professions[1].name:sub(1, 3) end
    eq(table.concat(names, " "), "Enc Enc Eng Eng", "grouped by name")
    eq(PUI.GetCharSortValue({ professions = {} }, "profName"), nil, "no profession: unknown, sorted last")
end)

--- An open Professions tab with one painted row per character; returns the rows by key.
local function OpenTab(addon, view, list)
    local rows, byKey, drawn = {}, {}, { count = 0 }
    for i, char in ipairs(list) do
        local row = Paint(addon, char)
        row._wnCharKey, row._wnProfPaintCtx = char._key, { sectionParent = New() }
        rows[i], byKey[char._key] = row, row
    end
    local scrollChild = New()
    scrollChild._wnProfNestedRows = rows
    local mainFrame = New()
    mainFrame.currentTab, mainFrame.scrollChild = "professions", scrollChild
    mainFrame.scroll = { GetScrollChild = function() return scrollChild end }
    addon.UI = { mainFrame = mainFrame }
    addon.UpdateTabCountBadges = function() end
    addon.DrawProfessionRow = function(self, _, char, _, _, _, _, row)
        drawn.count = drawn.count + 1
        Paint(self, char, row)
    end
    view.Utilities.GetCanonicalCharacterKey = function(_, key) return key end
    local chunk = assert(loadstring(assert(io.open(ROOT .. "/Modules/UI/UI_RefreshRouter.lua", "rb")):read("*a")))
    view.UI_RefreshRouter = {}
    chunk("WarbandNexus", view)
    view.UI_RefreshRouter.RegisterMainShellListeners({ addon = addon, frame = mainFrame, eventsSelf = {},
        constants = view.Constants, state = {}, schedulePopulate = function() end })
    return byKey, drawn, scrollChild
end

phase("Phase 14: an open tab follows Moxie, the minute tick and new equipment", function()
    local function Pool() return { [ALCH] = { current = 0, max = 1000, lastUpdate = T.now, cycleMs = 1000, perCycle = 1 } } end
    local me = Char(T.KEY, { "Alchemy" }, { concentration = Pool(),
        professionEquipment = { Alchemy = { tool = { itemID = 1, icon = 111, name = "Old" } } } })
    local alt = Char("Alt", { "Alchemy" }, { concentration = Pool() })
    local addon, _, ProfUI, view = Session({ [T.KEY] = me, Alt = alt })
    local E = view.Constants.EVENTS
    currency[T.KEY] = { [MOXIE_ALCH] = { quantity = 10 } }
    local rows, drawn = OpenTab(addon, view, { me, alt })

    currency[T.KEY][MOXIE_ALCH].quantity = 35
    Fire(E.CURRENCY_UPDATED, MOXIE_ALCH)
    eq(Plain(rows[T.KEY].l1Moxie._text), "35", "a Moxie change repaints the row")
    eq(drawn.count, 1, "once")
    Fire(E.CURRENCY_UPDATED, 3465)
    eq(drawn.count, 1, "another currency does not")

    local before, own = rows.Alt.l1Recharge._text, rows[T.KEY].l1Recharge._text
    T.now = T.now + 500
    addon:StartRechargeTimer()
    T.stub.Advance(61)
    eq(rows.Alt.l1Recharge._text ~= before, true, "the minute tick moves an offline character's recharge")
    eq(rows[T.KEY].l1Recharge._text ~= own, true, "and the own one")
    addon:StopRechargeTimer()
    T.now = T.now - 500

    -- The router's listener ran before the one that clears the caches.
    ProfUI.ResetEquipResolveCache() -- as DrawProfessionsTab does
    ProfUI.ResolveEquipment(T.KEY, "Alchemy")
    me.professionEquipment.Alchemy = { tool = { itemID = 1, icon = 222, name = "New" } }
    addon:TryRefreshProfessionsLoggedInRow(T.KEY)
    eq(Has(Hover(rows[T.KEY].l1Icon), "New"), true, "a row repaint reads the new equipment")
    me.professionEquipment.Alchemy = { tool = { itemID = 1, icon = 333, name = "Newer" } }
    ProfUI.InvalidateTradeSessionCaches()
    eq(ProfUI.ResolveEquipment(T.KEY, "Alchemy").tool.name, "Newer", "the data messages drop it too")
end)

phase("Phase 15: updates during the chunked first paint are painted afterwards", function()
    local char = Char(T.KEY, { "Alchemy" }, { recipes = { [ALCH] = { knownCount = 1, totalCount = 9 } } })
    local addon, _, ProfUI, view = Session({ [T.KEY] = char })
    local E = view.Constants.EVENTS
    local rows, drawn, scrollChild = OpenTab(addon, view, { char })
    scrollChild._wnProfChunkPending = true
    char.recipes[ALCH].knownCount = 8
    Fire(E.RECIPE_DATA_UPDATED, T.KEY)
    Fire(E.CONCENTRATION_UPDATED, T.KEY)
    eq(drawn.count, 0, "nothing while the rows are being built")
    scrollChild._wnProfChunkPending = nil
    ProfUI.FlushDeferredShellRefresh()
    eq(Plain(rows[T.KEY].l1Recipes._text), "8 / 9", "the row shows the new value afterwards")
    eq(drawn.count, 1, "one repaint")
end)

phase("Phase 16: an open info window follows every data message", function()
    local char = Char("A", { "Alchemy" }, {
        professionData = Weekly(ALCH, { treatise = { current = 1, total = 1 }, readAt = T.now }),
        recipes = { [ALCH] = { knownCount = 15, totalCount = 44, lastScan = T.now - 31 * 86400 } },
        knowledgeData = { [ALCH] = { spentPoints = 40, unspentPoints = 0, maxPoints = 520, specTabs = {
            { name = "Mastery", state = "1", spentRanks = 40, totalRanks = 166 }, { name = "Later", state = "0" },
            { name = "Next", state = "2" } } } },
    })
    char.professionData.lastUpdate = T.now
    char.professionData.bySkillLine[ALCH].weeklyKnowledge.readAt = T.now - 2 * 3600
    local addon, _, _, view = Session({ A = char }, true)
    local E = view.Constants.EVENTS
    texts = {}
    OpenWindow(addon, char)
    eq(Shows("Can be unlocked"), true, "an unlockable tab is not called locked")
    eq(Shows("Locked"), true, "a locked one is")
    eq(Shows("31 days ago") and Shows("2 hr ago"), true, "each section says how old its values are")
    eq(Shows("Just now"), false, "a touch of the character is no reading")

    for i, message in ipairs({ E.RECIPE_DATA_UPDATED, E.KNOWLEDGE_UPDATED, E.CONCENTRATION_UPDATED,
        E.PROFESSION_COOLDOWNS_UPDATED, E.PROFESSION_DATA_UPDATED, E.PROFESSION_EQUIPMENT_UPDATED }) do
        char.recipes[ALCH].knownCount = 15 + i
        texts = {}
        for _, fn in ipairs(handlers[message] or {}) do fn(message, "A") end
        eq(#texts, 0, message .. ": waits for the end of the burst")
        T.stub.Advance(0.1)
        eq(Shows((15 + i) .. " / 44"), true, message .. ": shows the new value")
    end
    texts = {}
    Fire(E.RECIPE_DATA_UPDATED, "B")
    eq(#texts, 0, "another character's data repaints nothing")

    T.now = T.now + T.WEEK
    Fire(E.WEEKLY_RESET_OCCURRED, { now = T.now })
    eq(Shows("0 / 1") and not Shows("1 / 1"), true, "the weekly reset clears an offline character's Treatise")
    T.now = T.now - T.WEEK
end)

phase("Phase 16b: First Craft says how old its recipe scan is", function()
    local char = Char("A", { "Alchemy" }, {
        professionData = Weekly(ALCH, { treatise = { current = 1, total = 1 }, readAt = T.now - 2 * 3600 }),
        recipes = { [ALCH] = { firstCraftDoneCount = 5, firstCraftTotalCount = 37, lastScan = T.now - 31 * 86400 } },
    })
    local addon = Session({ A = char }, true)
    texts = {}
    OpenWindow(addon, char)
    local all = WindowText()
    eq(all:find("First Craft\n5 / 37\nLast Updated\n31 days ago\nUniques", 1, true) ~= nil, true, "its own age, directly below it")
    eq(all:sub(-8), "2 hr ago", "the rest of the section was read at login")
end)

phase("Phase 17: weekly progress alone is data", function()
    local char = Char("A", { "Alchemy" }, { professionData = Weekly(ALCH, { uniques = { current = 3, total = 10 } }) })
    char.professionExpansions = {}
    local addon = Session({ A = char }, true)
    texts = {}
    OpenWindow(addon, char)
    eq(Shows("No profession data"), false, "no empty message")
    eq(Shows("3 / 10"), true, "the counters are shown")
    char.professionData = nil
    char.professionExpansions = {}
    texts = {}
    OpenWindow(addon, char)
    eq(Shows("No profession data"), true, "without any reading the message stays")
end)

phase("Phase 18: empty equipment slots are not 'never read'", function()
    local char = Char("A", { "Alchemy" }, { professionEquipment = { _scannedAt = { Alchemy = T.now } } })
    local never = Char("B", { "Alchemy" })
    local addon = Session({ A = char, B = never })
    eq(Has(Hover(Paint(addon, char).l1Icon), "=Nothing equipped"), true, "read and empty")
    eq(Has(Hover(Paint(addon, never).l1Icon), "=Not read yet"), true, "never read")
end)

phase("Phase 19: every locale names this season's catalyst currency", function()
    local old = { "Dawnlight", "Morgenlicht-", "黎明之光", "晨光魔流", "여명빛", "Рассветный манафлюкс",
        "Manaflux Albaluz", "Manaflux de l'Aube", "Manaflux dell'Alba", "Manafluxo Alvorecer" }
    for _, lang in ipairs({ "enUS", "deDE", "esES", "esMX", "frFR", "itIT", "koKR", "ptBR", "ruRU", "trTR", "zhCN", "zhTW" }) do
        local src = assert(io.open(ROOT .. "/Locales/" .. lang .. ".lua", "rb")):read("*a")
        local found
        for _, word in ipairs(old) do found = found or src:find(word, 1, true) and word or nil end
        eq(found, nil, lang)
        eq(src:find('L["CONFIG_VAULT_DISPLAY_MANAFLUX"]', 1, true) ~= nil, true, lang .. " has the label")
    end
end)

T.finish("Profession UI cells suite")
