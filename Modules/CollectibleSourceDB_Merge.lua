--[[ Merging of drop rows from several sources into one drop array per NPC / object / container
     (CollectibleSourceDB satellite, loaded before it). ]]
local _, ns = ...

-- Gates and statistic ids belong to one source ROW. They are stamped on a clone of each drop: on the
-- shared per-NPC array one row's Mythic / Timewalking gate silenced the other rows' drops.
local GATE_FIELDS = { "statisticIds", "dropDifficulty", "difficultyIDs" }

local function UnionIDs(a, b)
    if not a or a == b then return b or a end
    if not b then return a end
    local out, seen = {}, {}
    for _, list in ipairs({ a, b }) do
        for i = 1, #list do
            if not seen[list[i]] then seen[list[i]] = true; out[#out + 1] = list[i] end
        end
    end
    return out
end

---The drop with its row's gates filled in. Returns the drop itself when there is nothing to add;
---otherwise a clone (drop tables are shared between sources and must not change).
local function StampDrop(drop, row)
    local clone
    for i = 1, #GATE_FIELDS do
        local field = GATE_FIELDS[i]
        if drop[field] == nil and row and row[field] ~= nil then
            if not clone then
                clone = {}
                for k, v in pairs(drop) do clone[k] = v end
            end
            clone[field] = row[field]
        end
    end
    return clone or drop
end

---Two rows list the same drop of one source: statistic ids add up, the wider (missing) gate wins,
---and a field only one of them knows is kept.
local function CombineDrops(a, b)
    if a == b then return a end
    local out = {}
    for k, v in pairs(b) do out[k] = v end
    for k, v in pairs(a) do out[k] = v end
    out.statisticIds = UnionIDs(a.statisticIds, b.statisticIds)
    if a.dropDifficulty ~= b.dropDifficulty then out.dropDifficulty = nil end
    out.difficultyIDs = a.difficultyIDs and b.difficultyIDs and UnionIDs(a.difficultyIDs, b.difficultyIDs) or nil
    return out
end

---@param target table drop array; gets no gate fields itself
---@param incoming table drop array
---@param row table|nil carrier of the row-level gates (the source row, or a legacy npc array)
local function MergeDropArray(target, incoming, row)
    if type(target) ~= "table" or type(incoming) ~= "table" then return end
    local indexByKey = {}
    for i = 1, #target do
        local d = target[i]
        if d and d.itemID then indexByKey[d.type .. "\0" .. tostring(d.itemID)] = i end
    end
    for i = 1, #incoming do
        local d = incoming[i]
        if d and d.itemID then
            local key = d.type .. "\0" .. tostring(d.itemID)
            local stamped = StampDrop(d, row)
            local at = indexByKey[key]
            if at then
                target[at] = CombineDrops(target[at], stamped)
            else
                target[#target + 1] = stamped
                indexByKey[key] = #target
            end
        end
    end
end

---One boss, several creature ids: give every alias the drops of the listed boss and a place in each list
---that names it, so the encounter, its localized names and the corpse all lead to the same rows.
---@param db table CollectibleSourceDB after its rows were merged
---@param aliases table [npcID] = listed npcID
local function ApplyBossAliases(db, aliases)
    if type(aliases) ~= "table" then return end
    for alias, npcID in pairs(aliases) do
        if db.npcs[npcID] then
            db.npcs[alias] = db.npcs[alias] or {}
            MergeDropArray(db.npcs[alias], db.npcs[npcID])
        end
    end
    local extended = {} -- a list can be shared by several names
    for _, map in ipairs({ db.encounters, db.encounterNames, db.npcNameIndex }) do
        for _, list in pairs(map) do
            if not extended[list] then
                extended[list] = true
                local listed = {}
                for i = 1, #list do listed[list[i]] = true end
                for alias, npcID in pairs(aliases) do
                    if listed[npcID] and not listed[alias] and db.npcs[alias] then list[#list + 1] = alias end
                end
            end
        end
    end
end

ns.CollectibleSourceMerge = { MergeDropArray = MergeDropArray, ApplyBossAliases = ApplyBossAliases }
