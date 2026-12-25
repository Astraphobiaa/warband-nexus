--[[
    Warband Nexus - Profession readings: concentration and knowledge with the time they were read.

    The companion compares the time of a reading with the last play, which is the logout. So:
    - a time stands only for a successful reading; an unreadable value keeps the old value and time;
    - an event that may have changed a value makes the readings unsettled: the client can lag behind
      the event, so the value is read again SETTLE_SEC after it and nothing is stored in between;
    - at logout (and /reload) a reading of this session that nothing can have changed since gets the
      logout's time (same rule as PvPService_SessionReadings.lua). Everything else keeps its own.

    Logout reads no game API here (teardown reads are unreliable). Not confirmed at logout, because it
    cannot be proven: the weekly knowledge sources (a quest that is ready to turn in counts as done and
    can be abandoned; hidden quest flags have no event of their own).

    API (Blizzard_APIDocumentationGenerated, live 12.1.7.71586, 2026-12-23):
    - CurrencyInfo.rechargingCycleDurationMS / rechargingAmountPerCycle: the recharge of a currency.
    - CURRENCY_DISPLAY_UPDATE (currencyType, nilable), TRADE_SKILL_ITEM_CRAFTED_RESULT (data),
      TRAIT_TREE_CURRENCY_INFO_UPDATED (treeID): Blizzard's specialization page redraws the unspent
      knowledge on the last one; its spec tab ids are trait tree ids.

    Loaded right after ProfessionService.lua; publishes on ns.ProfessionServiceShared (PS).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local issecretvalue = issecretvalue
local PS = ns.ProfessionServiceShared

assert(PS and PS.EnsureSkillLineBucket, "ProfessionService_Readings.lua loaded before ProfessionService.lua - check the TOC")

local floor, min, max = math.floor, math.min, math.max

local SETTLE_SEC = 1

---Plain number from an API field; nil when it is missing or secret.
local function SafeNumber(v)
    if issecretvalue and issecretvalue(v) then return nil end
    if type(v) ~= "number" then return nil end
    return v
end
PS.SafeNumber = SafeNumber

---@return table|nil charData row of the logged-in character, nil when nothing may be recorded for it
---@return string|nil charKey
local function GetCollectableRow()
    if not ns.Utilities:IsModuleEnabled("professions") then return nil end
    if not PS.IsCurrentCharacterTracked() then return nil end
    local charKey = PS.ResolveTrackedCharactersTableKey()
    local chars = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters
    return charKey and chars and chars[charKey] or nil, charKey
end

---Which readings of one kind are known to be true, keyed by skill line.
---@param read function reads and stores this kind again
function PS.NewReadingWatch(read)
    local watch = { known = {} }
    local changes, settledAt, pending = 0, 0, false

    local function Schedule()
        if pending then return end
        pending = true
        local seen = changes
        C_Timer.After(SETTLE_SEC, function()
            pending = false
            settledAt = seen
            -- An event during the delay: this read would be too early for it.
            if seen ~= changes then Schedule() else read() end
        end)
    end

    ---The game may have changed the value: nothing known stays known, and it is read again.
    function watch.Changed()
        changes = changes + 1
        wipe(watch.known)
        Schedule()
    end

    ---False while a possible change waits for its read.
    function watch.IsSettled()
        return settledAt == changes
    end

    return watch
end

-- CONCENTRATION

-- Client tables of build 12.1.7.71586: 1 point per 345.6 s, 96 hours from empty to 1,000. Used only
-- for rows without the game's own rate (saved by an older version, or not given by the client).
local FALLBACK_CYCLE_SECONDS = 345.6

---@return number cycleSeconds
---@return number pointsPerCycle
---@return boolean fromGame
local function GetRechargeRate(entry)
    local cycleMs, perCycle = tonumber(entry.cycleMs), tonumber(entry.perCycle)
    if cycleMs and cycleMs > 0 and perCycle and perCycle > 0 then
        return cycleMs / 1000, perCycle, true
    end
    return FALLBACK_CYCLE_SECONDS, 1, false
end

---The one place that counts concentration on from its reading. Whole cycles only, never above the cap.
---@param entry table { current, max, lastUpdate, cycleMs?, perCycle? }
---@param cap number|nil cap to count to instead of entry.max
---@return number amount, number secondsToCap
function PS.ForecastConcentration(entry, cap)
    local current = tonumber(entry.current) or 0
    cap = cap or tonumber(entry.max) or 0
    local cycleSeconds, perCycle = GetRechargeRate(entry)
    local now = time()
    local elapsed = max(0, now - (tonumber(entry.lastUpdate) or now))
    -- The small term keeps an exact multiple (3456 / 345.6) from falling below its whole number.
    local amount = min(cap, current + floor(elapsed / cycleSeconds + 1e-6) * perCycle)
    return amount, max(0, cap - amount) / perCycle * cycleSeconds
end

---@return table|nil reading nil when the currency is unreadable, not loaded yet or has no cap
local function ReadConcentration(currencyID)
    local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, currencyID)
    if not ok or type(info) ~= "table" then return nil end
    local current, cap = SafeNumber(info.quantity), SafeNumber(info.maxQuantity)
    if not current or not cap or cap <= 0 then return nil end
    local cycleMs, perCycle = SafeNumber(info.rechargingCycleDurationMS), SafeNumber(info.rechargingAmountPerCycle)
    if not (cycleMs and cycleMs > 0 and perCycle and perCycle > 0) then cycleMs, perCycle = nil, nil end
    return { current = current, max = cap, cycleMs = cycleMs, perCycle = perCycle }
end

local concentrationWatch

---Store the live concentration of one row.
---@return boolean changed amount or cap differ from the stored ones
local function UpdateConcentrationRow(key, row)
    local settled = concentrationWatch.IsSettled()
    -- An unsettled read may be the amount before the change; the delayed read stores it.
    if not settled and row.lastUpdate then return false end
    local reading = ReadConcentration(row.currencyID)
    if not reading then return false end
    local changed = row.current ~= reading.current or row.max ~= reading.max
    row.current, row.max = reading.current, reading.max
    row.cycleMs, row.perCycle = reading.cycleMs, reading.perCycle
    if settled then
        row.lastUpdate = time()
        concentrationWatch.known[key] = true
    end
    return changed
end

---Store the live concentration of a skill line; creates its row when the currency is readable.
---@return boolean changed
function PS.StoreConcentration(charData, skillLineID, currencyID, professionName, expansionName)
    if not charData.concentration then charData.concentration = {} end
    local row = charData.concentration[skillLineID]
    local isNew = type(row) ~= "table" or row.currencyID ~= currencyID
    if isNew then row = { currencyID = currencyID, skillLineID = skillLineID } end
    local changed = UpdateConcentrationRow(skillLineID, row)
    if isNew then
        if not row.max then return false end
        charData.concentration[skillLineID] = row
    end
    row.professionName = professionName or row.professionName
    row.expansionName = expansionName or row.expansionName
    PS.EnsureSkillLineBucket(charData, skillLineID, professionName, expansionName)
    return changed
end

---Read every stored concentration row again. Needs no profession window.
---@return boolean changed
function PS.RefreshConcentrationRows(charData)
    local changed = false
    for key, row in pairs(charData.concentration or {}) do
        if type(row) == "table" and row.currencyID and row.currencyID > 0 then
            changed = UpdateConcentrationRow(key, row) or changed
        end
    end
    return changed
end

concentrationWatch = PS.NewReadingWatch(function()
    local charData, charKey = GetCollectableRow()
    if charData and PS.RefreshConcentrationRows(charData) then
        PS.NotifyCollectorUpdate("concentration", E.CONCENTRATION_UPDATED, charKey)
    end
end)

---CURRENCY_DISPLAY_UPDATE; an id that is missing, 0 or unreadable can be concentration.
local function OnCurrencyEvent(_, currencyID)
    currencyID = SafeNumber(currencyID) or 0
    if currencyID ~= 0 then
        local isConcentration = false
        local charData = GetCollectableRow()
        for _, row in pairs(charData and charData.concentration or {}) do
            if type(row) == "table" and row.currencyID == currencyID then isConcentration = true break end
        end
        if charData and not isConcentration then return end
    end
    concentrationWatch.Changed()
end

-- KNOWLEDGE

local knowledgeWatch = PS.NewReadingWatch(function()
    WarbandNexus:CollectKnowledgeOnLogin({ reason = "event" })
end)

---Store a result of CollectKnowledgeForSkillLine.
---@return boolean stored
function PS.StoreKnowledge(charData, skillLineID, professionName, expansionName, result)
    if not result or not charData then return false end
    if not charData.knowledgeData then charData.knowledgeData = {} end
    local settled = knowledgeWatch.IsSettled()
    if not settled then
        -- May be the points before the change; the delayed read stores and dates them.
        if charData.knowledgeData[skillLineID] then return false end
        result.lastUpdate = nil
    end
    result.professionName = professionName
    result.expansionName = expansionName
    charData.knowledgeData[skillLineID] = result
    local bucket = PS.EnsureSkillLineBucket(charData, skillLineID, professionName, expansionName)
    if bucket then
        bucket.knowledge = {
            hasUnspentPoints = result.hasUnspentPoints or false,
            unspentPoints = result.unspentPoints,
            spentPoints = result.spentPoints,
            maxPoints = result.maxPoints,
            currencyName = PS.SafeAPIString(result.currencyName) or "",
            currencyIcon = result.currencyIcon,
            specTabs = result.specTabs,
            lastUpdate = result.lastUpdate,
        }
    end
    if settled then knowledgeWatch.known[skillLineID] = true end
    return true
end

---TRAIT_NODE_CHANGED / TRAIT_CONFIG_UPDATED: points were spent or a tree changed.
function WarbandNexus:OnKnowledgeChanged()
    knowledgeWatch.Changed()
end

---TRAIT_TREE_CURRENCY_INFO_UPDATED also fires for talent trees; only a tree that is known to be none
---of this character's specialization tabs is ignored.
local function OnTraitCurrencyEvent(_, treeID)
    treeID = SafeNumber(treeID)
    local charData = GetCollectableRow()
    if not treeID or not charData then
        knowledgeWatch.Changed()
        return
    end
    for _, row in pairs(charData.knowledgeData or {}) do
        local tabs = type(row) == "table" and row.specTabs or nil
        for i = 1, tabs and #tabs or 0 do
            if tabs[i].tabID == treeID then
                knowledgeWatch.Changed()
                return
            end
        end
    end
end

-- DROPPED PROFESSIONS

local function LineOf(entry)
    return type(entry) == "table" and (entry.id or entry.skillLineID) or entry
end

---Names are localized: after a change of the client language a profession the character still has is
---stored under two names. Skill lines tell it apart from a dropped one.
---@param lines table [skillLineID] = true, stored under the name in question
---@return string|nil name the profession has now, nil when none of the character's professions owns a line
local function CurrentNameOfLines(charData, lines)
    local nameByLine = {}
    for _, prof in pairs(charData.professions or {}) do
        if type(prof) == "table" and prof.name then
            if type(prof.skillLine) == "number" then nameByLine[prof.skillLine] = prof.name end
            local listed = charData.discoveredSkillLines and charData.discoveredSkillLines[prof.name] or {}
            for i = 1, #listed do nameByLine[LineOf(listed[i])] = prof.name end
        end
    end
    for line in pairs(lines) do
        local name = nameByLine[line] or nameByLine[PS.MIDNIGHT_SKILLLINE_TO_PARENT[line]]
        if not name and C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID then
            -- Older expansions and secondary professions are not in the table.
            local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, line)
            local parent = ok and type(info) == "table" and SafeNumber(info.parentProfessionID)
            name = parent and nameByLine[parent]
        end
        if name then return name end
    end
