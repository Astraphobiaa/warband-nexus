--[[ Try Counter SavedVariables migrations (MigrationService satellite). ]]
local _, ns = ...
local MigrationService = ns.MigrationService
assert(MigrationService, "MigrationService_TryCounter.lua: load MigrationService.lua first")

-- A mount / pet count is stored under the mountID / speciesID, or under the itemID while the journal
-- could not resolve the item yet. `keys` lists every form a value may sit under.
local MOVED_COUNTS = {
    { from = "mount", keys = { 21219 }, to = "mount", key = 21323 },          -- Green Qiraji Resonating Crystal
    { from = "mount", keys = { 21220 }, to = "mount", key = 21324 },          -- Yellow Qiraji Resonating Crystal
    { from = "pet", keys = { 257178, 265030 }, to = "pet", key = 4983 },      -- Kai
    { from = "pet", keys = { 141349, 141348 }, to = "pet", key = 1937 },      -- quest-started pet
    { from = "mount", keys = { 180583, 182589 }, to = "mount", key = 1391 },  -- quest-started mounts
    { from = "mount", keys = { 187282, 186483 }, to = "mount", key = 1493 },
    { from = "mount", keys = { 187283, 186479 }, to = "mount", key = 803 },
    { from = "mount", keys = { 208216 }, to = "item", key = 208216 },         -- Quantum Courser: one of 16 mounts
    -- Eggs and shards with a single result now count toward that result.
    { from = "item", keys = { 86547 }, to = "mount", key = 517 },
    { from = "item", keys = { 184104 }, to = "mount", key = 1407 },
    { from = "item", keys = { 187181 }, to = "mount", key = 1449 },
    { from = "item", keys = { 160832 }, to = "pet", key = 2186 },
    { from = "item", keys = { 166525 }, to = "pet", key = 2563 },
}

-- Removed rows. 210976 / 235823 are boxes that were already counted under their mount. 138201 (mount 838)
-- and 140261 (pet 1926) stay listed, but they are Kosumoth's world quest reward and have no tries.
local DROPPED_COUNTS = {
    mount = { 210976, 235823, 256424, 2749, 138201, 838 },
    pet = { 140261, 1926 },
    toy = { 129149 },
}

-- Repeatable now: an old "obtained" latch would keep their counter frozen.
local UNLATCHED_ITEMS = { 86547, 94295, 153190, 160832, 166525, 184104, 184159, 187181, 208216 }

-- Life-Binder's Handmaiden: Normal kills were added to the Heroic-only drop. Only the snapshots go, the
-- count stays: real tries are in it.
local WRONG_SNAPSHOT_KEYS = { 444, 77069 }

-- Counts seeded from statistics of other kills. `keys`: itemID and mountID / speciesID, a value may sit
-- under any of them. `faction`: only the statistics of characters of the other faction were wrong.
local WRONG_SEEDS = {
    { bucket = "mount", itemID = 201790, keys = { 201790 }, questID = 72367 },   -- Raszageth's manuscript
    { bucket = "mount", itemID = 133543, keys = { 133543, 781 }, mountID = 781 }, -- Infinite Timereaver: ordinary dungeon kills
    { bucket = "pet", itemID = 142098, keys = { 142098, 1967 }, speciesID = 1967 }, -- Drudge Remains: kills of another raid difficulty
    { bucket = "mount", itemID = 43986, keys = { 43986, 253 }, mountID = 253 },   -- Black Drake: 25-player kills
    { bucket = "mount", itemID = 43954, keys = { 43954, 250 }, mountID = 250 },   -- Twilight Drake: 10-player kills
    { bucket = "pet", itemID = 94125, keys = { 94125, 1177 }, speciesID = 1177 }, -- Living Sandling: Council of Elders kills
    { bucket = "mount", itemID = 43959, keys = { 43959, 286 }, mountID = 286, faction = "Alliance" }, -- Black War Mammoth
    { bucket = "mount", itemID = 44083, keys = { 44083, 287 }, mountID = 287, faction = "Horde" },
}

