--[[
    Warband Nexus - Companion Export Service

    Writes a JSON "companion snapshot" into the WarbandNexusCompanionDB SavedVariable at logout and
    /reload. The desktop companion reads it from the SavedVariables file, hashes each part and
    uploads the changed parts. Contract: warband-nexus-companion docs/SNAPSHOT.md and SCHEMA.md
    (B17 part -> table map). Column names in the JSON are the server's column names.

    Rules (2026-12-21):
    - Reads persisted db.global tables only. No live API reads at logout (teardown reads are
      unreliable, see GearService FlushGearCacheOnLogout) except GetCurrentRegion / GetLocale and
      icon file IDs, which are client data (mounts on Retail, equipped items elsewhere).
    - Never exports itemLink, mail, guild bank, coordinates, recipe lists or settings.
    - Weekly staleness is NOT applied here; the server applies it from reset_anchor_at.
    - JSON is built by a local encoder with sorted object keys so the same data always gives the
      same bytes (stable part hash on the desktop side).
    - Per-part data_at: the writer's own timestamp when one exists; otherwise the time this
      device first exported the current content (unchanged content keeps its old data_at).
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus

local M = {}
ns.ExportService = M

-- Bump FORMAT_VERSION when the JSON shape of any part changes. A format change alone must not
-- look like new data, so content-change stamping is skipped across a format change.
M.FORMAT_VERSION = 1
M.SCHEMA_VERSION = 1

local ACCOUNT_SCOPE = "_account"
local ARRAY_MT = {}

local type, pairs, tostring, tonumber = type, pairs, tostring, tonumber
local floor, huge = math.floor, math.huge
local format, byte, gsub = string.format, string.byte, string.gsub
local tconcat, tsort = table.concat, table.sort

-- ---------------------------------------------------------------------------
-- JSON encoder (deterministic)
-- ---------------------------------------------------------------------------

---Mark a table as a JSON array (empty arrays encode as [] instead of {}).
function M.Array(t)
    return setmetatable(t or {}, ARRAY_MT)
end

local function IsSecret(v)
    return issecretvalue and issecretvalue(v) or false
end

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function EscapeChar(c)
    return ESCAPES[c] or format("\\u%04x", byte(c))
end

function M.EncodeString(s)
    return '"' .. gsub(s, '[%c"\\]', EscapeChar) .. '"'
end

function M.EncodeNumber(n)
    if n ~= n or n == huge or n == -huge then return "null" end
    if n == floor(n) and n > -9007199254740992 and n < 9007199254740992 then
        return format("%d", n)
    end
    return format("%.14g", n)
end

local function KeyLess(a, b) return a < b end

---True for a non-empty table whose keys are exactly 1..#t (encoded as a JSON array).
function M.IsSequence(t)
    local n = #t
    if n == 0 then return false end
    local count = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > n or k ~= floor(k) then return false end
        count = count + 1
    end
    return count == n
end

---Append the JSON of `v` to `buf`. Returns false on a cycle or depth overflow.
function M.EncodeValue(v, buf, depth)
    if depth > 40 then return false end
    if IsSecret(v) then buf[#buf + 1] = "null"; return true end
    local tv = type(v)
    if tv == "nil" then
        buf[#buf + 1] = "null"
    elseif tv == "boolean" then
        buf[#buf + 1] = v and "true" or "false"
    elseif tv == "number" then
        buf[#buf + 1] = M.EncodeNumber(v)
    elseif tv == "string" then
        buf[#buf + 1] = M.EncodeString(v)
    elseif tv == "table" then
        if getmetatable(v) == ARRAY_MT then
            buf[#buf + 1] = "["
            for i = 1, #v do
                if i > 1 then buf[#buf + 1] = "," end
                if not M.EncodeValue(v[i], buf, depth + 1) then return false end
            end
            buf[#buf + 1] = "]"
        elseif M.IsSequence(v) then
            buf[#buf + 1] = "["
            for i = 1, #v do
                if i > 1 then buf[#buf + 1] = "," end
                if not M.EncodeValue(v[i], buf, depth + 1) then return false end
            end
            buf[#buf + 1] = "]"
        else
            local keys, seen = {}, {}
            for k, val in pairs(v) do
                if val ~= nil and not IsSecret(k) then
                    local tk = type(k)
                    if tk == "string" or tk == "number" then
                        local sk = tostring(k)
                        if not seen[sk] then
                            seen[sk] = true
                            keys[#keys + 1] = sk
                        end
                    end
                end
            end
            tsort(keys, KeyLess)
            buf[#buf + 1] = "{"
            for i = 1, #keys do
                local k = keys[i]
                local val = v[k]
                if val == nil then val = v[tonumber(k)] end
                if i > 1 then buf[#buf + 1] = "," end
                buf[#buf + 1] = M.EncodeString(k)
                buf[#buf + 1] = ":"
                if not M.EncodeValue(val, buf, depth + 1) then return false end
            end
            buf[#buf + 1] = "}"
        end
    else
        buf[#buf + 1] = "null"
    end
    return true
end

---@return string|nil json
function M.Encode(v)
    local buf = {}
    if not M.EncodeValue(v, buf, 0) then return nil end
    return tconcat(buf)
end

-- ---------------------------------------------------------------------------
-- Small readers
-- ---------------------------------------------------------------------------

local function Num(v)
    if v == nil or IsSecret(v) then return nil end
    v = tonumber(v)
    if v == nil or v ~= v then return nil end
    return v
end

local function Int(v)
    v = Num(v)
    if v == nil then return nil end
    return floor(v)
end

local function Str(v)
    if type(v) ~= "string" or IsSecret(v) or v == "" then return nil end
    return v
end

local function Bool(v)
    if v == nil or IsSecret(v) then return nil end
    if v == true or v == 1 then return 1 end
    return 0
end

local function Tbl(v)
    if type(v) == "table" then return v end
    return nil
end

local function MaxStamp(a, b)
    a, b = Num(a), Num(b)
    if a and b then return (a > b) and a or b end
    return a or b
end

---Sorted numeric keys of a map (string digits accepted); non-numeric keys are skipped.
local function NumericKeys(map)
    local out = {}
    if type(map) ~= "table" then return out end
    for k in pairs(map) do
        local n = (not IsSecret(k)) and tonumber(k) or nil
        if n then out[#out + 1] = n end
    end
    tsort(out)
    return out
end

local function MapGet(map, n)
    local v = map[n]
    if v == nil then v = map[tostring(n)] end
    return v
end

local function SortBy(list, key)
    tsort(list, function(a, b)
        local x, y = a[key], b[key]
        if x == y then return false end
        if x == nil then return true end
        if y == nil then return false end
        return tostring(x) < tostring(y)
    end)
    return list
end

M.Num, M.Int, M.Str, M.Bool = Num, Int, Str, Bool

-- ---------------------------------------------------------------------------
-- Account parts
-- ---------------------------------------------------------------------------

local function CopperOf(row)
    local U = ns.Utilities
    if U and U.GetKnownCharCopper then
        local ok, c = pcall(U.GetKnownCharCopper, U, row)
        if ok then return Int(c) end
    end
    return nil
end

---Map canonical character key -> 1-based favorite position (db.global.favoriteCharacters order).
function M.BuildFavoriteOrder(g)
    local order = {}
    local list = Tbl(g.favoriteCharacters)
    if not list then return order end
    local U = ns.Utilities
    local pos = 0
    for i = 1, #list do
        local k = list[i]
        if type(k) == "string" and not IsSecret(k) then
            local canon = k
            if U and U.GetCanonicalCharacterKey then
                local ok, c = pcall(U.GetCanonicalCharacterKey, U, k)
                if ok and type(c) == "string" then canon = c end
            end
            if order[canon] == nil then
                pos = pos + 1
                order[canon] = pos
            end
        end
    end
    return order
end

---Character rows keyed by GUID (storage key). Rows whose key is not a GUID (legacy Name-Realm
---aliases) are skipped: the GUID is the only identity the server accepts.
function M.CollectCharacterKeys(g)
    local keys = {}
    for k, row in pairs(Tbl(g.characters) or {}) do
        if type(k) == "string" and not IsSecret(k) and type(row) == "table" and k:find("^Player%-") then
            keys[#keys + 1] = k
        end
    end
    tsort(keys)
    return keys
end

---Favorite position for a roster row. Untracked rows have no stored guid, so their favorite
---entry may canonicalize to Name-Realm instead of the GUID.
local function FavoriteFor(favorites, guid, row)
    if favorites[guid] then return favorites[guid] end
    local U = ns.Utilities
    local name, realm = Str(row.name), Str(row.realm)
    if U and U.GetCharacterKey and name and realm then
        local ok, k = pcall(U.GetCharacterKey, U, name, realm)
        if ok and type(k) == "string" then return favorites[k] end
    end
    return nil
end

function M.BuildRoster(g, guids)
    local favorites = M.BuildFavoriteOrder(g)
    local rows = M.Array()
    for i = 1, #guids do
        local guid = guids[i]
        local row = g.characters[guid]
        rows[#rows + 1] = {
            guid = guid,
            name = Str(row.name),
            surname = Str(row.surname),
            realm = Str(row.realm) or "",
            level = Int(row.level),
            class_id = Int(row.classID),
            class_file = Str(row.classFile),
            money_copper = CopperOf(row),
            is_tracked = (row.isTracked == true) and 1 or 0,
            favorite_order = FavoriteFor(favorites, guid, row),
            last_seen_at = Int(row.lastSeen),
        }
    end
    return { characters = rows }
end

function M.BuildState(g)
    local resets = Tbl(g.resets) or {}
    local anchor = Int(resets.lastWeeklyResetEpoch)
    if anchor and anchor <= 0 then anchor = nil end
    local pve = Tbl(g.pveCache) or {}
    local delves = Tbl(pve.delves) or {}
    local comp = Tbl(delves.companion) or {}
    local marks = {}
    for slot, v in pairs(Tbl(g.accountWatermarks) or {}) do
        local s = tonumber(slot)
        local ilvl = (type(v) == "table") and Int(v.itemLevel or v.ilvl) or Int(v)
        if s and ilvl then marks[tostring(s)] = ilvl end
    end
    -- Warband bank gold: last good C_Bank.FetchDepositedMoney read (Utilities:GetWarbandBankMoney).
    local wb = Tbl(g.warbandBank) or {}
    local data = {
        reset_anchor_at = anchor,
        warband_money_copper = Int(wb.money),
        warband_money_at = Int(wb.moneyAt), -- the part's own time also moves for the companion below
        delve_companion_name = Str(comp.name),
        delve_companion_renown = Int(comp.renownLevel),
        delve_companion_renown_max = Int(comp.maxLevel),
        account_watermarks = marks,
    }
    return data, MaxStamp(Int(comp.lastUpdate), Int(wb.moneyAt))
end

function M.ReputationRow(factionID, r)
    local para = Tbl(r.paragon) or {}
    local renown = Tbl(r.renown) or {}
    local friend = Tbl(r.friendship) or {}
    local kind = r._type
    if kind ~= "renown" and kind ~= "friendship" then kind = "classic" end
    return {
        faction_id = factionID,
        kind = kind,
        standing = Int(r.reaction),
        current = Int(r.currentValue),
        max = Int(r.maxValue),
        renown_level = Int(renown.level),
        friendship_level = Int(friend.level),
        friendship_max = Int(friend.maxLevel),
        paragon_current = Int(para.current),
        paragon_max = Int(para.max),
        paragon_cycles = Int(para.completedCycles),
        paragon_pending = Bool(para.hasRewardPending),
    }
end

---@return table data, number|nil dataAt
function M.BuildReputations(map)
    local rows = M.Array()
    local stamp
    if type(map) == "table" then
        local ids = NumericKeys(map)
        for i = 1, #ids do
            local r = MapGet(map, ids[i])
            if type(r) == "table" and not r._isHeader then
                rows[#rows + 1] = M.ReputationRow(ids[i], r)
                stamp = MaxStamp(stamp, r._scanTime)
            end
        end
    end
    return { rows = rows }, Int(stamp)
end

local COLLECTION_KINDS = { "mount", "pet", "achievement", "title", "illusion" }

-- Collections are exported for Forever only; Retail takes them from the Battle.net Profile API
-- (companion docs/DATA-SOURCES.md, 2026-12-21).

local ACHIEVEMENT_STORE_MIN_TRUST = 250 -- same floor as CollectionService.lua ACHIEVEMENT_STORE_MIN_TRUST

---Mirror the addon's own "store is complete" rules (CollectionService.lua IsCategoryScanMarkedComplete,
---IsAchievementStoreInadequate) so a truncated list from a logout mid-scan is not exported.
---Only title and illusion record scanCompleted; mounts and pets count as complete when non-empty.
function M.IsCollectionKindTrusted(store, kind, rows)
    if next(rows) == nil then return false end
    if kind == "title" or kind == "illusion" then
        local scanned = Tbl(store.scanCompleted)
        return scanned ~= nil and Num(scanned[kind]) ~= nil
    end
    if kind == "achievement" then
        local n = 0
        for _ in pairs(rows) do n = n + 1 end
        if n >= ACHIEVEMENT_STORE_MIN_TRUST then return true end
        local total = Int(store.achievementScanTotal) or 0
        return total > 0 and n >= total
    end
    return true
end

-- Toys are left out until ownership in the persisted toy store is verified in game: the store
-- saves {id, name} without a collected flag (CollectionService_Store.lua SaveCollectionStore).
function M.BuildCollections(g, kinds)
    kinds = kinds or COLLECTION_KINDS
    local store = Tbl(g.collectionStore) or {}
    local sets = M.Array()
    for i = 1, #kinds do
        local kind = kinds[i]
        local rows = Tbl(store[kind])
        if rows and M.IsCollectionKindTrusted(store, kind, rows) then
            local owned = M.Array()
            local total, points = 0, 0
            local ids = NumericKeys(rows)
            for j = 1, #ids do
                local r = MapGet(rows, ids[j])
                if type(r) == "table" then
                    total = total + 1
                    if r.collected == true then
                        owned[#owned + 1] = ids[j]
                        if kind == "achievement" then points = points + (Int(r.points) or 0) end
                    end
                end
            end
            sets[#sets + 1] = {
                kind = kind,
                owned_ids = owned,
                owned_count = #owned,
                total_count = total,
                points = (kind == "achievement") and points or nil,
            }
        end
    end
    return { sets = sets }
end

local TRY_KINDS = { "mount", "pet", "toy", "illusion", "item" }

function M.BuildAccountTries(g)
    local tc = Tbl(g.tryCounts) or {}
    local counts = M.Array()
    for i = 1, #TRY_KINDS do
        local kind = TRY_KINDS[i]
        local map = Tbl(tc[kind])
        if map then
            local ids = NumericKeys(map)
            for j = 1, #ids do
                local c = Int(MapGet(map, ids[j]))
                if c and c > 0 then
                    counts[#counts + 1] = { kind = kind, collectible_id = ids[j], count = c }
                end
            end
        end
    end
    local obtained = M.Array()
    local ob = Tbl(tc.obtained)
    if ob then
        local ids = NumericKeys(ob)
        for j = 1, #ids do
            if MapGet(ob, ids[j]) then obtained[#obtained + 1] = { item_id = ids[j], obtained = 1 } end
        end
    end
    local recent = M.Array()
    local list = Tbl(g.collectionsRecentObtained) or {}
    for i = 1, #list do
        local r = list[i]
        if type(r) == "table" and Num(r.id) and Str(r.type) then
            recent[#recent + 1] = {
                kind = r.type,
                collectible_id = Int(r.id),
                obtained_at = Int(r.t),
                obtained_by_name = Str(r.obtainedBy),
                account_first = Bool(r.accountFirstEarn),
            }
        end
    end
    SortBy(recent, "obtained_at")
    return { counts = counts, obtained = obtained, recent = recent }
end

local PLAN_ID_FIELDS = { "mountID", "speciesID", "petID", "recipeID", "achievementID", "illusionID",
    "titleID", "itemID" }

---Game text without UI markup: colour codes, textures, atlases and hyperlinks become plain text.
function M.PlainText(v)
    local s = Str(v)
    if not s then return nil end
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("|T.-|t", ""):gsub("|A.-|a", "")
    s = s:gsub("|H.-|h(.-)|h", "%1")
    -- Source texts are multi-line ("Vendor: X|nZone: Y"): keep the lines apart on one line.
    s = s:gsub("|n", "\n"):gsub("%s*[\r\n]+%s*", " · "):gsub("^ · ", ""):gsub(" · $", "")
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return Str(s)
end

---What the try counter's source DB knows about a plan's drop: the item, its per-attempt drop rate
---and the lockout quests ("already tried this reset") of every NPC that drops it.
---@param src table|nil ns.CollectibleSourceDB (npcs, rares, lockoutQuests, dropRates, GetItemIDForMount)
---@param p table plan row
---@param index table|nil reusable itemID -> { npcID, ... } index (built on first use)
function M.PlanDropInfo(src, p, index)
    if type(src) ~= "table" then return nil end
    local itemID = Int(p.itemID)
    if not itemID and Int(p.mountID) and type(src.GetItemIDForMount) == "function" then
        local ok, id = pcall(src.GetItemIDForMount, Int(p.mountID))
        if ok then itemID = Int(id) end
    end
    if not itemID then return nil end
    if index and not index._built then
        for _, map in ipairs({ Tbl(src.npcs) or {}, Tbl(src.rares) or {} }) do
            for npcID, drops in pairs(map) do
                if type(drops) == "table" then
                    for i = 1, #drops do
                        local d = Tbl(drops[i])
                        local id = d and Int(d.itemID)
                        if id then
                            local list = index[id] or {}
                            list[#list + 1] = Int(npcID)
                            index[id] = list
                        end
                    end
                end
            end
        end
        index._built = true
    end
    local quests, seen = {}, {}
    local lockouts = Tbl(src.lockoutQuests) or {}
    local npcIDs = (index and index[itemID]) or {}
    for i = 1, #npcIDs do
        local q = lockouts[npcIDs[i]]
        local list = (type(q) == "table") and q or { q }
        for j = 1, #list do
            local id = Int(list[j])
            if id and not seen[id] then seen[id] = true; quests[#quests + 1] = id end
        end
    end
    tsort(quests)
    local rate = Num((Tbl(src.dropRates) or {})[itemID])
    if rate and (rate <= 0 or rate > 1) then rate = nil end
    return { item_id = itemID, drop_rate = rate, lockout_quest_ids = (#quests > 0) and tconcat(quests, ",") or nil }
end

local function PlanRow(p, isCustom, drop)
    local target
    for j = 1, #PLAN_ID_FIELDS do
        target = Int(p[PLAN_ID_FIELDS[j]])
        if target then break end
    end
    local reminder = Tbl(p.reminder)
    local cycle = Tbl(p.resetCycle)
    local collected = p.resolvedCollected
    return {
        -- plan_id: the addon's own stable id (plansNextID / "custom_..." / daily quest tracker id),
        -- so two plans without a target id (quest trackers, custom plans) never share a key.
        plan_id = (p.id ~= nil) and tostring(p.id) or nil,
        type = p.type,
        target_id = target,
        character_name = Str(p.characterName),
        character_realm = Str(p.characterRealm),
        -- Display data the addon resolved at login (PlansManager PreResolvePlansData).
        name = M.PlainText(p.resolvedName or p.name),
        source = M.PlainText(p.resolvedSource or p.source),
        -- Icon file ID; atlas names (custom plans, vault) are strings and are left out.
        icon_id = Int(p.resolvedIcon) or Int(p.icon) or nil,
        collected = (collected == true) and 1 or ((collected == false) and 0 or nil),
        is_custom = isCustom and 1 or 0,
        reset_type = cycle and cycle.enabled and Str(cycle.resetType) or nil,
        remaining_cycles = cycle and Int(cycle.remainingCycles) or nil,
        completed = (p.completed == true) and 1 or 0,
        created_at = Int(p.addedAt or p.createdDate),
        notes = M.PlainText(p.notes),
        reminder_json = reminder and M.Encode(reminder) or nil,
        drop_item_id = drop and drop.item_id or nil,
        drop_rate = drop and drop.drop_rate or nil,
        lockout_quest_ids = drop and drop.lockout_quest_ids or nil,
    }
end

---@param src table|nil ns.CollectibleSourceDB, for drop rates and lockout quests
function M.BuildPlans(g, src)
    local rows = M.Array()
    local index = {}
    local list = Tbl(g.plans) or {}
    for i = 1, #list do
        local p = list[i]
        if type(p) == "table" and Str(p.type) then rows[#rows + 1] = PlanRow(p, false, M.PlanDropInfo(src, p, index)) end
    end
    local custom = Tbl(g.customPlans) or {}
    for i = 1, #custom do
        local p = custom[i]
        if type(p) == "table" and Str(p.type) then rows[#rows + 1] = PlanRow(p, true) end
    end
    return { plans = rows }
end

-- ---------------------------------------------------------------------------
-- Character parts
-- ---------------------------------------------------------------------------

local CHAR_FIELDS = {
    -- server column, row field, reader
    { "class_id", "classID", Int }, { "class_file", "classFile", Str }, { "race_file", "raceFile", Str },
    { "gender", "gender", Int }, { "faction", "faction", Str }, { "level", "level", Int },
    { "item_level", "itemLevel", Num }, { "spec_id", "specID", Int }, { "guild_name", "guildName", Str },
    { "time_played_s", "timePlayed", Int }, { "achievement_points", "achievementPointsEarned", Int },
    { "zone_name", "zoneName", Str }, { "is_resting", "isResting", Bool }, { "has_mail", "hasMail", Bool },
    { "last_seen_at", "lastSeen", Int }, { "last_full_save_at", "lastFullSaveAt", Int },
}

function M.BuildCharacter(row)
    local out = {
        name = Str(row.name),
        surname = Str(row.surname),
        realm = Str(row.realm) or "",
        money_copper = CopperOf(row),
    }
    for i = 1, #CHAR_FIELDS do
        local f = CHAR_FIELDS[i]
        out[f[1]] = f[3](row[f[2]])
    end
    local rested = Tbl(row.rested) or {}
    out.rested_xp = Int(rested.currentRestedXP)
    out.rested_cap_xp = Int(rested.restedCapXP)
    out.current_xp = Int(rested.currentXP)
    out.max_xp = Int(rested.maxXP)
    local rules = Tbl(row.gameRules)
    if rules then
        out.ruleset = Str(rules.ruleset)
        out.self_found = Bool(rules.selfFound)
    end
    return out
end

local PROF_SLOTS = { { "prof1", 1 }, { "prof2", 2 }, { "cooking", "cooking" }, { "fishing", "fishing" },
    { "first_aid", "firstAid" } }

local WEEKLY_KNOWLEDGE_SOURCES = { { "first_craft", "firstCraft" }, { "gathering", "gathering" },
    { "catch_up", "catchUp" }, { "treatise", "treatise" }, { "treasure", "treasure" },
    { "weekly_quest", "weeklyQuest" }, { "uniques", "uniques" } }

local EQUIP_SLOTS = { "tool", "accessory1", "accessory2" }

---@return table|nil data, number|nil dataAt
function M.BuildProfessions(row)
    local profs = Tbl(row.professions)
    local pdata = Tbl(row.professionData) or {}
    local buckets = Tbl(pdata.bySkillLine) or {}
    local conc = Tbl(row.concentration) or {}
    local know = Tbl(row.knowledgeData) or {}
    local orders = Tbl(row.craftingOrders) or {}
    local recipes = Tbl(row.recipes) or {}
    local cds = Tbl(row.professionCooldowns) or {}
    if not profs and not next(buckets) then return nil end
    local stamp = Num(pdata.lastUpdate)

    local out = { professions = M.Array(), skill_lines = M.Array(), knowledge_specs = M.Array(),
        weekly_knowledge = M.Array(), cooldowns = M.Array(), equipment = M.Array() }

    local baseByName = {}
    for i = 1, #PROF_SLOTS do
        local slot, key = PROF_SLOTS[i][1], PROF_SLOTS[i][2]
        local p = profs and Tbl(profs[key])
        local base = p and Int(p.skillLine)
        if base then
            out.professions[#out.professions + 1] = { slot = slot, base_skill_line_id = base,
                rank = Int(p.rank), max_rank = Int(p.maxRank) }
            local nm = Str(p.name)
            if nm then baseByName[nm] = base end
        end
    end

    -- Child skill line -> base: professionExpansions is keyed by the (localized) profession name.
    local baseByChild = {}
    for profName, list in pairs(Tbl(row.professionExpansions) or {}) do
        local base = type(profName) == "string" and baseByName[profName]
        if base and type(list) == "table" then
            for i = 1, #list do
                local sl = Tbl(list[i]) and Int(list[i].skillLineID)
                if sl then baseByChild[sl] = base end
            end
        end
    end

    local slIds = NumericKeys(buckets)
    for i = 1, #slIds do
        local sl = slIds[i]
        local b = MapGet(buckets, sl)
        if type(b) == "table" then
            local skill = Tbl(b.skill) or {}
            local c = Tbl(MapGet(conc, sl)) or {}
            local k = Tbl(MapGet(know, sl)) or {}
            local o = Tbl(MapGet(orders, sl)) or {}
            local r = Tbl(MapGet(recipes, sl)) or {}
            stamp = MaxStamp(stamp, b.lastUpdate)
            stamp = MaxStamp(stamp, c.lastUpdate)
            stamp = MaxStamp(stamp, k.lastUpdate)
            stamp = MaxStamp(stamp, o.lastUpdate)
            local ordersPersonal, ordersGuild, ordersAt = M.ReadOrders(o)
            out.skill_lines[#out.skill_lines + 1] = {
                skill_line_id = sl,
                base_skill_line_id = baseByChild[sl],
                expansion_name = Str(b.expansionName),
                skill = Int(skill.current), skill_max = Int(skill.max),
                conc_current = Int(c.current), conc_max = Int(c.max),
                conc_currency_id = Int(c.currencyID), conc_measured_at = Int(c.lastUpdate),
                conc_cycle_ms = Int(c.cycleMs), conc_per_cycle = Int(c.perCycle),
                kp_unspent = Int(k.unspentPoints), kp_spent = Int(k.spentPoints), kp_max = Int(k.maxPoints),
                kp_measured_at = Int(k.lastUpdate),
                weekly_measured_at = Int((Tbl(b.weeklyKnowledge) or {}).readAt),
                orders_personal = ordersPersonal, orders_guild = ordersGuild, orders_measured_at = ordersAt,
                cooldowns_measured_at = Int(b.cooldownsReadAt),
                recipes_known = Int(r.knownCount), recipes_total = Int(r.totalCount),
                first_craft_done = Int(r.firstCraftDoneCount), first_craft_total = Int(r.firstCraftTotalCount),
            }
            local tabs = Tbl(k.specTabs) or {}
            for t = 1, #tabs do
                local tab = Tbl(tabs[t])
                local tabID = tab and Int(tab.tabID)
                if tabID then
                    out.knowledge_specs[#out.knowledge_specs + 1] = {
                        skill_line_id = sl, tab_id = tabID, name = Str(tab.name),
                        -- state = tostring(Enum.ProfessionsSpecTabState): Locked 0, Unlocked 1, Unlockable 2
                        -- (warcraft.wiki.gg/wiki/Enum.ProfessionsSpecTabState, 2026-12-21).
                        unlocked = (tab.state == "1" or tab.state == 1) and 1 or 0,
                        spent_ranks = Int(tab.spentRanks), total_ranks = Int(tab.totalRanks),
                        allocated_nodes = Int(tab.allocatedNodes), total_nodes = Int(tab.totalNodes),
                    }
                end
            end
            local wk = Tbl(b.weeklyKnowledge)
            if wk then
                stamp = MaxStamp(stamp, wk.lastUpdate)
                for s = 1, #WEEKLY_KNOWLEDGE_SOURCES do
                    local src = Tbl(wk[WEEKLY_KNOWLEDGE_SOURCES[s][2]])
                    local cur = src and Int(src.current)
                    if cur then
                        out.weekly_knowledge[#out.weekly_knowledge + 1] = { skill_line_id = sl,
                            source = WEEKLY_KNOWLEDGE_SOURCES[s][1], current = cur, total = Int(src.total) }
                    end
                end
            end
        end
    end

    local cdSl = NumericKeys(cds)
    for i = 1, #cdSl do
        local byRecipe = Tbl(MapGet(cds, cdSl[i])) or {}
        local rIds = NumericKeys(byRecipe)
        for j = 1, #rIds do
            local cd = Tbl(MapGet(byRecipe, rIds[j]))
            if cd then
                stamp = MaxStamp(stamp, cd.lastUpdate)
                out.cooldowns[#out.cooldowns + 1] = { recipe_id = rIds[j], skill_line_id = cdSl[i],
                    ends_at = Int(cd.cooldownEnd) or 0, duration_s = Int(cd.duration),
                    charges = Int(cd.charges), max_charges = Int(cd.maxCharges) }
            end
        end
    end

    -- professionEquipment is keyed by profession name; itemLink is never exported (crafter GUID).
    local equip = Tbl(row.professionEquipment) or {}
    local names = {}
    for nm in pairs(equip) do
        if type(nm) == "string" and baseByName[nm] then names[#names + 1] = nm end
    end
    tsort(names)
    for i = 1, #names do
        local e = equip[names[i]]
        if type(e) == "table" then
            stamp = MaxStamp(stamp, e.lastUpdate)
            for s = 1, #EQUIP_SLOTS do
                local item = Tbl(e[EQUIP_SLOTS[s]])
                local id = item and Int(item.itemID)
                if id then
                    out.equipment[#out.equipment + 1] = { base_skill_line_id = baseByName[names[i]],
                        slot = EQUIP_SLOTS[s], item_id = id }
                end
            end
        end
    end
    return out, Int(stamp)
end

local VAULT_CATEGORIES = { { "raid", "raids" }, { "mplus", "mythicPlus" }, { "world", "world" }, { "pvp", "pvp" } }

local function PerChar(tbl, guid)
    tbl = Tbl(tbl)
    return tbl and Tbl(tbl[guid]) or nil
end

---@return table data, number|nil dataAt
function M.BuildWeekly(g, guid)
    local pve = Tbl(g.pveCache) or {}
    local gv = Tbl(pve.greatVault) or {}
    local mp = Tbl(pve.mythicPlus) or {}
    local lo = Tbl(pve.lockouts) or {}
    local dv = Tbl(pve.delves) or {}
    -- reading_times: this version sends *_at, so a missing one means "never read", not "older addon".
    local out = { reading_times = 1 }
    local stamp

    local act = PerChar(gv.activities, guid)
    local rew = PerChar(gv.rewards, guid)
    if act or rew then
        act, rew = act or {}, rew or {}
        stamp = MaxStamp(MaxStamp(stamp, act.lastUpdate), rew.lastUpdate)
        local runs = Tbl(act.dungeonRunCounts) or {}
        out.vault = {
            snapshot_next_reset_at = Int(act.weeklyResetTime),
            is_post_reset = Bool(act.isPostReset),
            has_unclaimed_rewards = Bool(rew.hasAvailableRewards),
            claimed_at = Int(rew.claimedAt), claimed_reset_at = Int(rew.claimedResetTime),
            runs_heroic = Int(runs.heroic), runs_mythic = Int(runs.mythic), runs_mplus = Int(runs.mythicPlus),
        }
        out.vault_slots, out.vault_encounters = M.Array(), M.Array()
        local seen = {}
        for c = 1, #VAULT_CATEGORIES do
            local cat, field = VAULT_CATEGORIES[c][1], VAULT_CATEGORIES[c][2]
            local slots = Tbl(act[field]) or {}
            for i = 1, #slots do
                local s = Tbl(slots[i])
                if s then
                    out.vault_slots[#out.vault_slots + 1] = { category = cat, slot_index = Int(s.index) or i,
                        activity_id = Int(s.id), progress = Int(s.progress), threshold = Int(s.threshold),
                        level = Int(s.level), reward_ilvl = Int(s.rewardItemLevel),
                        next_ilvl = Int(s.nextLevelIlvl), max_ilvl = Int(s.maxIlvl) }
                    local encs = Tbl(s.encounters) or {}
                    for e = 1, #encs do
                        local en = Tbl(encs[e])
                        local id = en and Int(en.encounterID)
                        if id and not seen[id] then
                            seen[id] = true
                            out.vault_encounters[#out.vault_encounters + 1] = { encounter_id = id,
                                instance_id = Int(en.instanceID), best_difficulty = Int(en.bestDifficulty) }
                        end
                    end
                end
            end
        end
        SortBy(out.vault_encounters, "encounter_id")
    end

    local scores = PerChar(mp.dungeonScores, guid)
    local best = PerChar(mp.bestRuns, guid)
    if scores or best then
        scores, best = scores or {}, best or {}
        stamp = MaxStamp(stamp, scores.lastUpdate)
        out.mplus = { season_id = Int(mp.season), overall_score = Num(scores.overallScore) }
        local dungeons = Tbl(scores.dungeons) or {}
        local mapSet = {}
        local ids = NumericKeys(dungeons)
        for i = 1, #ids do mapSet[ids[i]] = true end
        ids = NumericKeys(best)
        for i = 1, #ids do mapSet[ids[i]] = true end
        local maps = {}
        for id in pairs(mapSet) do maps[#maps + 1] = id end
        tsort(maps)
        out.mplus_dungeons = M.Array()
        for i = 1, #maps do
            local d = Tbl(MapGet(dungeons, maps[i])) or {}
            local b = Tbl(MapGet(best, maps[i])) or {}
            stamp = MaxStamp(stamp, b.lastUpdate)
            out.mplus_dungeons[#out.mplus_dungeons + 1] = { map_id = maps[i],
                season_best_level = Int(d.bestLevel), season_score = Num(d.score),
                weekly_best_level = Int(b.level), weekly_best_at = Int(b.lastUpdate) }
        end
    end
    -- mplus_runs: this week's runs (runHistory, rebuilt from C_MythicPlus.GetRunHistory each update).
    -- Entries written before mapID was stored are skipped; the next update rewrites them with it.
    local runs = PerChar(mp.runHistory, guid)
    if runs then
        out.mplus_runs = M.Array()
        local seen = {}
        for i = 1, #runs do
            local r = Tbl(runs[i])
            local mapID, level = r and Int(r.mapID), r and Int(r.level)
            if mapID and level then
                local k = mapID .. ":" .. level
                seen[k] = (seen[k] or 0) + 1
                out.mplus_runs[#out.mplus_runs + 1] = { map_id = mapID, level = level, seq = seen[k], timed = Bool(r.timed) }
            end
        end
    end

    local ks = PerChar(mp.keystones, guid)
    if ks and Int(ks.mapID) and Int(ks.level) then
        stamp = MaxStamp(stamp, ks.lastUpdate)
        out.keystone = { map_id = Int(ks.mapID), level = Int(ks.level) }
    end

    out.lockouts, out.lockout_encounters = M.Array(), M.Array()
    local kinds = { { "raid", "raids" }, { "dungeon", "dungeons" } }
    for k = 1, #kinds do
        local byKey = PerChar(lo[kinds[k][2]], guid) or {}
        local keys = {}
        for key in pairs(byKey) do
            if (type(key) == "string" or type(key) == "number") and not IsSecret(key) then
                keys[#keys + 1] = tostring(key)
            end
        end
        tsort(keys)
        for i = 1, #keys do
            local l = Tbl(byKey[keys[i]]) or Tbl(byKey[tonumber(keys[i])])
            if l and Int(l.resetAt) then
                out.lockouts[#out.lockouts + 1] = { lockout_key = keys[i], kind = kinds[k][1],
                    instance_id = Int(l.instanceID), name = Str(l.name), difficulty_id = Int(l.difficulty),
                    reset_at = Int(l.resetAt), extended = Bool(l.extended) or 0,
                    encounters_total = Int(l.numEncounters), encounters_killed = Int(l.encounterProgress) }
                local encs = Tbl(l.encounters) or {}
                for e = 1, #encs do
                    local en = Tbl(encs[e])
                    if en then
                        out.lockout_encounters[#out.lockout_encounters + 1] = { lockout_key = keys[i],
                            ordinal = e, name = Str(en.name), killed = (en.killed == true) and 1 or 0 }
                    end
                end
            end
        end
    end

    local wb = PerChar(lo.worldBosses, guid)
    out.world_bosses = M.Array()
    if wb then
        stamp = MaxStamp(stamp, wb.lastUpdate)
        out.world_bosses_at = Int(wb.readAt)
        local ids = NumericKeys(wb)
        for i = 1, #ids do
            if MapGet(wb, ids[i]) == true then out.world_bosses[#out.world_bosses + 1] = { quest_id = ids[i] } end
        end
    end

    -- Rare/drop lockout quests flagged done this reset (captured at logout, CaptureLockoutQuests).
    local row = Tbl(Tbl(g.characters) and g.characters[guid])
    local lq = row and Tbl(row.lockoutQuests)
    out.lockout_quests = M.Array()
    if lq then
        stamp = MaxStamp(stamp, lq.at)
        local ids = Tbl(lq.ids) or {}
        local sorted = {}
        for i = 1, #ids do
            local id = Int(ids[i])
            if id then sorted[#sorted + 1] = id end
        end
        tsort(sorted)
        for i = 1, #sorted do out.lockout_quests[#out.lockout_quests + 1] = { quest_id = sorted[i] } end
    end

    local d = PerChar(dv.characters, guid)
    if d then
        stamp = MaxStamp(stamp, d.lastUpdate)
        out.delves_at = Int(d.readAt)
        local stashes = Int(d.gildedStashes)
        if stashes and stashes < 0 then stashes = nil end -- the PvE tab's marker for an unread count
        out.delves = { season = Int(dv.season), bountiful_done = Bool(d.bountifulComplete),
            cracked_keystone_done = Bool(d.crackedKeystoneComplete), nightmare_done = Bool(d.nightmareTaskComplete),
            purging_done = Bool(d.purgingVaultsComplete), nemesis_done = Bool(d.delveNemesisComplete),
            gilded_stashes = stashes, gilded_stashes_max = Int(d.gildedStashesMax),
            tormented_buff_active = Bool(d.tormentedSoulBuffActive), tormented_used_at = Int(d.tormentedSoulUsedAt) }
    end
    return out, Int(stamp)
end

function M.BuildCurrencies(g, guid)
    local cd = Tbl(g.currencyData) or {}
    local qty = PerChar(cd.currencies, guid)
    if not qty then return nil end
    local earned = PerChar(cd.totalEarned, guid) or {}
    local weekly = PerChar(cd.weeklyEarnedThisWeek, guid) or {}
    local isStale = ns.CurrencyCache and ns.CurrencyCache.IsWeeklyProgressStaleForChar
    local rows = M.Array()
    local ids = NumericKeys(qty)
    for i = 1, #ids do
        local q = Int(MapGet(qty, ids[i]))
        if q then
            local earnedNow, weeklyNow = Int(MapGet(earned, ids[i])), Int(MapGet(weekly, ids[i]))
            -- Weekly currencies: both amounts belong to the week they were read in.
            if weeklyNow and isStale and isStale(cd, guid, ids[i]) then earnedNow, weeklyNow = 0, 0 end
            rows[#rows + 1] = { currency_id = ids[i], quantity = q,
                total_earned = earnedNow, weekly_earned = weeklyNow }
        end
    end
    return { rows = rows }
end

---Parse enchant, gems and bonus ids from an item link. Format (warcraft.wiki.gg/wiki/ItemLink,
---2026-12-21): item:itemID:enchantID:gem1:gem2:gem3:gem4:suffix:unique:linkLevel:spec:
---modifiersMask:itemContext:numBonusIDs:bonus1... (field 13 = count); empty fields are empty strings.
function M.ParseItemLink(link)
    if type(link) ~= "string" or IsSecret(link) then return nil end
    local body = link:match("item:([%-%d:]+)")
    if not body then return nil end
    local f, n = {}, 0
    for part in (body .. ":"):gmatch("([^:]*):") do
        n = n + 1
        f[n] = part
    end
    local enchant = tonumber(f[2] or "")
    if enchant == 0 then enchant = nil end
    local gems = {}
    for i = 3, 6 do
        local gem = tonumber(f[i] or "")
        if gem and gem > 0 then gems[#gems + 1] = format("%d", gem) end
    end
    local bonuses = {}
    local nb = tonumber(f[13] or "")
    if nb and nb > 0 then
        for i = 14, 13 + nb do
            local b = tonumber(f[i] or "")
            if b then bonuses[#bonuses + 1] = format("%d", b) end
        end
    end
    return enchant, (#gems > 0) and tconcat(gems, ",") or nil, (#bonuses > 0) and tconcat(bonuses, ",") or nil
end

local PRIMARY_KEYS = { "STR", "AGI", "STA", "INT" }
local SECONDARY_KEYS = { "CRIT", "HASTE", "MASTERY", "VERS" }

--- Attributes as DataService last read them. The companion shows them when Battle.net does not
--- answer for the character or is not linked.
function M.BuildStats(row)
    local stats = Tbl(row.stats)
    if not stats then return nil end
    local rows = M.Array()
    local function add(key, v)
        if v then rows[#rows + 1] = { stat_key = key, value = v } end
    end
    local prim, sec, ext = Tbl(stats.primary) or {}, Tbl(stats.secondary) or {}, Tbl(stats.extended) or {}
    for i = 1, 4 do
        add(PRIMARY_KEYS[i], Num(MapGet(prim, i)))
        local s = Tbl(sec[i]) or {}
        add(SECONDARY_KEYS[i], Num(s.rating))
        add(SECONDARY_KEYS[i] .. "_PCT", Num(s.pct))
    end
    for i = 1, #ext do
        local e = Tbl(ext[i]) or {}
        local key = Str(e.key)
        if key and key:find("^[%u_]+$") then add((e.kind == "pct") and (key .. "_PCT") or key, Num(e.value)) end
    end
    SortBy(rows, "stat_key")
    return { rows = rows }
end

---@param withItemInfo boolean|nil add item_name and icon_id: the companion's item list is Retail's
---@return table|nil data, number|nil dataAt
function M.BuildGear(g, guid, withItemInfo)
    local gd = PerChar(g.gearData, guid)
    if not gd then return nil end
    local slots = Tbl(gd.slots) or {}
    local marks = Tbl(gd.watermarks) or {}
    local rows = M.Array()
    local ids = NumericKeys(slots)
    for i = 1, #ids do
        local s = Tbl(MapGet(slots, ids[i]))
        if s and ids[i] >= 1 and ids[i] <= 19 then
            local enchant, gems, bonuses = M.ParseItemLink(s.itemLink)
            local mark = MapGet(marks, ids[i])
            if ns.Gear_ApplyLinkTrack then
                -- The link outranks a track an older scan stored. Corrected on a copy: an export writes nothing.
                local row = {}
                for k, v in pairs(s) do row[k] = v end
                ns.Gear_ApplyLinkTrack(row)
                s = row
            end
            rows[#rows + 1] = { slot_id = ids[i], item_id = Int(s.itemID), item_level = Int(s.itemLevel),
                quality = Int(s.quality), enchant_id = enchant, gem_ids = gems, bonus_ids = bonuses,
                missing_enchant = (s.isEnchantable and not (s.hasEnchant or enchant)) and 1 or 0,
                missing_gem = s.isMissingGem and 1 or 0, sockets = Int(s.socketCount),
                upgrade_track = Str(s.upgradeTrack), upgrade_cur = Int(s.currUpgrade), upgrade_max = Int(s.maxUpgrade),
                is_crafted = s.isCrafted and 1 or 0,
                item_name = withItemInfo and M.ItemName(s.itemLink) or nil,
                icon_id = withItemInfo and M.ItemIcon(Int(s.itemID)) or nil,
                watermark_ilvl = (type(mark) == "table") and Int(mark.itemLevel or mark.ilvl) or Int(mark) }
        end
    end
    return { rows = rows }, Int(gd.lastScan)
end

---@return table|nil data, number|nil dataAt
function M.BuildPvP(g, guid)
    local prog = PerChar(g.pvpProgress, guid)
    local matches = PerChar(g.pvpMatches, guid)
    if not prog and not matches then return nil end
    prog, matches = prog or {}, matches or {}
    local honor = Tbl(prog.honor) or {}
    local ladder = Tbl(prog.rankLadder) or {}
    local conquest = Tbl(prog.conquest) or {}
    local out = {
        pvp = { season = Int(prog.seasonNumber), honor_level = Int(honor.level), honor_current = Int(honor.current),
            honor_max = Int(honor.max), rated_updated_at = Int(prog.ratedUpdated),
            conquest = Int(conquest.amount), conquest_earned = Int(conquest.earned),
            conquest_cap = Int(conquest.cap), conquest_at = Int(conquest.at),
            rank = Int(ladder.rank), rank_earned = Int(ladder.earned), rank_threshold = Int(ladder.threshold),
            lifetime_hk = Int(ladder.lifetimeHK), highest_rank = Int(ladder.highestRank) },
        brackets = M.Array(), mode_totals = M.Array(), matches = M.Array(),
    }
    local brackets = Tbl(prog.brackets) or {}
    local bnames = {}
    for b in pairs(brackets) do
        if type(b) == "string" and not IsSecret(b) then bnames[#bnames + 1] = b end
    end
    tsort(bnames)
    for i = 1, #bnames do
        local b = Tbl(brackets[bnames[i]])
        if b then
            out.brackets[#out.brackets + 1] = { bracket = bnames[i], updated_at = Int(b.updatedAt), rating = Int(b.rating),
                season_best = Int(b.seasonBest), weekly_best = Int(b.weeklyBest),
                season_played = Int(b.seasonPlayed), season_won = Int(b.seasonWon),
                weekly_played = Int(b.weeklyPlayed), weekly_won = Int(b.weeklyWon), tier = Int(b.tier),
                rounds_season_played = Int(b.roundsSeasonPlayed), rounds_season_won = Int(b.roundsSeasonWon),
                rounds_weekly_played = Int(b.roundsWeeklyPlayed), rounds_weekly_won = Int(b.roundsWeeklyWon) }
        end
    end
    local life = Tbl(matches.lifetime) or {}
    local modes = {}
    for m in pairs(life) do
        if type(m) == "string" and not IsSecret(m) then modes[#modes + 1] = m end
    end
    tsort(modes)
    for i = 1, #modes do
        local l = Tbl(life[modes[i]])
        if l then
            out.mode_totals[#out.mode_totals + 1] = { mode = modes[i], played = Int(l.played) or 0, won = Int(l.won) or 0 }
        end
    end
    -- recent[] is newest first; seq separates matches that ended in the same second.
    local recent = Tbl(matches.recent) or {}
    local lastEnd, seq = nil, 0
    for i = #recent, 1, -1 do
        local m = Tbl(recent[i])
        local ended = m and Int(m.endedAt)
        if ended then
            if ended == lastEnd then seq = seq + 1 else seq = 0 end
            lastEnd = ended
            local sc = Tbl(m.score) or {}
            out.matches[#out.matches + 1] = { ended_at = ended, seq = seq, mode = Str(m.mode),
                rated = Bool(m.rated) or 0, outcome = Str(m.outcome), duration_s = Int(m.duration),
                rating_change = Int(m.ratingChange), map_name = Str(m.mapName),
                killing_blows = Int(sc.killingBlows), deaths = Int(sc.deaths), damage_done = Int(sc.damageDone),
                healing_done = Int(sc.healingDone), honor_gained = Int(sc.honorGained),
                prematch_mmr = Int(sc.prematchMMR), mmr_change = Int(sc.mmrChange),
                postmatch_mmr = Int(sc.postmatchMMR), talent_spec = Str(sc.talentSpec) }
        end
    end
    return out, Int(MaxStamp(prog.lastUpdated, prog.ratedUpdated))
end

function M.BuildCharacterTries(g, guid)
    local snap = PerChar(g.statisticSnapshots, guid)
    if not snap then return nil end
    local keys = {}
    for k in pairs(snap) do
        if (type(k) == "string" or type(k) == "number") and not IsSecret(k) then keys[#keys + 1] = tostring(k) end
    end
    tsort(keys)
    local rows = M.Array()
    for i = 1, #keys do
        local v = snap[keys[i]]
        if v == nil then v = snap[tonumber(keys[i])] end
        local kills = Int(v)
        if kills then rows[#rows + 1] = { try_key = keys[i], kills = kills } end
    end
    return { rows = rows }
end

-- ---------------------------------------------------------------------------
-- Assembly
-- ---------------------------------------------------------------------------

---Resolve data_at for a shared part (never goes backwards for this device):
---  first export / format change: writer stamp, else the previous value, else 0 (unknown age,
---    so stale data from this device cannot overwrite newer server data);
---  unchanged content: max(previous, writer stamp);
---  changed content: the writer stamp if it is newer than the previous data_at, else `now`
---    (some sources of a part have no stamp, e.g. pvp matches or the reset anchor).
function M.ResolveDataAt(prev, sameFormat, json, writerStamp, now)
    local w = Num(writerStamp)
    if w and w <= 0 then w = nil end
    if w and w > now then w = now end
    local prevAt = (type(prev) == "table") and Int(prev.data_at) or nil
    if not prevAt or not sameFormat then
        return MaxStamp(w, prevAt) or 0
    end
    if prev.json == json then
        return MaxStamp(w, prevAt)
    end
    if w and w > prevAt then return w end
    return now
end

---Build every part. Returns the new saved table (does not write it).
---@param g table db.global
---@param prevDB table|nil previous WarbandNexusCompanionDB
---@param now number epoch seconds
---@param env table { flavor, addon_version, region, locale }
function M.BuildSnapshot(g, prevDB, now, env)
    prevDB = Tbl(prevDB) or {}
    local prevParts = Tbl(prevDB.parts) or {}
    local sameFormat = (prevDB.format == M.FORMAT_VERSION)
    local parts = {}

    -- `observedAt` (character parts): the last moment the game client could have read this
    -- character. A character that is not the one logging out cannot have newer data than its last
    -- visit, whatever changed in the export format; a later data_at would let an old computer
    -- overwrite newer data on the server (2026-12-22: 77-day-old characters were stamped "now").
    local function put(scope, section, data, writerStamp, deviceLocal, observedAt)
        if data == nil then return end
        local json = M.Encode(data)
        if not json then return end
        local key = scope .. "|" .. section
        local dataAt
        if deviceLocal then
            dataAt = now
        else
            dataAt = M.ResolveDataAt(prevParts[key], sameFormat, json, writerStamp, now)
            if observedAt and dataAt > observedAt then dataAt = observedAt end
        end
        parts[key] = { data_at = dataAt, json = json }
    end

    local guids = M.CollectCharacterKeys(g)
    put(ACCOUNT_SCOPE, "roster", M.BuildRoster(g, guids), nil, true)
    local state, stateAt = M.BuildState(g)
    put(ACCOUNT_SCOPE, "state", state, stateAt)
    local repData = Tbl(g.reputationData) or {}
    local accRep, accRepAt = M.BuildReputations(repData.accountWide)
    put(ACCOUNT_SCOPE, "reputation", accRep, accRepAt)
    -- Collections: Forever only. Retail collections come from the Battle.net Profile API (companion
    -- docs/DATA-SOURCES.md, 2026-12-21). Writer stamp: the last full collection scan; a newer change
    -- without a new scan still gets `now` (ResolveDataAt never moves data_at back).
    if env.flavor ~= "retail" then
        put(ACCOUNT_SCOPE, "collections", M.BuildCollections(g), Int((Tbl(g.collectionStore) or {}).lastBuilt))
    end
    -- Game catalog facts the Blizzard API lacks (mount -> icon file ID). Read live
    -- at logout (env.catalog); unchanged content keeps its data_at, so it is resent only on a patch.
    put(ACCOUNT_SCOPE, "catalog", env.catalog)
    put(ACCOUNT_SCOPE, "tries", M.BuildAccountTries(g), nil, true)
    put(ACCOUNT_SCOPE, "plans", M.BuildPlans(g, env.sourceDB), nil, true)

    local repChars = Tbl(repData.characters) or {}
    for i = 1, #guids do
        local guid = guids[i]
        local row = g.characters[guid]
        -- Untracked characters appear only in the roster (SNAPSHOT.md).
        if row.isTracked == true then
            local seen = (guid == env.player_guid) and now or Int(row.lastSeen) or 0
            local function putChar(section, data, writerStamp) put(guid, section, data, writerStamp, false, seen) end
            putChar("character", M.BuildCharacter(row), Int(row.lastSeen))
            local prof, profAt = M.BuildProfessions(row)
            putChar("professions", prof, profAt)
            local weekly, weeklyAt = M.BuildWeekly(g, guid)
            putChar("weekly", weekly, weeklyAt)
            putChar("currencies", M.BuildCurrencies(g, guid))
            local gear, gearAt = M.BuildGear(g, guid, env.flavor ~= "retail")
            putChar("gear", gear, gearAt)
            putChar("stats", M.BuildStats(row))
            if Tbl(repChars[guid]) then
                local rep, repAt = M.BuildReputations(repChars[guid])
                putChar("reputation", rep, repAt)
            end
            local pvp, pvpAt = M.BuildPvP(g, guid)
            putChar("pvp", pvp, pvpAt)
            putChar("tries", M.BuildCharacterTries(g, guid))
        end
    end

    return {
        format = M.FORMAT_VERSION,
        schema_version = M.SCHEMA_VERSION,
        exported_at = now,
        flavor = env.flavor,
        addon_version = env.addon_version,
        region = env.region,
        locale = env.locale,
        parts = parts,
    }
end

---The companion's name for this client; nil for one the addon has no port for (Classic Era, TBC,
---MoP). WOW_PROJECT_ID is 1 on Retail (WOW_PROJECT_MAINLINE, warcraft.wiki.gg, 2026-12-24).
function M.CurrentFlavor()
    local C = ns.Constants
    if C and C.IS_FOREVER_BUILD then return "forever" end
    if type(WOW_PROJECT_ID) == "number" and WOW_PROJECT_ID ~= 1 then return nil end
    return "retail"
end

function M.CurrentEnv()
    local C = ns.Constants
    local env = {
        flavor = M.CurrentFlavor(),
        addon_version = ns.ADDON_VERSION or (C and C.ADDON_VERSION),
    }
    if GetCurrentRegion then
        local ok, r = pcall(GetCurrentRegion)
        if ok then env.region = Int(r) end
    end
    if GetLocale then
        local ok, l = pcall(GetLocale)
        if ok then env.locale = Str(l) end
    end
    return env
end

---Mount -> icon file ID from the mount journal (C_MountJournal.GetMountIDs + GetMountInfoByID,
---whose 3rd return is the icon: warcraft.wiki.gg, 2026-12-21). Game data, the same for every player:
---the companion confirms it across users (SCHEMA A10). Blizzard's render host serves icons by this
---ID, so no other icon source is needed; the Game Data API has no icon for mounts.
---@param getIDs fun(): number[]
---@param getInfo fun(mountID: number): any
---@return table|nil { mount_icons = { { mount_id, icon_id }, ... } } sorted by mount_id
function M.BuildMountIconCatalog(getIDs, getInfo)
    local okIDs, ids = pcall(getIDs)
    if not okIDs or type(ids) ~= "table" then return nil end
    local rows = M.Array()
    for i = 1, #ids do
        local mountID = Int(ids[i])
        if mountID then
            local ok, _, _, icon = pcall(getInfo, mountID)
            icon = ok and Int(icon) or nil
            if icon and icon > 0 then rows[#rows + 1] = { mount_id = mountID, icon_id = icon } end
        end
    end
    if #rows == 0 then return nil end
    SortBy(rows, "mount_id")
    return { mount_icons = rows }
end

---Store which lockout quests (CollectibleSourceDB.lockoutQuests: rare/drop "already tried this
---reset" flags) the logged-in character has done, so the companion can show it per character.
---@param g table db.global
---@param guid string the logged-in character's GUID
---@param lockoutQuests table [npcID] = questID | { questID, ... }
---@param isDone fun(questID: number): boolean
---@param now number
function M.CaptureLockoutQuests(g, guid, lockoutQuests, isDone, now)
    local row = Tbl(Tbl(g.characters) and g.characters[guid])
    if not row or type(lockoutQuests) ~= "table" then return end
    local seen, ids = {}, {}
    for _, q in pairs(lockoutQuests) do
        local list = (type(q) == "table") and q or { q }
        for i = 1, #list do
            local id = Int(list[i])
            if id and not seen[id] then
                seen[id] = true
                local ok, done = pcall(isDone, id)
                if ok and done == true then ids[#ids + 1] = id end
            end
        end
    end
    row.lockoutQuests = { at = now, ids = ids }
end

---Opt-in: only players who run the desktop companion need the snapshot. (2026-12-23)
function WarbandNexus:IsCompanionExportEnabled()
    local g = self.db and self.db.global
    return type(g) == "table" and g.companionExportEnabled == true
end

---Settings delegate. Turning it off removes the saved snapshot too.
function WarbandNexus:SetCompanionExportEnabled(enabled)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    g.companionExportEnabled = enabled == true
    if not g.companionExportEnabled then _G.WarbandNexusCompanionDB = nil end
end

---Logout hook (Core.lua OnPlayerLogout). Errors are contained so the rest of the logout chain runs.
function WarbandNexus:ExportCompanionSnapshotOnLogout()
    local db = self.db
    if not db or type(db.global) ~= "table" then return end
    if not self:IsCompanionExportEnabled() then
        _G.WarbandNexusCompanionDB = nil
        return
    end
    -- Loaded by force on another client: its characters must not be sent as Retail ones.
    if not M.CurrentFlavor() then return end
    local now = (GetServerTime and GetServerTime()) or time()
    -- Lockout quests of the character logging out (the quest API only answers for the player).
    local srcDB = ns.CollectibleSourceDB
    if srcDB and srcDB.lockoutQuests and UnitGUID and C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        pcall(M.CaptureLockoutQuests, db.global, UnitGUID("player"), srcDB.lockoutQuests, C_QuestLog.IsQuestFlaggedCompleted, now)
    end
    -- Fresh warband gold for the export; a failed read or an unconfirmed 0 keeps the last amount.
    if ns.Utilities and ns.Utilities.GetWarbandBankMoney then pcall(ns.Utilities.GetWarbandBankMoney, ns.Utilities) end
    local env = M.CurrentEnv()
    env.player_guid = UnitGUID and Str(UnitGUID("player")) or nil
    env.sourceDB = ns.CollectibleSourceDB -- read-only lookups for plan drop info; never serialized
    if env.flavor == "retail" and C_MountJournal and C_MountJournal.GetMountIDs and C_MountJournal.GetMountInfoByID then
        env.catalog = M.BuildMountIconCatalog(C_MountJournal.GetMountIDs, C_MountJournal.GetMountInfoByID)
    end
    local ok, snapshot = pcall(M.BuildSnapshot, db.global, _G.WarbandNexusCompanionDB, now, env)
    if ok and type(snapshot) == "table" then
        _G.WarbandNexusCompanionDB = snapshot -- a new table, so an older error mark is gone
        return
    end
    M.MarkFailedExport(now, snapshot)
    if ns.DebugPrint then
        ns.DebugPrint("|cffff6600[WN Export]|r companion snapshot failed: " .. tostring(snapshot))
    end
end