end

---Move the rows of `oldName` to `newName`; readers find them by name.
local function RenameProfession(charData, oldName, newName, lines)
    for _, field in ipairs({ "concentration", "knowledgeData", "recipes" }) do
        for line in pairs(lines) do
            local row = charData[field] and charData[field][line]
            if type(row) == "table" then row.professionName = newName end
        end
    end
    for _, field in ipairs({ "professionExpansions", "discoveredSkillLines" }) do
        local store = charData[field]
        local old = store and store[oldName]
        if old then
            local new = store[newName] or {}
            local has = {}
            for i = 1, #new do has[LineOf(new[i])] = true end
            for i = 1, #old do
                if not has[LineOf(old[i])] then new[#new + 1] = old[i] end
            end
            store[newName], store[oldName] = new, nil
        end
    end
    local equipment = charData.professionEquipment
    if type(equipment) == "table" and equipment[oldName] then
        equipment[newName], equipment[oldName] = equipment[newName] or equipment[oldName], nil
    end
    local scannedAt = type(equipment) == "table" and equipment._scannedAt
    if scannedAt and scannedAt[oldName] then
        scannedAt[newName], scannedAt[oldName] = scannedAt[newName] or scannedAt[oldName], nil
    end
end

---Remove what a profession the character no longer has left behind. Rows are keyed by skill line, so the
---name alone does not find them. professionData[line].weeklyKnowledge stays: its one-time quests belong
---to the character and still count after relearning. charData.professions must be the current list. May
---add keys to professionExpansions, so never call it while iterating over that table.
---@param profName string as stored in the rows
function PS.PurgeDroppedProfession(charData, profName)
    local lines = {}
    local function CollectRows(store)
        for key, row in pairs(store or {}) do
            if type(key) == "number" and type(row) == "table" and row.professionName == profName then lines[key] = true end
        end
    end
    CollectRows(charData.concentration)
    CollectRows(charData.knowledgeData)
    CollectRows(charData.recipes)
    local pd = charData.professionData or {}
    for line in pairs(pd.byProfession and pd.byProfession[profName] or {}) do lines[line] = true end
    for _, sl in pairs(charData.discoveredSkillLines and charData.discoveredSkillLines[profName] or {}) do
        local id = LineOf(sl)
        if type(id) == "number" then lines[id] = true end
    end

    local currentName = CurrentNameOfLines(charData, lines)
    if currentName then
        RenameProfession(charData, profName, currentName, lines)
        return
    end

    local function Drop(store, key)
        if type(store) == "table" then store[key] = nil end
    end
    Drop(charData.professionExpansions, profName)
    Drop(charData.professionEquipment, profName)
    Drop(charData.professionEquipment and charData.professionEquipment._scannedAt, profName)
    Drop(charData.discoveredSkillLines, profName)
    Drop(charData.concentration, profName)
    Drop(charData.knowledgeData, profName)
    for line in pairs(lines) do
        Drop(charData.concentration, line)
        Drop(charData.knowledgeData, line)
        Drop(charData.recipes, line)
        Drop(charData.professionCooldowns, line)
        Drop(charData.cooldownRecipeIDs, line)
        PS.ForgetCooldownScan(line)
        local bucket = pd.bySkillLine and pd.bySkillLine[line]
        if bucket then bucket.knowledge, bucket.cooldowns, bucket.cooldownsReadAt = nil, nil, nil end
    end
end

-- LOGOUT

---FlushProfessionOnLogout, before the companion export: what is still true gets the logout's time.
function PS.ConfirmReadingsAtLogout(charData)
    local now = time()
    for key in pairs(concentrationWatch.known) do
        local row = charData.concentration and charData.concentration[key]
        if row and row.lastUpdate then
            local _, _, rateFromGame = GetRechargeRate(row)
            -- It recharged since the reading. The amount moves with the time, by the game's own rate;
            -- without that rate only a full pool is known to be unchanged.
            if rateFromGame or row.current >= row.max then
                row.current = PS.ForecastConcentration(row)
                row.lastUpdate = now
            end
        end
    end
    local buckets = charData.professionData and charData.professionData.bySkillLine or {}
    for key in pairs(knowledgeWatch.known) do
        local row = charData.knowledgeData and charData.knowledgeData[key]
        if row and row.lastUpdate then
            row.lastUpdate = now
            local bucket = buckets[key]
            if bucket and bucket.knowledge then bucket.knowledge.lastUpdate = now end
        end
    end
end

-- EVENTS

local ReadingEvents = {} -- AceEvent listener object

-- CurrencyCacheService owns the currency processing, but it drops events in the first seconds after
-- login. These listeners only note that a reading may be old and have it read again.
local EVENT_HANDLERS = {
    CURRENCY_DISPLAY_UPDATE = OnCurrencyEvent,
    TRADE_SKILL_ITEM_CRAFTED_RESULT = concentrationWatch.Changed,
    TRAIT_TREE_CURRENCY_INFO_UPDATED = OnTraitCurrencyEvent,
}
for event, handler in pairs(EVENT_HANDLERS) do
    pcall(WarbandNexus.RegisterEvent, ReadingEvents, event, handler) -- unknown on some clients
end

-- Trait events do not reach OnKnowledgeChanged while the module is off.
WarbandNexus.RegisterMessage(ReadingEvents, E.MODULE_TOGGLED, function(_, moduleName)
    if moduleName ~= "professions" then return end
    wipe(knowledgeWatch.known)
    wipe(concentrationWatch.known)
end)