-- trackDB keys carry the row's type and itemID, so the player's choices follow a corrected row.
local MOVED_TRACK_ITEMS = { [21219] = 21323, [21220] = 21324, [257178] = 265030 }
local MOVED_OVERRIDES = {
    ["mount:21219"] = "mount:21323", ["mount:21220"] = "mount:21324", ["pet:257178"] = "pet:265030",
    ["mount:208216"] = "item:208216",
}

local function CountsOf(tryCounts, collectibleType)
    local bucket = tryCounts[collectibleType]
    if type(bucket) ~= "table" then
        bucket = {}
        tryCounts[collectibleType] = bucket
    end
    return bucket
end

---Move by max, so neither the old nor an already present new value is lost.
local function MoveCount(fromBucket, fromKey, toBucket, toKey)
    local old = tonumber(fromBucket[fromKey])
    if not old then return end
    if old > (tonumber(toBucket[toKey]) or 0) then toBucket[toKey] = old end
    if fromBucket ~= toBucket or fromKey ~= toKey then fromBucket[fromKey] = nil end
end

---The quest flags of the character are there: an empty list also is what an unready client returns.
local function IsQuestLogReadable()
    local ok, ids = pcall(function() return C_QuestLog.GetAllCompletedQuestIDs() end)
    return ok and type(ids) == "table" and next(ids) ~= nil
end

local function IsQuestDone(questID)
    if not C_QuestLog then return false end
    for _, name in ipairs({ "IsQuestFlaggedCompleted", "IsQuestFlaggedCompletedOnAccount" }) do
        if C_QuestLog[name] then
            local ok, done = pcall(C_QuestLog[name], questID)
            if ok and not (issecretvalue and issecretvalue(done)) and done == true then return true end
        end
    end
    return false
end

local function ReadJournal(fn, id, position)
    if not fn then return nil end
    local ok, value = pcall(function() return (select(position, fn(id))) end)
    if not ok or (issecretvalue and issecretvalue(value)) then return nil end
    return value
end

---A mount journal that shows one collected mount has loaded its collection flags.
local function IsMountJournalReadable()
    local ok, ids = pcall(function() return C_MountJournal.GetMountIDs() end)
    if not ok or type(ids) ~= "table" then return false end
    for i = 1, #ids do
        if ReadJournal(C_MountJournal.GetMountInfoByID, ids[i], 11) == true then return true end
    end
    return false
end

---@return boolean|nil finished the player has the reward, so its counter is frozen and never seeded
---again; nil = the client cannot tell yet
local function IsHuntFinished(seed, obtained)
    if obtained[seed.itemID] == true then return true end
    if seed.questID then
        if IsQuestDone(seed.questID) then return true end
        if IsQuestLogReadable() then return false end
        return nil
    end
    if seed.mountID then
        if ReadJournal(C_MountJournal and C_MountJournal.GetMountInfoByID, seed.mountID, 11) == true then return true end
        if IsMountJournalReadable() then return false end
        return nil
    end
    if (tonumber(ReadJournal(C_PetJournal and C_PetJournal.GetNumCollectedInfo, seed.speciesID, 1)) or 0) > 0 then return true end
    -- numPets, numOwned
    local owned = ReadJournal(C_PetJournal and C_PetJournal.GetNumPets, nil, 2)
    if (tonumber(owned) or 0) > 0 then return false end
    return nil
end

---Did this character's statistics count toward the seed by mistake?
local function IsSnapshotWrong(g, seed, charKey)
    if not seed.faction then return true end
    local row = type(g.characters) == "table" and g.characters[charKey]
    local faction = type(row) == "table" and row.faction
    return (faction == "Alliance" or faction == "Horde") and faction ~= seed.faction
end

---Sum over the characters of what the statistics gave this seed.
---@return number seeded
---@return number wrong the part of it that the seed should not have got
local function SnapshotTotal(g, seed)
    local seeded, wrong = 0, 0
    for charKey, snapshot in pairs(type(g.statisticSnapshots) == "table" and g.statisticSnapshots or {}) do
        local value = 0
        for _, key in ipairs(seed.keys) do
            value = math.max(value, type(snapshot) == "table" and tonumber(snapshot[key]) or 0)
        end
        seeded = seeded + value
        if IsSnapshotWrong(g, seed, charKey) then wrong = wrong + value end
    end
    return seeded, wrong
