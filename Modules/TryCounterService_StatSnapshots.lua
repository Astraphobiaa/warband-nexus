--[[
    Warband Nexus - Try Counter statistic snapshots (split from TryCounterService_Stats)
    What each character's kill statistics said last, and how many new kills a higher reading means.
    Loaded after TryCounterService_Stats.lua; uses ns.TryCounter.Runtime + TC.Fns.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime

assert(Fns and RT, "TryCounterService_StatSnapshots: load TryCounterService.lua first")

local GetTime = GetTime
local math = math
local next = next
local pairs = pairs
local type = type
local issecretvalue = issecretvalue
local UnitClass = UnitClass
local UnitName = UnitName

local LOWER_CONFIRM_SEC = 5
local lowerReading = {} -- [charSnapshot table] = { [tryKey] = { total, at } } : a lower total seen once

---Kills never go down, but a boss with several statistics can answer for only some of them (late data, a
---secret value). A lower total is stored only when a later look repeats it (statistic ids were removed).
local function IsLowerReadingConfirmed(charSnapshot, tryKey, total)
    local seen = lowerReading[charSnapshot]
    if not seen then seen = {} lowerReading[charSnapshot] = seen end
    local last, now = seen[tryKey], GetTime()
    if last and last.total == total then return (now - last.at) >= LOWER_CONFIRM_SEC end
    seen[tryKey] = { total = total, at = now }
    return false
end

function Fns.WriteStatisticSnapshotIfReadable(charSnapshot, tryKey, thisCharTotal, hadReadable, drop)
    if not charSnapshot or not tryKey or not hadReadable then return end
    local stored = charSnapshot[tryKey]
    if stored ~= nil and drop and RT.lootOwnedStatItems[drop.itemID] then return end
    if type(stored) == "number" and thisCharTotal < stored
        and not IsLowerReadingConfirmed(charSnapshot, tryKey, thisCharTotal) then return end
    charSnapshot[tryKey] = thisCharTotal
end

---The key a mount or pet had while the journal could not resolve it yet: its item.
local function ColdSnapshotKey(tryKey, drop)
    local target = drop and (drop.tryCountReflectsTo or drop)
    local itemID = target and (target.type == "mount" or target.type == "pet") and target.itemID
    return itemID and itemID ~= tryKey and itemID or nil
end

---@param drop table|nil when given, a character stored under the cold key counts as well
function Fns.SumStatisticSnapshotsGlobal(snapshots, tryKey, drop)
    if not snapshots or not tryKey then return 0 end
    local globalTotal = 0
    local coldKey = ColdSnapshotKey(tryKey, drop)
    for _, snap in pairs(snapshots) do
        local charVal = snap[tryKey] or (coldKey and snap[coldKey])
        if charVal and charVal > 0 then
            globalTotal = globalTotal + charVal
        end
    end
    return globalTotal
end

local function NpcYields(npcID, drop)
    local drops = RT.npcDropDB[npcID]
    for i = 1, #(drops or {}) do
        local d = drops[i]
        if d.itemID == drop.itemID then return true end
        for j = 1, #(d.questStarters or {}) do
            if d.questStarters[j].itemID == drop.itemID then return true end
        end
    end
    return false
end

---Instance boss kill whose statistic has not been counted yet and that can yield this drop.
---@return table|nil entry
---@return number kills how many kills wait; the NPCs of one encounter are one kill
local function PendingInstanceKillFor(drop)
    local first, kills, byEncounter = nil, 0, {}
    for npcID, entry in pairs(RT.pendingRuntimeStatNpcIds) do
        if entry.inInstance and NpcYields(npcID, drop) then
            first = first or entry
            local encounter = RT.npcIDToEncounterID[npcID] or -npcID
            local more = (entry.kills or 1) - (byEncounter[encounter] or 0)
            if more > 0 then
                kills = kills + more
                byEncounter[encounter] = entry.kills or 1
            end
        end
    end
    return first, kills
end

---A loot lane counted this drop itself (a boss chest without the boss's statistic) before the statistic
---rose: that rise must not count the kill again.
function Fns.NoteManualCountForPendingKill(drop)
    local entry = next(RT.pendingRuntimeStatNpcIds) and PendingInstanceKillFor(drop)
    if not entry then return end
    entry.countedItems = entry.countedItems or {}
    entry.countedItems[drop.itemID] = true
end

---How far the statistic rose since it was last stored, when a boss kill explains it. A seed after login
---or after new statistic ids were added has no such kill and only ever raises the count to the total.
local function KillDelta(prev, total, tcType, tryKey, drop)
    if not drop or not prev or total <= prev or RT.lootOwnedStatItems[drop.itemID] then return 0 end
    local entry, kills = PendingInstanceKillFor(drop)
    if not entry or (entry.countedItems and entry.countedItems[drop.itemID]) then return 0 end
    -- Found in this kill: the counter was reset or frozen by the find.
    if Fns.IsDropObtainedThisKill(tcType, tryKey, drop) then return 0 end
    -- A total that was stored too low (late data) comes back in one leap; only the kills are new.
    return math.min(total - prev, kills)
end

---The statistic also rises for a raid boss killed again without loot. Those kills are remembered per
---character and taken off every reading.
---@return number total without the kills that were no attempt
local function WithoutRepeatKills(prev, total, tryKey, drop)
    local char = WarbandNexus.db.char
    local repeats = char.tryCounterRepeatKills
    total = total - (repeats and repeats[tryKey] or 0)
    if not prev or total <= prev or not drop then return total end
    local entry, kills = PendingInstanceKillFor(drop)
    if not entry or not entry.repeated then return total end
    local extra = math.min(total - prev, kills)
    if not repeats then repeats = {} char.tryCounterRepeatKills = repeats end
    repeats[tryKey] = (repeats[tryKey] or 0) + extra
    return total - extra
end

local MIN_SHARED_KILLS, MIN_SHARED_BOSSES = 10, 2 -- fewer say nothing: alts often share a name across realms
local MIN_SHARED_KILLS_RENAMED, MIN_SHARED_BOSSES_RENAMED = 20, 3
local MIN_EQUAL_SHARE, MAX_NEW_SHARE = 0.5, 0.2 -- some bosses may have been killed since the old row was last seen

---Are these the statistics of the same character before its transfer? They came along, so none is lower
---and nearly all are still the same.
local function IsSameHistory(old, current, sameName)
    local kills, bosses, equal, newKills = 0, 0, 0, 0
    for tryKey, count in pairs(old) do
        local now = current[tryKey]
        if now and type(count) == "number" and count > 0 then
            if now < count then return false end
            kills, bosses, newKills = kills + count, bosses + 1, newKills + now - count
            if now == count then equal = equal + 1 end
        end
    end
    if kills < (sameName and MIN_SHARED_KILLS or MIN_SHARED_KILLS_RENAMED) then return false end
    if bosses < (sameName and MIN_SHARED_BOSSES or MIN_SHARED_BOSSES_RENAMED) then return false end
    return equal >= bosses * MIN_EQUAL_SHARE and newKills <= kills * MAX_NEW_SHARE
end

---A realm transfer gives the character a new GUID while its old row stays: both held the same kills and the
---account total doubled. Runs before each seed. A wrong match repairs itself, since the
---other character stores its statistics again at its next login.
function Fns.DropTransferredSnapshot(charKey, snapshots)
    local characters = WarbandNexus.db.global.characters
    local realm = type(charKey) == "string" and charKey:match("^Player%-(%d+)%-")
    if not realm or type(characters) ~= "table" then return end
    local _, classFile = UnitClass("player")
    local name = UnitName("player")
    if issecretvalue and (issecretvalue(classFile) or issecretvalue(name)) then return end
    local current -- what the last seed stored; read now when this is the first one
    for _, count in pairs(snapshots[charKey] or {}) do
        if type(count) == "number" and count > 0 then current = snapshots[charKey] break end
    end
    for oldKey, old in pairs(snapshots) do
        local oldRealm = type(oldKey) == "string" and oldKey:match("^Player%-(%d+)%-")
        local row = characters[oldKey]
        if oldRealm and oldRealm ~= realm and type(row) == "table" and row.classFile == classFile then
            if not current then
                current = {}
                for i = 1, #RT.mergedStatSeedGroupList do
                    local bucket = RT.mergedStatSeedGroupList[i]
                    if not RT.lootOwnedStatItems[bucket.drops[1].itemID] then
                        local total, readable = Fns.SumStatisticTotalsFromIds(bucket.statIds)
                        current[bucket.tryKey] = readable and total or 0
                    end
                end
            end
            if IsSameHistory(old, current, row.name == name) then
                snapshots[oldKey] = nil
                local seedAt = WarbandNexus.db.global.tryCounterStatSeedAt
                if type(seedAt) == "table" then seedAt[oldKey] = nil end
            end
        end
    end
end

---Store one readable statistic total and count what it says. Every statistic lane goes through here, so
---a kill is counted by whichever lane reads it first and only once.
---@return boolean raised
function Fns.ApplyStatisticReading(charSnapshot, snapshots, tcType, tryKey, total, hadReadable, drop)
    local coldKey = ColdSnapshotKey(tryKey, drop)
    if coldKey and charSnapshot[tryKey] == nil then
        charSnapshot[tryKey], charSnapshot[coldKey] = charSnapshot[coldKey], nil
    end
    if hadReadable and not (drop and RT.lootOwnedStatItems[drop.itemID]) then
        total = WithoutRepeatKills(charSnapshot[tryKey], total, tryKey, drop)
    end
    local killDelta = hadReadable and KillDelta(charSnapshot[tryKey], total, tcType, tryKey, drop) or 0
    Fns.WriteStatisticSnapshotIfReadable(charSnapshot, tryKey, total, hadReadable, drop)
    local changed = Fns.ApplyTryCountFromStatisticTotals(tcType, tryKey,
        Fns.SumStatisticSnapshotsGlobal(snapshots, tryKey, drop), hadReadable, drop, killDelta)
    -- The boss chest must not add its own miss for the kill counted here.
    if changed and killDelta > 0 then Fns.MarkDropReseeded(tcType, tryKey) end
    return changed
end
