--[[
    Warband Nexus - Professions tab: hover details of the cells.

    Every column has one pooled hit frame per profession line. Its scripts are shared functions; they
    read the painted profession from the row field _wnTipCtx when the mouse is over the cell. The values
    come from ProfessionsUI_Readers.lua, the same ones the cells show.
]]
local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local ProfUI = ns.ProfessionsUI
local format, max = string.format, math.max
local issecretvalue = issecretvalue

local function L(key, fallback)
    local tbl = ns.L
    return (tbl and tbl[key]) or fallback
end

--- Gathering professions have no concentration at all.
local GATHERING_LINES = { [2912] = true, [2916] = true, [2917] = true }

-- TOOLTIP LINES (a nil colour is the tooltip's own label / value colour)

local function Rgb(getter, ...)
    if not getter then return nil end
    return { getter(...) }
end
local function Green() return Rgb(ns.UI_GetSemanticGreenColor) end
local function Gold() return Rgb(ns.UI_GetSemanticGoldColor) end
local function Dim() return Rgb(ns.UI_GetTextRoleRGB, "Dim") end

local function Add(lines, left, right, rightColor, leftColor)
    lines[#lines + 1] = { left = left, right = right, rightColor = rightColor, leftColor = leftColor }
end

local function AddNote(lines, text)
    lines[#lines + 1] = { text = text, color = Rgb(ns.UI_GetTooltipDescColor), wrap = true }
end

local function AddDivider(lines)
    if #lines > 0 then lines[#lines + 1] = { type = "divider" } end
end

local function AddAge(lines, timestamp)
    if type(timestamp) ~= "number" or timestamp <= 0 then return end
    AddDivider(lines)
    Add(lines, L("PROF_INFO_LAST_UPDATE", "Last Updated"), ProfUI.FormatAge(timestamp))
end

local function AddLoginHint(lines)
    AddNote(lines, L("PROF_TIP_LOGIN", "Not read yet. Log in on this character."))
end

local function AddWindowHint(lines)
    AddNote(lines, L("PROF_TIP_OPEN_WINDOW", "Not read yet. Open the profession window (K) on this character."))
end

local function AddNotApplicable(lines)
    AddNote(lines, L("PROF_TIP_NOT_APPLICABLE", "This profession does not have this."))
end

local function Pair(current, total)
    return format("%s / %s", current and tostring(current) or "--", total and tostring(total) or "--")
end

local function PairColor(current, total)
    if not current or not total or total <= 0 then return nil end
    if current >= total then return Green() end
    return current > 0 and Gold() or nil
end

-- ITEM NAMES

local hoveredCell      -- hit frame under the mouse
local pendingItems = {} -- [itemID] = true while the client loads it
local refreshQueued = false
local RenderCell

local function RefreshHoveredCell()
    refreshQueued = false
    if hoveredCell and hoveredCell:IsVisible() then RenderCell(hoveredCell) end
end

local function OnItemLoaded(itemID)
    pendingItems[itemID] = nil
    if refreshQueued then return end
    refreshQueued = true -- a book list loads ten items at once: one repaint is enough
    C_Timer.After(0, RefreshHoveredCell)
end

--- Name of a knowledge item; "Item 274500" until the client has loaded it.
local function ItemLabel(itemID)
    if not itemID then return nil end
    local okName, name = pcall(C_Item.GetItemNameByID, itemID)
    local okIcon, icon = pcall(C_Item.GetItemIconByID, itemID)
    if not okName or (issecretvalue and issecretvalue(name)) or name == "" then name = nil end
    if not okIcon or (issecretvalue and issecretvalue(icon)) then icon = nil end
    if not name and not pendingItems[itemID] and Item and Item.CreateFromItemID then
        pendingItems[itemID] = true
        local item = Item:CreateFromItemID(itemID)
        item:ContinueOnItemLoad(function() OnItemLoaded(itemID) end)
    end
    return (icon and format("|T%s:0|t ", tostring(icon)) or "")
        .. (name or format(L("ITEM_FALLBACK_FORMAT", "Item %s"), itemID))
end

-- KNOWLEDGE SOURCES

--- 0 open, 1 unknown, 2 done.
local function SourceRank(row)
    if row.done >= row.count then return 2 end
    return row.done + row.unknown >= row.count and row.unknown > 0 and 1 or 0
end

--- The same item can drop several times a week: one line "2 / 5" instead of five equal ones.
local function CollapseSources(sources)
    local rows, byItem = {}, {}
    for i = 1, #sources do
        local source = sources[i]
        local id = source.itemID or -i
        local row = byItem[id]
        if not row then
            row = { index = i, itemID = source.itemID, points = source.points, count = 0, done = 0, unknown = 0 }
            byItem[id] = row
            rows[#rows + 1] = row
        end
        row.count = row.count + 1
        if source.done then row.done = row.done + 1 elseif source.done == nil then row.unknown = row.unknown + 1 end
    end
    table.sort(rows, function(a, b)
        local ra, rb = SourceRank(a), SourceRank(b)
        if ra ~= rb then return ra < rb end
        return a.index < b.index
    end)
    return rows
end

local function AddSourceList(lines, group, label)
    local rows = CollapseSources(group.sources)
    local hasUnknown = false
    AddDivider(lines)
    for i = 1, #rows do
        local row = rows[i]
        local rank, text, color = SourceRank(row), nil, nil
        hasUnknown = hasUnknown or row.unknown > 0
        if row.count > 1 then
            text = Pair(row.unknown == 0 and row.done or nil, row.count)
        elseif rank == 2 then
            text = L("PROF_TIP_DONE", "Done")
        else
            text = rank == 0 and L("PROF_TIP_OPEN", "Open") or "--"
        end
        if rank == 2 then color = Green() elseif rank == 0 then color = Gold() end
        if row.points then text = format("%s  (+%d)", text, row.points) end
        Add(lines, ItemLabel(row.itemID) or label, text, color)
    end
    return hasUnknown
end

local function BuildSourceLines(lines, ctx, key, label)
    local info = WarbandNexus:GetProfessionKnowledgeSources(ctx.char, ctx.slID)
    local group
    for i = 1, info and #info.groups or 0 do
        if info.groups[i].key == key then group = info.groups[i] end
    end
    if not group then
        if info then AddNotApplicable(lines) else AddLoginHint(lines) end
        return
    end
    Add(lines, L("PROF_TIP_DONE", "Done"), Pair(group.current, group.total), PairColor(group.current, group.total))
    if group.pointsTotal then
        Add(lines, L("PROF_TIP_POINTS", "Knowledge points"), Pair(group.pointsDone, group.pointsTotal),
            PairColor(group.pointsDone, group.pointsTotal))
    end
    if AddSourceList(lines, group, label) or group.current == nil then AddLoginHint(lines) end
    AddAge(lines, info.readAt)
end

-- ONE BUILDER PER COLUMN: function(lines, ctx, key, label)

local BUILD = {}

function BUILD.skill(lines, ctx)
    local expansions = ctx.char.professionExpansions and ctx.char.professionExpansions[ctx.profName]
    local hasMidnight = false
    for i = 1, expansions and #expansions or 0 do
        local exp = expansions[i]
        local cap, current = exp.maxSkillLevel or 0, exp.skillLevel or 0
        hasMidnight = hasMidnight or ProfUI.IsMidnightSkillLineID(exp.skillLineID)
        Add(lines, exp.name or "?", cap > 0 and Pair(current, cap) or "--", PairColor(current, cap))
    end
    if #lines == 0 then
        local prof = ctx.prof -- the base skill: its expansion is not known, so the cell shows "--"
        local cap = prof.maxSkill or 0
        Add(lines, ctx.profName, cap > 0 and Pair(prof.skill, cap) or "--", Dim())
    end
    if not hasMidnight then
        AddNote(lines, L("PROF_TIP_SKILL_NO_MIDNIGHT", "The Midnight skill was not read yet. Log in on this character."))
    end
end

function BUILD.conc(lines, ctx)
    local row = ProfUI.GetConcentration(ctx.char, ctx.profName, ctx.slID)
    if not row then
        if GATHERING_LINES[ctx.slID] then AddNotApplicable(lines) else AddLoginHint(lines) end
        return
    end
    local amount = WarbandNexus:GetEstimatedConcentration(row)
    Add(lines, L("CONCENTRATION", "Concentration"), Pair(amount, row.max), PairColor(amount, row.max))
    Add(lines, L("RECHARGE", "Recharge"), WarbandNexus:GetConcentrationTimeToFullDetailed(row),
        amount >= row.max and Green() or Gold())
    AddAge(lines, row.lastUpdate)
end
BUILD.recharge = BUILD.conc

--- Enum.ProfessionsSpecTabState as the scan stores it: "0" Locked, "1" Unlocked, "2" Unlockable.
function ProfUI.SpecTabText(tab)
    if tab.state == "0" then return L("PROF_INFO_LOCKED", "Locked"), Dim() end
    if tab.state == "2" then return L("PROF_TIP_CAN_UNLOCK", "Can be unlocked"), Gold() end
    return Pair(tab.spentRanks, tab.totalRanks), PairColor(tab.spentRanks, tab.totalRanks)
end

function BUILD.knowledge(lines, ctx)
    local row = ProfUI.GetKnowledge(ctx.char, ctx.profName, ctx.slID)
    local current, cap = ProfUI.GetKnowledgePoints(row)
    if not current then
        AddLoginHint(lines)
        return
    end
    local unspent = row.unspentPoints
    Add(lines, L("PROF_TIP_SPENT", "Spent"), tostring(row.spentPoints or "--"))
    Add(lines, L("UNSPENT_POINTS", "Unspent Points"), tostring(unspent or "--"), (unspent or 0) > 0 and Gold() or nil)
    Add(lines, L("PROF_TIP_MAX", "Maximum"), tostring(cap or "--"))
    local tabs = row.specTabs
    if type(tabs) == "table" and #tabs > 0 then
        AddDivider(lines)
        for i = 1, #tabs do
            local text, color = ProfUI.SpecTabText(tabs[i])
            Add(lines, tabs[i].name ~= "" and tabs[i].name or "?", text, color)
        end
    end
    AddAge(lines, row.lastUpdate)
end

function BUILD.recipes(lines, ctx)
    local known, total = ProfUI.GetCounter(ctx.char, ctx.slID, "recipes")
    if not known then
        AddWindowHint(lines)
        return
    end
    Add(lines, L("PROF_INFO_KNOWN", "Known"), tostring(known), PairColor(known, total))
    Add(lines, L("PROF_INFO_UNLEARNED", "Unlearned"), tostring(max(0, total - known)))
    Add(lines, L("PROF_TIP_MAX", "Maximum"), tostring(total))
    AddAge(lines, ProfUI.GetRecipes(ctx.char, ctx.slID).lastScan)
end

function BUILD.firstCraft(lines, ctx)
    local done, total = ProfUI.GetCounter(ctx.char, ctx.slID, "firstCraft")
    local data = ns.ProfessionMidnightData
    local byQuest = data and data.firstCraftByQuestOnly[ctx.slID]
    if not done then
        if byQuest then AddLoginHint(lines) else AddWindowHint(lines) end
        return
    elseif total == 0 then
        AddNotApplicable(lines)
        return
    end
    Add(lines, L("PROF_TIP_DONE", "Done"), tostring(done), PairColor(done, total))
    Add(lines, L("PROF_TIP_REMAINING", "Remaining"), tostring(total - done))
    Add(lines, L("PROF_TIP_MAX", "Maximum"), tostring(total))
    AddAge(lines, ProfUI.GetFirstCraftReadTime(ctx.char, ctx.slID))
end

BUILD.uniques = BuildSourceLines
BUILD.treatise = BuildSourceLines
BUILD.weeklyQuest = BuildSourceLines
BUILD.treasure = BuildSourceLines
BUILD.gathering = BuildSourceLines

function BUILD.catchUp(lines, ctx)
    local earned, cap, stale = ProfUI.GetCounter(ctx.char, ctx.slID, "catchUp")
    if not earned then
        AddLoginHint(lines)
        return
    end
    Add(lines, L("LEGACY_TIER_EARNED", "Earned"), tostring(earned), stale and Dim() or nil)
    if not stale then
        Add(lines, L("PROF_TIP_AVAILABLE", "Available"), tostring(cap - earned), cap > earned and Gold() or nil)
    end
    Add(lines, L("PROF_TIP_MAX", "Maximum"), tostring(cap), stale and Dim() or nil)
    if stale then
        AddNote(lines, L("PROF_TIP_CATCH_UP_STALE",
            "Read before the last weekly reset. The maximum may be higher now; log in on this character to update it."))
    end
    local progress = ns.GetCharacterWeeklyKnowledge(ctx.char, ctx.slID)
    AddAge(lines, progress and progress.catchUp and (progress.catchUp.readAt or progress.lastUpdate))
end

function BUILD.moxie(lines, ctx)
    local data = ProfUI.GetMoxie(ctx.charKey, ctx.slID)
    if not data then
        AddLoginHint(lines)
        return
    end
    Add(lines, data.name or L("MOXIE", "Moxie"), tostring(data.quantity))
    if (tonumber(data.maxQuantity) or 0) > 0 then Add(lines, L("PROF_TIP_MAX", "Maximum"), tostring(data.maxQuantity)) end
end

function BUILD.cooldowns(lines, ctx)
    local rows = ctx.slID and ProfUI.GetLineRow(ctx.char.professionCooldowns, ctx.slID)
    local sorted, now = {}, time()
    for _, info in pairs(rows or {}) do sorted[#sorted + 1] = info end
    if #sorted == 0 then
        AddNote(lines, L("PROF_TIP_NO_COOLDOWNS",
            "No recipe with a cooldown was seen. Open the profession window (K) on this character to check again."))
        return
    end
    table.sort(sorted, function(a, b)
        if (a.cooldownEnd or 0) ~= (b.cooldownEnd or 0) then return (a.cooldownEnd or 0) < (b.cooldownEnd or 0) end
        return tostring(a.recipeName) < tostring(b.recipeName)
    end)
    for i = 1, #sorted do
        local info = sorted[i]
        local text, ready = ProfUI.FormatCooldown(info, now)
        local icon = info.recipeIcon and format("|T%s:0|t ", tostring(info.recipeIcon)) or ""
        Add(lines, icon .. (info.recipeName or "?"), text, ready and Green() or Gold())
    end
    AddAge(lines, ProfUI.GetCooldownReadTime(ctx.char, ctx.slID))
end

--- The profession icon: skill per expansion, open points, concentration and equipment in one place.
function BUILD.icon(lines, ctx)
    BUILD.skill(lines, ctx)
    local knowledge = ProfUI.GetKnowledge(ctx.char, ctx.profName, ctx.slID)
    if knowledge and (knowledge.unspentPoints or 0) > 0 then
        Add(lines, L("UNSPENT_POINTS", "Unspent Points"), tostring(knowledge.unspentPoints), Gold(), Gold())
    end
    local conc = ProfUI.GetConcentration(ctx.char, ctx.profName, ctx.slID)
    if conc then
        local amount = WarbandNexus:GetEstimatedConcentration(conc)
        Add(lines, L("CONCENTRATION", "Concentration"), Pair(amount, conc.max), PairColor(amount, conc.max))
        if amount < conc.max then
            Add(lines, L("RECHARGE", "Recharge"), WarbandNexus:GetConcentrationTimeToFullDetailed(conc), Gold())
        end
    end
    local equipment = ProfUI.ResolveEquipment(ctx.charKey, ctx.profName)
    if not equipment then
        Add(lines, L("EQUIPMENT", "Equipment"), ProfUI.GetEquipmentReadTime(ctx.char, ctx.profName)
            and L("PROF_TIP_NOTHING_EQUIPPED", "Nothing equipped")
            or L("PROF_TIP_LOGIN", "Not read yet. Log in on this character."), Dim())
        return
    end
    local service = ns.TooltipService
    for _, slot in ipairs({ "tool", "accessory1", "accessory2" }) do
        local item = equipment[slot]
        if item then
            local stats = service and service.GetItemTooltipSummaryLines
                and service:GetItemTooltipSummaryLines(item.itemLink, item.itemID, slot) or {}
            local slotName = slot == "tool" and L("TOOL", "Tool") or L("ACCESSORY", "Accessory")
            Add(lines, (item.icon and format("|T%s:0|t ", tostring(item.icon)) or "") .. (item.name or L("UNKNOWN", "Unknown")),
                stats[1] and stats[1].left or slotName, Dim())
        end
    end
end

-- COLUMNS: hit frame field suffix, label key, header sentence key

local COLUMNS = {
    { key = "skill", hit = "SkillHit", label = "SKILL", tip = "PROF_COLTIP_SKILL" },
    { key = "conc", hit = "ConcHit", label = "CONCENTRATION", tip = "PROF_COLTIP_CONCENTRATION" },
    { key = "recharge", hit = "RechargeHit", label = "RECHARGE", tip = "PROF_COLTIP_RECHARGE" },
    { key = "knowledge", hit = "KnowHit", label = "KNOWLEDGE", tip = "PROF_COLTIP_KNOWLEDGE" },
    { key = "recipes", hit = "RecipesHit", label = "RECIPES", tip = "PROF_COLTIP_RECIPES" },
    { key = "firstCraft", hit = "FirstCraftHit", label = "FIRST_CRAFT", tip = "PROF_COLTIP_FIRST_CRAFT" },
    { key = "uniques", hit = "UniquesHit", label = "UNIQUES", tip = "PROF_COLTIP_UNIQUES" },
    { key = "treatise", hit = "TreatiseHit", label = "TREATISE", tip = "PROF_COLTIP_TREATISE" },
    { key = "weeklyQuest", hit = "WeeklyQuestHit", label = "WEEKLY_QUEST_CAT", tip = "PROF_COLTIP_WEEKLY_QUEST" },
    { key = "treasure", hit = "TreasureHit", label = "SOURCE_TYPE_TREASURE", tip = "PROF_COLTIP_TREASURE" },
    { key = "gathering", hit = "GatheringHit", label = "GATHERING", tip = "PROF_COLTIP_GATHERING" },
    { key = "catchUp", hit = "CatchUpHit", label = "CATCH_UP", tip = "PROF_COLTIP_CATCH_UP" },
    { key = "moxie", hit = "MoxieHit", label = "MOXIE", tip = "PROF_COLTIP_MOXIE" },
    { key = "cooldowns", hit = "CdHit", label = "COOLDOWNS", tip = "PROF_COLTIP_COOLDOWNS" },
}
local LABEL_KEY = {}
local HEADER_TIP_KEY = {
    equipment = "PROF_COLTIP_EQUIPMENT",
    cooking = "PROF_COLTIP_SKILL", firstAid = "PROF_COLTIP_SKILL", fishing = "PROF_COLTIP_SKILL",
}
for i = 1, #COLUMNS do
    local col = COLUMNS[i]
    LABEL_KEY[col.key], HEADER_TIP_KEY[col.key] = col.label, col.tip
    -- Field names per profession line, so that a redraw builds no strings.
    col.fields = { "l1" .. col.hit, "l2" .. col.hit }
end

---@return string|nil one sentence that says what the column counts
function ProfUI.GetHeaderTip(key)
    local tipKey = HEADER_TIP_KEY[key]
    return tipKey and L(tipKey, nil)
end

-- HIT FRAMES

RenderCell = function(cell)
    local ctx = cell:GetParent()._wnTipCtx
    ctx = ctx and ctx[cell._wnTipLine]
    if not ctx or not ctx.prof or not ns.UI_ShowTooltip then return end
    if ProfUI.BuildForeverTip then -- Forever: one tooltip for the whole classic skill line
        ns.UI_ShowTooltip(cell, ProfUI.BuildForeverTip(ctx))
        return
    end
    local key, lines = cell._wnTipKey, {}
    local label = LABEL_KEY[key] and L(LABEL_KEY[key], key)
    BUILD[key](lines, ctx, key, label)
    ns.UI_ShowTooltip(cell, {
        type = "custom", icon = ctx.prof.icon or false, title = label or ctx.profName,
        description = label and ctx.profName or nil, lines = lines,
    })
end

function ProfUI.CellOnEnter(cell)
    hoveredCell = cell
    cell:GetParent():SetAlpha(0.9) -- the cell takes the mouse from the row: keep its hover look
    RenderCell(cell)
end

function ProfUI.CellOnLeave(cell)
    if hoveredCell == cell then hoveredCell = nil end
    cell:GetParent():SetAlpha(1)
    if ns.UI_HideTooltip then ns.UI_HideTooltip() end
end

--- Scripts are set once (the row pool clears those of the icon); the rest comes from _wnTipCtx.
function ProfUI.WireCell(cell, key, lineIndex)
    if cell:GetScript("OnEnter") == ProfUI.CellOnEnter then return end
    cell._wnTipKey, cell._wnTipLine = key, lineIndex
    cell:SetScript("OnEnter", ProfUI.CellOnEnter)
    cell:SetScript("OnLeave", ProfUI.CellOnLeave)
end

---What the cells of one profession line describe. prof nil: empty slot, no tooltips.
function ProfUI.SetLineContext(row, lineIndex, char, charKey, prof, slID)
    local all = row._wnTipCtx
    if not all then
        all = { {}, {} }
        row._wnTipCtx = all
    end
    local ctx = all[lineIndex]
    ctx.char, ctx.charKey, ctx.prof, ctx.profName, ctx.slID = char, charKey, prof, prof and prof.name, slID
end

---Show the hit frames of the visible columns, hide the rest.
---@param PUI table ProfessionsUI helpers (column geometry)
function ProfUI.LayoutLineCells(PUI, row, lineIndex, centerY, hasProfession)
    for i = 1, #COLUMNS do
        local col = COLUMNS[i]
        local field = col.fields[lineIndex]
        if hasProfession and PUI.IsColumnVisible(col.key) then
            ProfUI.WireCell(PUI.AcquireColumnHitFrame(row, field, col.key, centerY), col.key, lineIndex)
        elseif row[field] then
            row[field]:Hide()
        end
    end
end