end

---The stored count as the live code reads it: the largest value under any key.
local function StoredCount(bucket, seed)
    local count = 0
    for _, key in ipairs(seed.keys) do count = math.max(count, tonumber(bucket[key]) or 0) end
    return count
end

---Note a count that the wrong statistics explain; a larger one was imported, typed in or counted live.
---Whether the hunt is finished cannot be asked here: migrations run before the journals and the quest
---flags are loaded. Must run before the snapshots are cleared.
local function NoteWronglySeededCount(g, bucket, seed, obtained)
    local count = StoredCount(bucket, seed)
    local seeded, wrong = SnapshotTotal(g, seed)
    if count == 0 or count > seeded or wrong == 0 or obtained[seed.itemID] == true then return end
    g.tryCounterWrongSeedPending = g.tryCounterWrongSeedPending or {}
    g.tryCounterWrongSeedPending[seed.itemID] = math.min(count, wrong)
end

---After login: take the noted counts back, except the frozen number of a finished hunt. What the client
---cannot answer yet stays noted for the next call or login. Attempts counted since the migration stay,
---and so do the kills the corrected statistics have written into the snapshots by now.
---@param db table AceDB root
---@return boolean changed
function MigrationService:ResolveWrongTryCounterSeeds(db)
    local g = db and db.global
    local pending = g and g.tryCounterWrongSeedPending
    if type(pending) ~= "table" then return false end
    local tryCounts = type(g.tryCounts) == "table" and g.tryCounts or {}
    local obtained = type(tryCounts.obtained) == "table" and tryCounts.obtained or {}
    local changed = false
    for _, seed in ipairs(WRONG_SEEDS) do
        local wrong = tonumber(pending[seed.itemID])
        local finished
        if wrong then finished = IsHuntFinished(seed, obtained) end
        if finished ~= nil then
            pending[seed.itemID] = nil
            local bucket = CountsOf(tryCounts, seed.bucket)
            local count = StoredCount(bucket, seed)
            -- A smaller count was reset or typed in meanwhile.
            if not finished and count >= wrong then
                local right = math.max(count - wrong, (SnapshotTotal(g, seed)))
                for _, key in ipairs(seed.keys) do
                    if bucket[key] then bucket[key] = right > 0 and right or nil end
                end
                changed = true
            end
        end
    end
    if not next(pending) then g.tryCounterWrongSeedPending = nil end
    return changed
end

---Every shipped toy itemID, read from the source DB so the list cannot drift from the rows.
local function CollectToyItemIDs()
    local toys = {}
    local db = ns.CollectibleSourceDB
    local function scan(drops)
        if type(drops) ~= "table" then return end
        for i = 1, #drops do
            local d = drops[i]
            if type(d) == "table" and d.type == "toy" and d.itemID then toys[d.itemID] = true end
        end
    end
    if type(db) ~= "table" then return toys end
    for _, source in ipairs(db.sources or {}) do scan(source.drops) end
    for _, drops in pairs(db.legacyNpcs or {}) do scan(drops) end
    return toys
end

---Player-added rows: toys typed "item" follow their count, and statistic ids move from the array onto
---the drops they were entered with.
local function MigrateCustomDrops(custom, toys)
    for _, bucketName in ipairs({ "npcs", "objects" }) do
        local bucket = type(custom) == "table" and custom[bucketName]
        for _, drops in pairs(type(bucket) == "table" and bucket or {}) do
            if type(drops) == "table" then
                for i = 1, #drops do
                    local d = drops[i]
                    if type(d) == "table" then
                        if d.type == "item" and toys[d.itemID] then d.type = "toy" end
                        d.statisticIds = d.statisticIds or drops.statisticIds
                    end
                end
                drops.statisticIds = nil
            end
        end
    end
end

local function RenameKey(t, old, new)
    if type(t) ~= "table" or t[old] == nil then return end
    if t[new] == nil then t[new] = t[old] end
    t[old] = nil
end

---Untracked drops ("npc:<id>:<itemID>") stay untracked under their corrected item and NPC ids.
local function MigrateDisabledKeys(disabled)
    if type(disabled) ~= "table" then return end
    local renamed = {}
    for key in pairs(disabled) do
        local source, itemID = tostring(key):match("^(%a+:%d+):(%d+)$")
        local newItemID = MOVED_TRACK_ITEMS[tonumber(itemID)]
        if newItemID then renamed[key] = source .. ":" .. newItemID end
    end
    for old, new in pairs(renamed) do RenameKey(disabled, old, new) end

    -- Settings untracks an item on all its NPCs and objects at once; sources added since follow.
    local off = {}
    for key in pairs(disabled) do
        local itemID = tostring(key):match("^npc:%d+:(%d+)$") or tostring(key):match("^object:%d+:(%d+)$")
        if itemID then off[tonumber(itemID)] = true end
    end
    local db = ns.CollectibleSourceDB or {}
    for prefix, lists in pairs({ npc = { db.npcs, db.rares }, object = { db.objects } }) do
        for _, list in pairs(lists) do
            for sourceID, drops in pairs(list) do
                for i = 1, #drops do
                    if off[drops[i].itemID] then disabled[prefix .. ":" .. sourceID .. ":" .. drops[i].itemID] = true end
                end
            end
        end
    end
    disabled["npc:198933:208216"] = nil -- the Quantum Courser's row has moved to Chrono-Lord Deios
end

---2026-12-25: the source DB got corrected item ids and types; counts follow their row.
---@param db table AceDB root
function MigrationService:MigrateTryCounterDataV2(db)
    if not db or not db.global or db.global.tryCounterDataV2 then return end
    local g = db.global
    local toys = CollectToyItemIDs()

    local tryCounts = g.tryCounts
    if type(tryCounts) == "table" then
        local obtained = type(tryCounts.obtained) == "table" and tryCounts.obtained or {}
        local items, toyCounts = CountsOf(tryCounts, "item"), CountsOf(tryCounts, "toy")
        for itemID in pairs(toys) do
            -- The obtained latch stays: a found toy may lie unlearned on another character.
            MoveCount(items, itemID, toyCounts, itemID)
        end
        for _, move in ipairs(MOVED_COUNTS) do
            local from, to = CountsOf(tryCounts, move.from), CountsOf(tryCounts, move.to)
            for _, key in ipairs(move.keys) do MoveCount(from, key, to, move.key) end
        end
        for collectibleType, keys in pairs(DROPPED_COUNTS) do
            local bucket = CountsOf(tryCounts, collectibleType)
            for _, key in ipairs(keys) do bucket[key] = nil end
        end
        for _, seed in ipairs(WRONG_SEEDS) do
            NoteWronglySeededCount(g, CountsOf(tryCounts, seed.bucket), seed, obtained)
        end
        for _, itemID in ipairs(UNLATCHED_ITEMS) do
            -- false is the player's own un-mark, not a latch
            if obtained[itemID] then obtained[itemID] = nil end
        end
    end

    if type(g.statisticSnapshots) == "table" then
        for charKey, snapshot in pairs(g.statisticSnapshots) do
            if type(snapshot) == "table" then
                for _, key in ipairs(WRONG_SNAPSHOT_KEYS) do snapshot[key] = nil end
                for _, seed in ipairs(WRONG_SEEDS) do
                    if IsSnapshotWrong(g, seed, charKey) then
                        for _, key in ipairs(seed.keys) do snapshot[key] = nil end
                    end
                end
            end
        end
    end
    -- Read the corrected statistics on the next login instead of after the daily interval.
    g.tryCounterStatSeedAt = nil

    local trackDB = g.trackDB
    if type(trackDB) == "table" then
        MigrateCustomDrops(trackDB.custom, toys)
        for itemID in pairs(toys) do
            RenameKey(trackDB.repeatableOverrides, "item:" .. itemID, "toy:" .. itemID)
        end
        for old, new in pairs(MOVED_OVERRIDES) do RenameKey(trackDB.repeatableOverrides, old, new) end
        MigrateDisabledKeys(trackDB.disabled)
    end

    -- Auto-learned lockout quests are gone: an ordinary quest could lock a farmable NPC for good.
    g.discoveredLockoutQuests = nil

    g.tryCounterDataV2 = true
end
