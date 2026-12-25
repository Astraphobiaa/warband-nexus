--[[
    Warband Nexus - Utilities
    Common helper functions to eliminate code duplication
]]

local ADDON_NAME, ns = ...

---@class Utilities
local Utilities = {}
ns.Utilities = Utilities

-- CHARACTER IDENTIFICATION (GUID-first subsidiary storage)
--
--   GetCharacterKey(name, realm)           DISPLAY + legacy migration ONLY (Name-Realm).
--                                          Never use for subsidiary cache WRITE/READ after login.
--   GetCharacterStorageKey(addon)          Live-session WRITE key (GUID via SafeGuid; Name-Realm
--                                          only when GUID secret/unavailable).
--   GetSubsidiaryStorageKey(addon, key?)   Thin entry for subsidiary tables (delegates to
--                                          CharacterService:ResolveSubsidiaryCharacterKey).
--   ResolveCharacterRowKey(charData)       Offline row -> storage key (guid or name+realm).
--   GetCanonicalCharacterKey(inbound)      Inbound selector/prefs -> storage key.
--   CharacterService:
--     ResolveCharactersTableKey(addon)     db.global.characters[*] index for logged-in player.
--     ResolveSubsidiaryCharacterKey(addon)   currency/gear/PvE/itemStorage/reputation buckets.
--
-- Post-migration (`guidOnlySubsidiaryV1`): subsidiary READ paths skip Name-Realm alias bridges.

--- Split a stored "Name-Realm" key using only the **first** hyphen.
--- Realms may contain hyphens (e.g. Azjol-Nerub); player names do not use `-` in WoW.
--- Greedy patterns like "^(.+)%-(.+)$" mis-parse as Name=Player-Azjol, Realm=Nerub.
---@param charKey string|nil
---@return string|nil namePart Space-stripped name prefix
---@return string|nil realmPart Space-stripped realm suffix (may include hyphens, apostrophes)
function Utilities:SplitCharacterKey(charKey)
    if issecretvalue and issecretvalue(charKey) then return nil, nil end
    if charKey == nil or charKey == "" then return nil, nil end
    -- WoW Forever: a GUID row key ("Player-6796-047E8C81") is not Name-Realm. Splitting it stored
    -- name "Player" / realm "6796-047E8C81" on a new character whose full save had not run yet,
    -- and the stub/tracking paths never overwrote that "present" name (2026-11-23).
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD and tostring(charKey):sub(1, 7) == "Player-" then
        return nil, nil
    end
    local name, realm = tostring(charKey):match("^([^-]+)%-(.+)$")
    if not name or not realm then return nil, nil end
    return name:gsub("%s+", ""), realm:gsub("%s+", "")
end

--- WoW Forever: true when a row's name/realm are the two halves of its own GUID key -- the values
--- SplitCharacterKey wrote before it refused GUID keys. Write paths treat such a row as nameless.
---@param charKey string|nil characters-table key
---@param row table|nil characters row
---@return boolean
function Utilities:IsGuidKeySplitArtifact(charKey, row)
    if type(row) ~= "table" or type(charKey) ~= "string" then return false end
    if issecretvalue and issecretvalue(charKey) then return false end
    local name, realm = row.name, row.realm
    if type(name) ~= "string" or type(realm) ~= "string" then return false end
    if issecretvalue and (issecretvalue(name) or issecretvalue(realm)) then return false end
    -- Exact halves only: a real character named "Player" keeps its row.
    return name == "Player" and ("Player-" .. realm) == charKey
end

--[[
    Live realm for identity rows. WoW Forever has realms whose name APIs answer "" for the whole
    session: GetRealmName() == "" and GetNormalizedRealmName() == "" (canli dogrulandi 2026-11-23,
    /wn caps api on Player-6939-*, Interface 16001), while older characters on
    CAMWOWEU4Realm5PvE answer normally. "" is the true answer there and is stored as-is: no realm
    is invented. Rows on such a realm are identified by GUID only (GetCharacterKey returns nil).
    Returns nil when the realm is not readable (secret, API missing, or "" outside Forever).
]]
---@return string|nil
function Utilities:GetLiveRealmName()
    local norm = GetNormalizedRealmName and GetNormalizedRealmName()
    if type(norm) == "string" and not (issecretvalue and issecretvalue(norm)) and norm ~= "" then
        return norm
    end
    local raw = GetRealmName and GetRealmName()
    if type(raw) ~= "string" or (issecretvalue and issecretvalue(raw)) then return nil end
    if raw ~= "" then return (raw:gsub("%s+", "")) end
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD then return "" end
    return nil
end

--- Realm to persist on a save. When the live answer is "" (WoW Forever nameless realm), keep the
--- realm the client DID name on an earlier session instead of erasing it: Player-6939-00649B7A
--- stored "CAMWOWEU4Realm5PvE" on 2026-11-11 and the same server answers "" on 2026-11-23. A row
--- that never had a real realm (or holds the GUID-split artifact) stays "".
---@param liveRealm string|nil GetLiveRealmName() result
---@param charKey string|nil characters-table key of the row
---@param row table|nil existing characters row
---@return string|nil
function Utilities:ResolvePersistedRealm(liveRealm, charKey, row)
    if liveRealm ~= "" then return liveRealm end
    if type(row) ~= "table" then return liveRealm end
    local stored = row.realm
    if type(stored) ~= "string" or (issecretvalue and issecretvalue(stored)) or stored == "" then
        return liveRealm
    end
    if self:IsGuidKeySplitArtifact(charKey, row) then return liveRealm end
    return stored
end

--- Name-Realm key (normalized, no spaces). **Display and legacy migration only** — not subsidiary storage.
--- When realm is omitted, prefers GetNormalizedRealmName() — same as DataService / SaveCurrentCharacterData.
---@param name string|nil Player name (defaults to current player)
---@param realm string|nil Realm name (defaults to current realm)
---@return string|nil Character key in "Name-Realm" format (e.g. "Superluminal-TwistingNether")
--[[
    WoW Forever: first names repeat on a realm ("Elementalist Vhorzen", "Elementalist Ashford"), so a
    character's Name-Realm identity is first name + SURNAME there (UnitName's 2nd value on Forever;
    rows store it as `surname`). Live calls (no name) add it; row callers pass `row.surname`. Retail
    has no surname, so its keys are unchanged.
]]
function Utilities:GetCharacterKey(name, realm, surname)
    local isForever = ns.Constants and ns.Constants.IS_FOREVER_BUILD
    if name == nil then
        local liveName, second = UnitName("player")
        name = liveName
        if isForever then surname = second end
    end
    if not name or (issecretvalue and issecretvalue(name)) then return nil end
    if isForever and type(surname) == "string" and not (issecretvalue and issecretvalue(surname)) and surname ~= "" then
        name = name .. surname
    end
    if not realm then
        realm = self:GetLiveRealmName() or ""
    end
    if not realm or (issecretvalue and issecretvalue(realm)) then return nil end
    -- WoW Forever nameless realm (GetLiveRealmName): no Name-Realm identity exists; GUID only.
    if realm == "" and isForever then return nil end
    
    -- Normalize key to prevent duplicates
    -- Remove spaces for consistent matching (e.g. "Twisting Nether" -> "TwistingNether")
    name = name:gsub("%s+", "")
    realm = realm:gsub("%s+", "")
    
    local key = name .. "-" .. realm
    return key
end

--- Canonical SavedVariables key for **current session** character rows and subsidiary storage (currency, PvE, items, …).
--- Prefer **player UnitGUID** when `SafeGuid("player")` returns a non-secret string (stable across renames).
--- Fallback: normalized `GetCharacterKey()` when GUID is unavailable or secret (Midnight secure contexts).
--- `addonOrNil` is reserved for callers that pass AceDB/addon; unused today (avoid coupling Utilities to AceDB).
--- Blizzard identity: two distinct characters never share one player GUID — merges key on guid equality only;
--- **do not** require name/realm to match for same-guid collapse (post-rename name drift is expected).
---@param addonOrNil any|nil Reserved (e.g. WarbandNexus); ignored.
---@return string|nil Storage key (guid string or Name-Realm)
function Utilities:GetCharacterStorageKey(addonOrNil)
    local _ = addonOrNil
    local g = self:SafeGuid("player")
    if g then return g end
    return self:GetCharacterKey()
end

--- True when subsidiary caches should use canonical GUID keys only (no Name-Realm read bridges).
--- Set by MigrationService after `subsidiaryOrphanRemapV1` + `subsidiaryAliasConsolidatedV1`.
---@param dbOrNil table|nil AceDB root; defaults to WarbandNexus.db
---@return boolean
function Utilities:IsGuidOnlySubsidiaryReads(dbOrNil)
    local db = dbOrNil
    if not db and ns.WarbandNexus and ns.WarbandNexus.db then
        db = ns.WarbandNexus.db
    end
    return db and db.global and db.global.guidOnlySubsidiaryV1 == true
end

--- Subsidiary cache I/O key: optional inbound row/key, else logged-in player.
---@param addonOrNil any|nil WarbandNexus (AceAddon)
---@param optionalRowOrKey table|string|nil Character row, roster key, or nil for session
---@return string|nil
function Utilities:GetSubsidiaryStorageKey(addonOrNil, optionalRowOrKey)
    if optionalRowOrKey ~= nil and optionalRowOrKey ~= "" then
        if type(optionalRowOrKey) == "table" then
            return self:ResolveCharacterRowKey(optionalRowOrKey)
        end
        return self:GetCanonicalCharacterKey(optionalRowOrKey) or optionalRowOrKey
    end
    local CS = ns.CharacterService
    if CS and CS.ResolveSubsidiaryCharacterKey and addonOrNil then
        local k = CS:ResolveSubsidiaryCharacterKey(addonOrNil, nil)
        if k and k ~= "" then return k end
    end
    return self:GetCharacterStorageKey(addonOrNil)
end

--- Offline-safe storage key for an existing **character row** (`db.global.characters[*]` value).
--- Uses stored `guid` when present and non-secret; otherwise normalized name+realm (legacy / never-logged-in rows).
--- When `guid` is nil or secret, name+realm is the only stable tie-break — never merge two rows on name alone if both have distinct guids.
---@param charData table Character row
---@return string|nil
function Utilities:ResolveCharacterRowKey(charData)
    if type(charData) ~= "table" then return nil end
    local g = charData.guid
    if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
        return g
    end
    return self:GetCharacterKey(charData.name, charData.realm, charData.surname)
end

-- Roster resolution index: guid / Name-Realm -> canonical storage key.
-- `GetCanonicalCharacterKey` is called O(rows x cache entries) per Vault badge sweep. Without an index
-- every key that is not a live `characters` table index rescans the whole roster (untracked rows drop
-- their `guid`, so their canonical key is Name-Realm while the row index stays a GUID) -> the scan runs
-- rows x rows x lookups times per sweep and trips the "script ran too long" watchdog.
local canonByGuid, canonByNameRealm
local canonMemo, canonMemoCount = nil, 0
local canonSource, canonBuiltAt = nil, 0
local CANON_INDEX_TTL = 5 -- seconds; explicit invalidation covers roster writes, TTL is the safety net
local CANON_MEMO_MAX = 500 -- inbound keys memoized per index generation (roster size is the practical bound)

--- Drop the cached roster index. Call after adding, removing, or re-keying `db.global.characters` rows.
function Utilities:InvalidateCharacterKeyIndex()
    canonByGuid, canonByNameRealm = nil, nil
    canonMemo, canonMemoCount = nil, 0
    canonSource, canonBuiltAt = nil, 0
end

--- Build (or reuse) the roster index for `chars`. One O(rows) pass replaces the per-key linear scans.
---@return table|nil byGuid
---@return table|nil byNameRealm
local function GetRosterIndex(self, chars)
    if type(chars) ~= "table" then return nil, nil end
    local now = (GetTime and GetTime()) or 0
    if canonByGuid and canonSource == chars and (now - canonBuiltAt) < CANON_INDEX_TTL then
        return canonByGuid, canonByNameRealm
    end
    -- byNameRealm[nr] = false when rows with DIFFERENT guids share a Name-Realm (WoW Forever first
    -- names repeat on a realm): ambiguous, so a Name-Realm lookup must not pick one of them.
    local byGuid, byNameRealm, guidOfNameRealm = {}, {}, {}
    for _, row in pairs(chars) do
        if type(row) == "table" then
            local rowKey = self:ResolveCharacterRowKey(row)
            if rowKey then
                local g = row.guid
                if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
                    if byGuid[g] == nil then byGuid[g] = rowKey end
                end
                local rn, rr = row.name, row.realm
                if rn and rr and not (issecretvalue and issecretvalue(rn)) and not (issecretvalue and issecretvalue(rr)) then
                    local nr = self:GetCharacterKey(rn, rr, row.surname)
                    local rg = (type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "") and g or rowKey
                    if nr then
                        if byNameRealm[nr] == nil then
                            byNameRealm[nr] = rowKey
                            guidOfNameRealm[nr] = rg
                        elseif byNameRealm[nr] and guidOfNameRealm[nr] ~= rg then
                            byNameRealm[nr] = false
                        end
                    end
                end
            end
        end
    end
    canonByGuid, canonByNameRealm = byGuid, byNameRealm
    canonMemo, canonMemoCount = {}, 0
    canonSource, canonBuiltAt = chars, now
    return byGuid, byNameRealm
end

--- Slow path of `GetCanonicalCharacterKey`: the inbound key is not a live `characters` index.
--- Results are memoized by the caller for the lifetime of the roster index.
local function ResolveNonIndexedCharacterKey(self, charKey, chars)
    -- Stale selector/prefs may hold a guid string not yet loaded as an index (or typo): resolve via row.guid.
    if type(charKey) == "string" and charKey:sub(1, 7) == "Player-" and chars then
        local byGuid = GetRosterIndex(self, chars)
        local hit = byGuid and byGuid[charKey]
        if hit then return hit end
        return charKey
    end
    -- Live session: after guid migration, `Name-Realm` may not exist as a table index — map to storage key.
    -- Not when that Name-Realm is shared by another character (ambiguous): it may be the alt's.
    local liveStore = self:GetCharacterStorageKey()
    if liveStore and chars and chars[liveStore] then
        local n, r = self:SplitCharacterKey(tostring(charKey))
        if n and r then
            local incomingLegacy = self:GetCharacterKey(n, r)
            local sessionLegacy = self:GetCharacterKey()
            if incomingLegacy and sessionLegacy and incomingLegacy == sessionLegacy then
                local _, byNR = GetRosterIndex(self, chars)
                if not (byNR and byNR[incomingLegacy] == false) then
                    return liveStore
                end
            end
        end
    end

    -- Offline / migrated SV: row index is guid but UI/prefs still pass Name-Realm — match saved name+realm to real storage key.
    local name, realm = self:SplitCharacterKey(tostring(charKey))
    if name and realm and chars then
        local want = self:GetCharacterKey(name, realm)
        if want then
            local _, byNameRealm = GetRosterIndex(self, chars)
            local hit = byNameRealm and byNameRealm[want]
            if hit then return hit end  -- false = ambiguous (shared by two characters): no guess
            return want
        end
        return self:GetCharacterKey(name, realm)
    end

    -- gsub returns (string, count) — bind first, so callers never receive the stray second value.
    local stripped = tostring(charKey):gsub("%s+", "")
    return stripped
end

--- Resolve any character key to the canonical **storage** key used for subsidiary tables (same rules as `ResolveCharacterRowKey`).
--- Use when passing a key from UI or stored data into services (currency, gear, PvE cache, etc.).
---@param charKey string Key from db.characters or UI (may be guid, Name-Realm, or spaced legacy)
---@return string|nil Canonical storage key
function Utilities:GetCanonicalCharacterKey(charKey)
    -- Never return a secret string: callers often do `GetCanonicalCharacterKey(k) or k` and would
    -- reintroduce the secret for downstream strsplit / equality / table indexing (ADDON_ACTION_FORBIDDEN).
    -- Checked before the nil / "" compare, which errors on a secret (2026-10-22).
    if issecretvalue and issecretvalue(charKey) then return nil end
    if charKey == nil or charKey == "" then return charKey end
    local db = ns.WarbandNexus and ns.WarbandNexus.db and ns.WarbandNexus.db.global
    local chars = db and db.characters
    local charData = chars and chars[charKey]
    if type(charData) == "table" then
        return self:ResolveCharacterRowKey(charData)
    end
    if type(charKey) ~= "string" or type(chars) ~= "table" then
        return ResolveNonIndexedCharacterKey(self, charKey, chars)
    end
    -- Untracked rows drop their `guid`, so their canonical key is Name-Realm while the row index stays a
    -- GUID: every lookup lands here. Memoize per index generation so cache sweeps stay O(1) per key.
    GetRosterIndex(self, chars)
    local cached = canonMemo and canonMemo[charKey]
    if cached ~= nil then return cached end
    local resolved = ResolveNonIndexedCharacterKey(self, charKey, chars)
    if resolved ~= nil and canonMemo and canonMemoCount < CANON_MEMO_MAX then
        canonMemo[charKey] = resolved
        canonMemoCount = canonMemoCount + 1
    end
    return resolved
end

--- Display-only: pretty-print API/normalized realm (e.g. "TwistingNether" -> "Twisting Nether").
--- Persisted `charData.realm` and keys stay as returned by GetNormalizedRealmName / UnitName -- do not rewrite storage.

--- Name as it should be PRINTED. On WoW Forever a character has a surname that UnitName hands
--- back as its second return value, so `charData.name` alone is half the name.
--- Storage keys are GUID-first and plans/legacy keys still use `name`, so nothing else changes.
function Utilities:GetCharacterDisplayName(char)
    if type(char) ~= "table" then return nil end
    local name = char.name
    if type(name) ~= "string" or name == "" then return nil end
    if not self:ShowsCharacterSurname() then return name end
    local surname = char.surname
    if type(surname) == "string" and surname ~= "" then
        return name .. " " .. surname
    end
    return name
end

--- Printed character name with a caller fallback -- the drop-in for display sites that used
--- `char.name or fallback`. Keys, lookups and migrations keep using `char.name`.
---@param char table|nil characters row
---@param fallback string|nil
---@return string|nil
--- Localized text with a WoW Forever variant: `key .. "_FOREVER"` on Forever when that key exists,
--- else `key`, else the fallback. For copy that names systems Forever does not have (Warband
--- Bank, Great Vault, Mythic+, rated brackets, concentration).
---@param key string
---@param fallback string
---@param foreverFallback string|nil
---@return string
function ns.L_GameType(key, fallback, foreverFallback)
    local L = ns.L
    local caps = ns.Capabilities
    -- rawget: ns.L answers a MISSING key with the key name itself (Core.lua metatable), which
    -- printed "EMPTY_PERSONAL_BANK_DESC_FOREVER" for a key that has no Forever variant.
    if caps and caps.IsForeverClient and caps.IsForeverClient() then
        local v = L and rawget(L, key .. "_FOREVER")
        if v then return v end
        if foreverFallback then return foreverFallback end
    end
    return (L and rawget(L, key)) or fallback
end

function ns.CharDisplayName(char, fallback)
    local printed = Utilities:GetCharacterDisplayName(char)
    if type(printed) == "string" and printed ~= "" then return printed end
    return fallback
end

--- Live player name as it should be PRINTED (UnitName's second value is the Forever surname;
--- on retail it is the realm, so it is only read where surnames exist).
---@return string|nil
function Utilities:GetLivePlayerDisplayName()
    local name, second = UnitName("player")
    if (issecretvalue and issecretvalue(name)) or type(name) ~= "string" or name == "" then return nil end
    local forever = ns.Capabilities and ns.Capabilities.IsForeverClient and ns.Capabilities.IsForeverClient()
    if forever and self:ShowsCharacterSurname() and not (issecretvalue and issecretvalue(second))
        and type(second) == "string" and second ~= "" then
        return name .. " " .. second
    end
    return name
end

--- Whether the second half of a Forever name is shown. One place decides it, so the roster, the
--- tooltips, the dialogs and the detail windows cannot drift apart.
---@return boolean
function Utilities:ShowsCharacterSurname()
    local addon = ns.WarbandNexus
    local profile = addon and addon.db and addon.db.profile
    return not profile or profile.showCharacterSurname ~= false
end

--[[
    Realm type label.

    No API reports whether a realm is PvP or PvE -- there is no GetServerType and no realm field
    on any C_ namespace, checked against the live 1.60.1 client. Forever does not need one: its
    realm names are internal ids that carry the type, e.g. "CAMWOWEU4Realm5PvE".
]]
function Utilities:GetRealmTypeLabel(realm)
    -- The documented answer first: C_GameRules.IsGameRuleActive is defined for the ruleset
    -- values (PvPRuleset / RPRuleset / HardcoreRuleset), so ask the client before parsing a name.
    local ruleset = ns.Capabilities and ns.Capabilities.GetRulesetLabel
        and ns.Capabilities:GetRulesetLabel()
    if ruleset then return ruleset end
    return self:GetRealmTypeLabelFromName(realm)
end

--- Realm type read from a stored realm NAME only ("CAMWOWEU4Realm5PvE" -> "PvE"), never from the
--- live client. For rows of characters that are not logged in: the live ruleset belongs to
--- whoever is online, and printing it on every row gave alts the wrong tag.
function Utilities:GetRealmTypeLabelFromName(realm)
    if issecretvalue and issecretvalue(realm) then return nil end
    if type(realm) ~= "string" or realm == "" then return nil end
    local upper = realm:upper()
    -- PvP first: a combined name like "PvPRP" is still a PvP realm.
    if upper:find("PVP", 1, true) then return "PvP" end
    if upper:find("PVE", 1, true) then return "PvE" end
    return nil
end

--- Display name for a realm. Every realm shown anywhere in the UI routes through here, so the
--- Forever behaviour lives here rather than in one tab: that internal id means nothing to a
--- player, and the type it encodes is the only part worth printing.
function Utilities:FormatRealmName(realm)
    if not realm or realm == "" then return "" end
    local forever = ns.Capabilities and ns.Capabilities.IsForeverClient
        and ns.Capabilities.IsForeverClient()
    if forever then
        local label = self:GetRealmTypeLabel(realm)
        if label then return label end
    end
    return (realm:gsub("(%l)(%u)", "%1 %2"))
end

--- Explicit name for "realm as the character list should print it"; the decision itself lives
--- in FormatRealmName so every other surface gets it too.
function Utilities:FormatRealmDisplay(realm)
    return self:FormatRealmName(realm)
end

--- Display label for the current logged-in character (collectible toasts / Recent obtains).
--- Uses the same realm normalization as GetCharacterKey; realm is shown with FormatRealmName spacing.
---@return string|nil "Name — Realm" style, or name-only, or nil if unavailable / secret
function Utilities:GetCurrentCharacterDisplayLabel()
    local name = self:GetLivePlayerDisplayName()
    if not name or (issecretvalue and issecretvalue(name)) or name == "" then return nil end
    local realm
    if GetNormalizedRealmName then
        local norm = GetNormalizedRealmName()
        if type(norm) == "string" and not (issecretvalue and issecretvalue(norm)) and norm ~= "" then
            realm = norm
        end
    end
    if not realm or realm == "" then
        if GetRealmName then
            local r = GetRealmName()
            if type(r) == "string" and not (issecretvalue and issecretvalue(r)) and r ~= "" then
                realm = r
            end
        end
    end
    if realm and realm ~= "" then
        local pretty = self:FormatRealmName(realm)
        if pretty and pretty ~= "" then
            return name .. " — " .. pretty
        end
        return name .. " — " .. realm
    end
    return name
end

-- MODULE CHECKS

--- Check if a module is enabled in settings
--- Eliminates 20+ duplicate checks across codebase
function Utilities:IsModuleEnabled(moduleName)
    local db = ns.WarbandNexus and ns.WarbandNexus.db
    if not db or not db.profile then return false end
    
    local modules = db.profile.modulesEnabled
    if not modules then return true end
    
    return modules[moduleName] ~= false
end

--- True when at least one of the given module keys is enabled (varargs; no table alloc).
--- Used to keep a shared producer running while any consumer module is on.
function Utilities:IsAnyModuleEnabled(...)
    local n = select("#", ...)
    for i = 1, n do
        local key = select(i, ...)
        if key and self:IsModuleEnabled(key) then
            return true
        end
    end
    return false
end

--- Vault / M+ / lockout producer gate: PvE tab, Plans (weekly vault plans), the always-on
--- VaultButton (profile.vaultButton.enabled) and the "Weekly Vault Ready" toast all consume
--- pveCache vault data.
function Utilities:IsPvEVaultConsumerEnabled()
    if self:IsAnyModuleEnabled("pve", "plans") then
        return true
    end
    local db = ns.WarbandNexus and ns.WarbandNexus.db
    local profile = db and db.profile
    local vb = profile and profile.vaultButton
    if vb and vb.enabled then
        return true
    end
    local notifs = profile and profile.notifications
    return (notifs and notifs.enabled and notifs.showVaultReminder ~= false) and true or false
end

-- MIDNIGHT 12.0 SECRET-VALUE GUARDS
-- WoW 12.0 (Midnight) can return "secret" values from secure APIs; using them
-- in string ops, comparisons, or as table keys causes ADDON_ACTION_FORBIDDEN.
-- Use these helpers before any such use. issecretvalue is nil pre-12.0.

local issecretvalue = issecretvalue

--- Safe string for display/indexing. Returns fallback if value is nil or secret.
function Utilities:SafeString(val, fallback)
    if issecretvalue and issecretvalue(val) then return fallback or "" end
    if val == nil then return fallback or "" end
    return tostring(val)
end

--- Safe number for comparisons/math. Returns fallback if value is secret or not a number.
function Utilities:SafeNumber(val, fallback)
    if issecretvalue and issecretvalue(val) then return fallback end
    if val == nil then return fallback end
    local n = tonumber(val)
    return (n ~= nil) and n or fallback
end

--- Safe boolean. Returns fallback if value is secret.
function Utilities:SafeBool(val, fallback)
    if issecretvalue and issecretvalue(val) then return fallback ~= nil and fallback or false end
    if val == nil then return fallback ~= nil and fallback or false end
    return not not val
end

--- Safe UnitGUID. Returns nil if GUID is secret (Midnight instanced content).
function Utilities:SafeGuid(unit)
    if not unit then return nil end
    local guid = UnitGUID(unit)
    if not guid then return nil end
    if issecretvalue and issecretvalue(guid) then return nil end
    return guid
end

--- Whether the current runtime has secret-value API (Midnight 12.0+).
function Utilities:HasSecretValueAPI()
    return issecretvalue ~= nil
end

--- Check if a value is secret; safe to call (no string/table ops on val).
function Utilities:IsSecretValue(val)
    -- issecretvalue(nil) is false, so no nil compare first (2026-10-22).
    return issecretvalue and issecretvalue(val) or false
end

--- Lowercase for search/sort when the string is safe to touch (never call `:lower()` on secret values).
function Utilities:SafeLower(s)
    -- 2026-10-22: secret check first; `s == ""` on a secret string errors.
    if issecretvalue and issecretvalue(s) then return "" end
    if s == nil or s == "" then return "" end
    if type(s) ~= "string" then
        if type(s) == "number" then
            return tostring(s):lower()
        end
        return ""
    end
    return s:lower()
end

--- Strip WoW inline formatting codes (textures, 8/6-digit colors, color reset,
--- hyperlink wrappers) from display text. Single canonical implementation — the
--- per-file copies this replaced drifted apart (one even matched 7 hex digits).
--- newlineMode "keep" converts |n to a real \n and clears residual |<letter>
--- escapes (multiline display, e.g. source text panels); by default |n passes
--- through untouched so parsers that split on it still can.
---@param text any
---@param newlineMode "keep"|nil
---@return string
function Utilities:StripFormattingCodes(text, newlineMode)
    if not text or type(text) ~= "string" then return "" end
    if issecretvalue and issecretvalue(text) then return "" end
    local s = text
    if newlineMode == "keep" then
        s = s:gsub("|n", "\n")
    end
    s = s:gsub("|T.-|t", "")
        :gsub("|c%x%x%x%x%x%x%x%x", "")
        :gsub("|c%x%x%x%x%x%x", "")
        :gsub("|r", "")
        :gsub("|H.-|h", "")
        :gsub("|h", "")
    if newlineMode == "keep" then
        s = s:gsub("|%a", "")
    end
    return s
end

-- Last balance this session confirmed: a PLAYER_MONEY read (any value) or a non-zero live read.
-- Bag gold cannot change while logged out, so a live 0 against a known non-zero balance is an
-- unready (login) or teardown (logout) read, not a real balance. On WoW Forever that 0 overwrote
-- every alt's saved gold at logout (Forever SV, 2026-12-07: lastKnownGold 5867, row gold 0).
local sessionMoneyCopper = nil

--- Record the balance from a PLAYER_MONEY read; the only source that may confirm a 0 balance.
---@param copper number
function Utilities:NoteSessionMoneyCopper(copper)
    local n = self:SafeNumber(copper, nil)
    if type(n) == "number" and n >= 0 then
        sessionMoneyCopper = math.floor(n)
    end
end

--- Current character bag gold in copper. GetMoney() may be secret (Midnight); uses SafeNumber.
--- A live 0 never replaces a known non-zero balance unless PLAYER_MONEY confirmed it.
function Utilities:GetLiveCharacterMoneyCopper(fallbackCopper)
    fallbackCopper = tonumber(fallbackCopper) or 0
    if not GetMoney then return sessionMoneyCopper or fallbackCopper end
    local n = self:SafeNumber(GetMoney(), nil)
    if type(n) ~= "number" then return sessionMoneyCopper or fallbackCopper end
    n = math.floor(n)
    if n <= 0 then
        if sessionMoneyCopper ~= nil then return sessionMoneyCopper end
        return (fallbackCopper > 0) and fallbackCopper or 0
    end
    sessionMoneyCopper = n
    return n
end

-- GOLD/CURRENCY HELPERS

--- Get character's total copper (calculated from gold/silver/copper breakdown), nil when the row
--- holds no money at all (never read). For readers that must tell "unknown" from "0 gold".
--- Prevents SavedVariables 32-bit overflow by using breakdown format
---@param charData table Character data from SavedVariables
---@return number|nil Total copper amount
function Utilities:GetKnownCharCopper(charData)
    if not charData then return nil end
    
    -- New format: gold/silver/copper breakdown (to avoid 32-bit SavedVariables overflow)
    if charData.gold or charData.silver or charData.copper then
        local gold = charData.gold or 0
        local silver = charData.silver or 0
        local copper = charData.copper or 0
        return (gold * 10000) + (silver * 100) + copper
    end
    
    -- Legacy fallback: old totalCopper field (if migration hasn't run yet)
    if charData.totalCopper then
        return charData.totalCopper
    end
    
    return nil
end

--- Same amount for sums and sorting, where unknown counts as 0.
---@param charData table Character data from SavedVariables
---@return number Total copper amount
function Utilities:GetCharTotalCopper(charData)
    return self:GetKnownCharCopper(charData) or 0
end

--- Get warband bank's total copper (calculated from gold/silver/copper breakdown)
--- Prevents SavedVariables 32-bit overflow by using breakdown format
---@param addon table|nil The WarbandNexus addon instance (optional)
---@param warbandData table|nil Warband bank data from SavedVariables (optional)
---@return number Total copper amount
function Utilities:GetWarbandBankTotalCopper(addon, warbandData)
    if not warbandData and addon then
        warbandData = addon.db and addon.db.global and addon.db.global.warbandBank
    end
    if not warbandData then return 0 end
    
    -- New format: gold/silver/copper breakdown
    if warbandData.gold or warbandData.silver or warbandData.copper then
        local gold = warbandData.gold or 0
        local silver = warbandData.silver or 0
        local copper = warbandData.copper or 0
        return (gold * 10000) + (silver * 100) + copper
    end
    
    -- Legacy fallback: old totalCopper field
    if warbandData.totalCopper then
        return warbandData.totalCopper
    end
    
    return 0
end

-- A 0 can be a read before the bank data is there, so it is saved only after the bank was opened or
-- ACCOUNT_MONEY fired this session (ExportService_Readings registers both). Otherwise it would replace the
-- last good amount here and on the companion server. (2026-12-24)
local warbandMoneyConfirmed = false

function Utilities:NoteWarbandMoneyEvent()
    warbandMoneyConfirmed = true
end

--- Get Warband Bank money from C_Bank API (TWW 11.0+)
--- Simple wrapper for C_Bank.FetchDepositedMoney (read-only)
function Utilities:GetWarbandBankMoney()
    -- TWW (11.0+) API for getting warband bank gold
    if C_Bank and C_Bank.FetchDepositedMoney and Enum and Enum.BankType and Enum.BankType.Account then
        local ok, accountMoney = pcall(C_Bank.FetchDepositedMoney, Enum.BankType.Account)
        if ok and type(accountMoney) == "number" and not (issecretvalue and issecretvalue(accountMoney)) then
            -- Persist every good read: the companion export (ExportService BuildState) sends the
            -- last known amount, so it survives a logout where the API is not answering.
            local wnDb = ns.WarbandNexus and ns.WarbandNexus.db
            local wb = wnDb and wnDb.global and wnDb.global.warbandBank
            if type(wb) == "table" and (accountMoney ~= 0 or warbandMoneyConfirmed) then
                wb.money = accountMoney
                -- Also for the same amount: of several WoW accounts with one bank the latest read counts.
                wb.moneyAt = (GetServerTime and GetServerTime()) or time()
            end
            return accountMoney
        end
    end
    return 0
end

-- BANK/BAG HELPERS

--- Check if a bag ID is a Warband bag
--- Uses the global WARBAND_BAGS table from namespace
function Utilities:IsWarbandBag(bagID)
    local wbBags = ns.WARBAND_BAGS
    for bi = 1, #wbBags do
        local warbandBagID = wbBags[bi]
        if bagID == warbandBagID then
            return true
        end
    end
    return false
end

--- Check if Warband bank is currently open
--- Uses event-based tracking combined with bag access verification
--- NOTE: Requires WarbandNexus addon instance for state tracking
function Utilities:IsWarbandBankOpen(addon)
    if not addon then return false end
    
    -- Primary method: Use tracked state from BANKFRAME events
    if addon.warbandBankIsOpen then
        return true
    end
    
    -- Secondary method: If bank event flag is set, verify we can access Warband bags
    if addon.bankIsOpen then
        local firstBagID = Enum.BagIndex.AccountBankTab_1
        if firstBagID then
            local numSlots = C_Container.GetContainerNumSlots(firstBagID)
            if numSlots and numSlots > 0 then
                -- We can access Warband bank, update flag
                addon.warbandBankIsOpen = true
                return true
            end
        end
    end
    
    -- Fallback: Direct bag access check (in case events were missed)
    local firstBagID = Enum.BagIndex.AccountBankTab_1
    if firstBagID then
        local numSlots = C_Container.GetContainerNumSlots(firstBagID)
        -- In TWW, purchased Warband Bank tabs have 98 slots
        -- Only return true if we also see the bank is truly accessible
        if numSlots and numSlots > 0 then
            addon.warbandBankIsOpen = true
            addon.bankIsOpen = true
            return true
        end
    end
    
    return false
end

-- ITEM HELPERS

-- Caged-pet display names resolved by GetItemDisplayName, by item ID (2026-10-22: every row paint
-- re-ran GetPetInfoByItemID and, on a miss, a full C_TooltipInfo scan + gsub parse). Only successes
-- are kept; a miss is retried after PET_NAME_RETRY_SEC (item / pet data may still be loading).
local petDisplayNameByItemID = {}
local petDisplayNameRetryAt = {}
-- Short: item data usually arrives within a frame or two, and the metadata-ready redraw must not
-- land inside the back-off window (2026-10-22).
local PET_NAME_RETRY_SEC = 1

--- Get display name for an item (handles caged pets)
--- Caged pets show "Pet Cage" in item name but have the real pet name in tooltip line 3
function Utilities:GetItemDisplayName(itemID, itemName, classID)
    -- If this is a caged pet (classID 17), try to get the pet name from tooltip
    if classID == 17 and itemID then
        local cached = petDisplayNameByItemID[itemID]
        if cached then
            return cached
        end
        local now = (GetTime and GetTime()) or 0
        local retryAt = petDisplayNameRetryAt[itemID]
        if not retryAt or now >= retryAt then
            local petName = self:GetPetNameFromTooltip(itemID)
            if petName then
                petDisplayNameByItemID[itemID] = petName
                petDisplayNameRetryAt[itemID] = nil
                return petName
            end
            petDisplayNameRetryAt[itemID] = now + PET_NAME_RETRY_SEC
        end
    end
    
    -- Fallback: Use item name
    return itemName or ((ns.L and ns.L["UNKNOWN"]) or UNKNOWN or "Unknown")
end

-- Tooltip lines that are never the pet name (GetPetNameFromTooltip line parse).
local PET_TOOLTIP_BAD_PATTERNS = {
    "^Battle Pet", "^BattlePet", "^Pet Cage", "^Kampfhaustier", "^Mascotte",
    "^Companion", "^Use:", "^Requires:", "Level %d",
    "^Poor", "^Common", "^Uncommon", "^Rare", "^Epic", "^Legendary", "^%d+$",
}

--- Extract pet name from item tooltip (locale-independent)
--- Used for caged pets where item name is "Pet Cage" but tooltip has the real pet name
function Utilities:GetPetNameFromTooltip(itemID)
    if not itemID then
        return nil
    end
    
    -- METHOD 1: Try C_PetJournal API first (most reliable)
    -- GetPetInfoByItemID returns: name, icon, petType, creatureID, sourceText, description,
    --   isWild, canBattle, tradeable, unique, obtainable, displayID, speciesID
    -- First return value is the pet name (string), speciesID is the 13th return.
    if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
        local petName = C_PetJournal.GetPetInfoByItemID(itemID)
        if type(petName) == "string" and not (issecretvalue and issecretvalue(petName)) and petName ~= "" then
            return petName
        end
    end
    
    -- METHOD 2: Tooltip parsing (fallback)
    if not C_TooltipInfo then
        return nil
    end
    
    local tooltipData = C_TooltipInfo.GetItemByID(itemID)
    if not tooltipData then
        return nil
    end
    
    -- METHOD 2A: CHECK battlePetName FIELD (TWW 11.0+ feature!)
    -- Surface args to expose all fields
    if TooltipUtil and TooltipUtil.SurfaceArgs then
        TooltipUtil.SurfaceArgs(tooltipData)
    end
    
    -- Check if battlePetName field exists (TWW API)
    if not (issecretvalue and issecretvalue(tooltipData.battlePetName)) and tooltipData.battlePetName and tooltipData.battlePetName ~= "" then
        return tooltipData.battlePetName
    end
    
    -- METHOD 2B: FALLBACK TO LINE PARSING
    if not tooltipData.lines then
        return nil
    end
    
    local knownBadPatterns = PET_TOOLTIP_BAD_PATTERNS
    
    -- Parse tooltip lines for pet name
    for i = 1, math.min(#tooltipData.lines, 8) do
        local line = tooltipData.lines[i]
        if line and line.leftText then
            local text = line.leftText
            if issecretvalue and issecretvalue(text) then
                -- Midnight 12.0+: secure tooltip lines can be secret values.
                -- Skip parsing to avoid ADDON_ACTION_FORBIDDEN from string ops.
                text = nil
            end
            if text then
            
            -- Clean color codes and formatting
            local cleanText = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|h", ""):gsub("|H", "")
            cleanText = cleanText:match("^%s*(.-)%s*$") or ""
            
            -- Check if this line is a valid pet name
            if #cleanText >= 3 and #cleanText <= 35 then
                local isBadLine = false
                
                -- Check against known bad patterns
                for pi = 1, #knownBadPatterns do
                    local pattern = knownBadPatterns[pi]
                    if cleanText:match(pattern) then
                        isBadLine = true
                        break
                    end
                end
                
                -- Additional checks: contains ":" or starts with digit
                if not isBadLine then
                    if cleanText:match(":") or cleanText:match("^%d") then
                        isBadLine = true
                    end
                end
                
                if not isBadLine then
                    return cleanText
                end
            end
            end
        end
    end

    return nil
end

--- nil-preserving field readers (Utilities:SafeString returns "" for nil, which reads truthy).
local function PetField(val, wantType)
    if issecretvalue and issecretvalue(val) then return nil end
    if val == nil then return nil end
    if type(val) ~= wantType then return nil end
    return val
end

local function BuildPetSpeciesInfo(name, icon, petType, creatureID, sourceText, description,
                                   isWild, canBattle, tradable, unique, obtainable, displayID)
    return {
        name = PetField(name, "string"),
        icon = PetField(icon, "number"),
        petType = PetField(petType, "number"),
        creatureID = PetField(creatureID, "number"),
        sourceText = PetField(sourceText, "string"),
        description = PetField(description, "string"),
        isWild = PetField(isWild, "boolean") or false,
        canBattle = PetField(canBattle, "boolean") or false,
        tradable = PetField(tradable, "boolean") or false,
        unique = PetField(unique, "boolean") or false,
        -- obtainable defaults true: only an explicit false should hide a species.
        obtainable = PetField(obtainable, "boolean") ~= false,
        displayID = PetField(displayID, "number"),
    }
end

--- Normalized battle-pet species info (name/icon/sourceText/obtainable...), or nil.
--- 12.1 ships C_PetJournal.GetPetInfoTableBySpeciesID, a struct return that survives Blizzard
--- reordering the positional list (12.0.5 already grew it from 11 to 12 values). Prefer the
--- table API; fall back to the legacy multi-return on older clients.
function Utilities:GetPetSpeciesInfo(speciesID)
    if not speciesID or not C_PetJournal then return nil end

    if C_PetJournal.GetPetInfoTableBySpeciesID then
        local ok, info = pcall(C_PetJournal.GetPetInfoTableBySpeciesID, speciesID)
        if ok and type(info) == "table" then
            return BuildPetSpeciesInfo(info.name, info.icon, info.petType, info.creatureID,
                info.sourceText, info.description, info.isWild, info.canBattle,
                info.tradable, info.unique, info.obtainable, info.displayID)
        end
    end

    if not C_PetJournal.GetPetInfoBySpeciesID then return nil end
    local ok, name, icon, petType, creatureID, sourceText, description,
        isWild, canBattle, tradable, unique, obtainable, displayID =
        pcall(C_PetJournal.GetPetInfoBySpeciesID, speciesID)
    if not ok then return nil end
    return BuildPetSpeciesInfo(name, icon, petType, creatureID, sourceText, description,
        isWild, canBattle, tradable, unique, obtainable, displayID)
end

-- BAG UTILITIES

-- GetBagFingerprint: REMOVED — Dead code, never called from any module.
-- ItemsCacheService uses hash-based change detection (GenerateItemHash) instead.
-- This function was iterating all bags 0-4 with GetContainerNumSlots + GetContainerItemInfo
-- per slot (~100+ API calls) and was redundant with the hash system.

-- TIME FORMATTING

--- Format time remaining until a given timestamp
function Utilities:FormatTimeUntilReset(resetTime)
    local now = (GetServerTime and GetServerTime()) or time()
    local diff = (resetTime or 0) - now
    if ns.ResetService and ns.ResetService.FormatTimeRemaining then
        return ns.ResetService.FormatTimeRemaining(diff)
    end
    return self:FormatTimeCompact(diff)
end

---Format a number of seconds into a human-readable compact time string
function Utilities:FormatTimeCompact(seconds)
    if not seconds or seconds <= 0 then return "Now" end
    if SecondsToTime then
        return SecondsToTime(seconds, false, false, 2, false)
    end
    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    
    if days > 0 then
        return string.format("%dd %dh", days, hours)
    elseif hours > 0 then
        return string.format("%dh %dm", hours, minutes)
    else
        return string.format("%dm", minutes)
    end
end

---Format a number of seconds into a human-readable played time string
function Utilities:FormatPlayedTime(seconds)
    local L = ns.L
    local dayS   = (L and L["PLAYED_DAYS"])    or "Days"
    local dayL    = (L and L["PLAYED_DAY"])     or "Day"
    local hourS   = (L and L["PLAYED_HOURS"])   or "Hours"
    local hourL   = (L and L["PLAYED_HOUR"])    or "Hour"
    local minuteS = (L and L["PLAYED_MINUTES"]) or "Minutes"
    local minuteL = (L and L["PLAYED_MINUTE"])  or "Minute"

    if not seconds or seconds <= 0 then return "0 " .. minuteS end

    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)

    local parts = {}
    if days > 0 then
        parts[#parts + 1] = days .. " " .. ((days == 1) and dayL or dayS)
    end
    if hours > 0 then
        parts[#parts + 1] = hours .. " " .. ((hours == 1) and hourL or hourS)
    end
    if minutes > 0 or #parts == 0 then
        parts[#parts + 1] = minutes .. " " .. ((minutes == 1) and minuteL or minuteS)
    end

    return table.concat(parts, " ")
end

-- ICON HELPERS

---Check if a texture string is an atlas name (no path separators)
function Utilities:IsAtlasName(texturePath)
    if not texturePath or type(texturePath) == "number" then return false end
    if type(texturePath) ~= "string" then return false end
    return not texturePath:find("\\") and not texturePath:find("/")
end

-- CURRENCY DISPLAY (season progress — Dawncrests; weekly + bank — Coffer Key Shards)

local CC_CAP_OPEN = "|cff80ff80"
local CC_CAPPED   = "|cffff5959"
local CC_MUTED    = "|cff888888"
local EM_DASH_CUR = "\226\128\148"

local function SeasonWhiteHex()
    if ns.UI_GetBrightHex then return ns.UI_GetBrightHex() end
    if ns.UI_GetTextRoleHex then return ns.UI_GetTextRoleHex("Bright") end
    return "|cffeeeeee"
end

local function SeasonMutedHex()
    if ns.UI_GetTextRoleHex then return ns.UI_GetTextRoleHex("Muted") end
    return CC_MUTED
end

-- Known currency IDs (warcraft.wiki.gg Coffer_Key_Shards / Restored_Coffer_Key, 2026-12-20).
-- ID match first so non-English clients work; the English name match below only catches a new
-- season's ID before it is added here.
local COFFER_KEY_SHARD_CURRENCY_IDS = { [3310] = true }
local RESTORED_COFFER_KEY_CURRENCY_IDS = { [3028] = true }
Utilities.COFFER_KEY_SHARD_CURRENCY_ID = 3310
Utilities.RESTORED_COFFER_KEY_CURRENCY_ID = 3028

---@param currencyID number|nil
---@return boolean
local function IsKnownCurrencyID(set, currencyID)
    if (issecretvalue and issecretvalue(currencyID)) or currencyID == nil then
        return false
    end
    return set[currencyID] == true
end

--- Coffer Key Shards: known ID, else English name match.
---@param currencyID number|nil
---@param name string|nil
---@return boolean
function Utilities:IsCofferKeyShardCurrency(currencyID, name)
    if IsKnownCurrencyID(COFFER_KEY_SHARD_CURRENCY_IDS, currencyID) then
        return true
    end
    if issecretvalue and issecretvalue(name) then
        return false
    end
    if name == nil or name == "" then
        return false
    end
    local n = string.lower(tostring(name))
    return n:find("coffer", 1, true) ~= nil and n:find("shard", 1, true) ~= nil
end

--- Restored Coffer Key: known ID, else English name match.
---@param currencyID number|nil
---@param name string|nil
---@return boolean
function Utilities:IsRestoredCofferKeyCurrency(currencyID, name)
    if IsKnownCurrencyID(RESTORED_COFFER_KEY_CURRENCY_IDS, currencyID) then
        return true
    end
    if issecretvalue and issecretvalue(name) then
        return false
    end
    if name == nil or name == "" then
        return false
    end
    local n = string.lower(tostring(name))
    return n:find("restored", 1, true) ~= nil
        and n:find("coffer", 1, true) ~= nil
        and n:find("key", 1, true) ~= nil
end

--- Weekly-earn cap currencies (Shard of Dundun, etc.) -- progress uses totalEarned vs maxQuantity.
---@param currencyID number|nil
---@param name string|nil
---@return boolean
function Utilities:IsWeeklyCapCurrency(currencyID, name)
    if currencyID == 3376 then
        return true
    end
    if issecretvalue and issecretvalue(name) then
        return false
    end
    if name == nil or name == "" then
        return false
    end
    local n = string.lower(tostring(name))
    if n:find("dundun", 1, true) ~= nil then
        return true
    end
    return false
end

--- Season-split Dawncrests: on-hand / season max; cap color from totalEarned vs seasonMax.
--- Coffer Key Shards: weekly earned / weekly max (inventory in parentheses); cap color from weekly earn vs cap.
--- Weekly-only cap (no seasonMax): Current / weekly cap with qty vs maxQuantity.
---@param cd table|nil WarbandNexus:GetCurrencyData result; nil = the character was never read
---@return string
function Utilities.FormatCurrencySeasonProgressLine(cd)
    local fmtNum = ns.UI_FormatNumber or function(n) return tostring(n or 0) end
    if not cd then
        return SeasonMutedHex() .. EM_DASH_CUR .. "|r"
    end
    local qty = tonumber(cd.quantity) or 0
    local maxQ = tonumber(cd.maxQuantity) or 0
    local te = cd.totalEarned
    local sm = tonumber(cd.seasonMax) or 0

    if Utilities:IsCofferKeyShardCurrency(cd.currencyID, cd.name) then
        local teNum = tonumber(te)
        if maxQ > 0 then
            local numColor
            if teNum ~= nil then
                numColor = (teNum >= maxQ) and CC_CAPPED or CC_CAP_OPEN
            else
                numColor = SeasonWhiteHex()
            end
            return numColor .. (teNum and fmtNum(teNum) or EM_DASH_CUR) .. "|r " .. CC_MUTED .. "/ " .. fmtNum(maxQ)
                .. "|r " .. CC_MUTED .. "(" .. SeasonWhiteHex() .. fmtNum(qty) .. CC_MUTED .. ")|r"
        end
        if qty > 0 then
            return SeasonWhiteHex() .. fmtNum(qty) .. "|r"
        end
        return CC_MUTED .. EM_DASH_CUR .. "|r"
    end

    if Utilities:IsWeeklyCapCurrency(cd.currencyID, cd.name) then
        local teNum = tonumber(te)
        if maxQ > 0 then
            local numColor
            if teNum ~= nil then
                numColor = (teNum >= maxQ) and CC_CAPPED or CC_CAP_OPEN
            else
                numColor = SeasonWhiteHex()
            end
            return numColor .. (teNum and fmtNum(teNum) or EM_DASH_CUR) .. "|r " .. CC_MUTED .. "/ " .. fmtNum(maxQ) .. "|r"
        end
        if qty > 0 then
            return SeasonWhiteHex() .. fmtNum(qty) .. "|r"
        end
        return CC_MUTED .. EM_DASH_CUR .. "|r"
    end

    -- Dawncrests: 3-value display — bag · season-earned / season-cap (so user sees current AND room left).
    if sm > 0 then
        local teNum = tonumber(te)
        if teNum ~= nil and teNum ~= qty then
            local capped = teNum >= sm
            local progressColor = capped and CC_CAPPED or CC_CAP_OPEN
            return SeasonWhiteHex() .. fmtNum(qty) .. "|r " .. CC_MUTED .. "\194\183|r " ..
                progressColor .. fmtNum(teNum) .. "|r" ..
                CC_MUTED .. " / " .. fmtNum(sm) .. "|r"
        end
        local numColor
        if teNum ~= nil then
            numColor = (teNum >= sm) and CC_CAPPED or CC_CAP_OPEN
        else
            numColor = SeasonWhiteHex()
        end
        return numColor .. fmtNum(qty) .. "|r " .. CC_MUTED .. "/ " .. fmtNum(sm) .. "|r"
    end
    if maxQ > 0 then
        local isCapped = qty >= maxQ
        local numColor = isCapped and CC_CAPPED or CC_CAP_OPEN
        return numColor .. fmtNum(qty) .. "|r " .. CC_MUTED .. "/ " .. fmtNum(maxQ) .. "|r"
    end
    if qty > 0 then
        return SeasonWhiteHex() .. fmtNum(qty) .. "|r"
    end
    return CC_MUTED .. EM_DASH_CUR .. "|r"
end

-- OPTIONAL BLIZZARD ADDON LOADING (C_AddOns — Midnight 12.0.5)

--- Load an optional Blizzard addon via C_AddOns. Uses pcall; no-op while in combat lockdown.
--- Replaces scattered C_AddOns.LoadAddOn / legacy LoadAddOn branches across modules.
function Utilities:SafeLoadAddOn(addonName)
    if not addonName or addonName == "" then return false end
    if InCombatLockdown() then return false end
    if C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(addonName) then
        return true
    end
    if C_AddOns and C_AddOns.LoadAddOn then
        local ok = pcall(C_AddOns.LoadAddOn, addonName)
        return ok
    end
    return false
end

--- Whether another addon is loaded (C_AddOns only; Midnight 12.0.5).
function Utilities:CheckAddOnLoaded(addonName)
    if not addonName or addonName == "" then return false end
    if C_AddOns and C_AddOns.IsAddOnLoaded then
        return C_AddOns.IsAddOnLoaded(addonName) == true
    end
    return false
end

-- WOWHEAD URL

local WOWHEAD_TYPE_MAP = {
    mount       = "spell",
    pet         = "npc",
    toy         = "item",
    achievement = "achievement",
    item        = "item",
    quest       = "quest",
    spell       = "spell",
    npc         = "npc",
    currency    = "currency",
    illusion    = "item",
    title       = "title",
}

---Build a Wowhead URL for a given collectible/entity type and ID.
---@param entityType string "mount"|"pet"|"toy"|"achievement"|"item"|"quest"|"spell"|"npc"|"currency"|"illusion"|"title"
---@param id number
---@return string|nil url
-- Blizzard internal / placeholder entries ([PH] titles, [DNT] test mounts...): never shown as collectibles.
local PLACEHOLDER_NAME_PATTERNS = { "%[ph%]", "%[dnt%]", "%[test%]", "%(test%)", "%(deprecated%)", "%(unused%)" }

---@param name any
---@return boolean
function Utilities:IsBlizzardPlaceholderName(name)
    if issecretvalue and issecretvalue(name) then return false end
    if type(name) ~= "string" or name == "" then return false end
    local lower = name:lower()
    for i = 1, #PLACEHOLDER_NAME_PATTERNS do
        if lower:find(PLACEHOLDER_NAME_PATTERNS[i]) then return true end
    end
    return false
end

function Utilities:GetWowheadURL(entityType, id)
    if not entityType or not id or id <= 0 then return nil end
    local wowheadType = WOWHEAD_TYPE_MAP[entityType]
    if not wowheadType then return nil end
    return "https://www.wowhead.com/" .. wowheadType .. "=" .. id
end

-- SAFE CALL + CHAT ERROR (user-visible; no BugGrabber dependency)

--- Run `fn(...)` inside pcall. On failure, print a red-tinted line to chat (WarbandNexus:Print when available).
--- Use for optional diagnostics and non-critical paths; hot paths should keep local pcall without chat spam.
---@param contextLabel string Short ASCII tag (e.g. module name) for the chat prefix
---@param fn function
---@return boolean ok True if pcall succeeded
---@return any ... On success: all fn return values. On failure: the error object only (no unpack of successes).
function Utilities:SafeCallReportChat(contextLabel, fn, ...)
    local results = { pcall(fn, ...) }
    local ok = table.remove(results, 1)
    if ok then
        return true, unpack(results)
    end
    local err = results[1]
    local tag = (type(contextLabel) == "string" and contextLabel ~= "") and contextLabel or "WN"
    local body = tostring(err)
    local line = "|cffff6600[" .. tag .. "]|r " .. body .. "|r"
    local addon = ns.WarbandNexus
    if addon and addon.Print then
        addon:Print(line)
    else
        print("|cffff6600[Warband Nexus]|r " .. body .. "|r")
    end
    return false, err
end

--- EditBox / FontRegion GetText for user-facing strings: never treat secret values as normal strings.
--- Safe before :lower, gsub, tonumber, or concatenation (Midnight `issecretvalue`).
---@param edit table|nil Frame with GetText()
---@return string Plain string; "" if nil, non-string, or secret.
function Utilities:SafePlainStringFromEdit(edit)
    if not edit or not edit.GetText then return "" end
    local t = edit:GetText()
    if issecretvalue and issecretvalue(t) then return "" end
    if t == nil then return "" end
    if type(t) ~= "string" then return "" end
    return t
end

--- Resolve Mythic+ dungeon display name from a keystone row (mapID + optional cached name).
---@param keystone table|nil { mapID, dungeonID, dungeonName, name, level }
---@param fallback string|nil
---@return string
function Utilities:ResolveKeystoneDungeonName(keystone, fallback)
    fallback = fallback or "Unknown Dungeon"
    if type(keystone) ~= "table" then
        return fallback
    end
    local cached = keystone.dungeonName or keystone.name
    if not (issecretvalue and issecretvalue(cached)) and cached
        and cached ~= "" and cached ~= fallback then
        return cached
    end
    local mapID = keystone.mapID or keystone.dungeonID
    local mid = mapID and tonumber(mapID)
    if mid and mid > 0 and C_ChallengeMode and C_ChallengeMode.GetMapUIInfo then
        local ok, mapName = pcall(C_ChallengeMode.GetMapUIInfo, mid)
        if ok and not (issecretvalue and issecretvalue(mapName)) and mapName and mapName ~= "" then
            return mapName
        end
    end
    if not (issecretvalue and issecretvalue(cached)) and cached and cached ~= "" then
        return cached
    end
    return fallback
end

--- Row icon for Bags/Bank/Storage lists; caches resolved fileID on the item table.
---@param item table|nil
---@return number|string texture fileID or fallback 134400
function Utilities:ResolveItemRowIcon(item)
    local fallback = 134400
    if not item then return fallback end
    local icon = item.iconFileID
    if icon and icon ~= 0 then return icon end
    icon = self:ResolveItemIconFileID(item.itemLink or item.link or item.itemID)
    if icon and icon ~= 0 then
        item.iconFileID = icon
        return icon
    end
    return fallback
end

--- Resolve item icon file ID from hyperlink or numeric itemID (bags/bank list rows).
--- Prefers link-aware APIs so bonus-heavy links match tooltip icons.
---@param linkOrId string|number|nil
---@return number|string|nil texture fileID or icon path
function Utilities:ResolveItemIconFileID(linkOrId)
    if type(linkOrId) == "string" and issecretvalue and issecretvalue(linkOrId) then
        return nil
    end
    if linkOrId == nil or linkOrId == "" then return nil end
    local ok, result = pcall(function()
        if C_Item and C_Item.GetItemIconByID then
            local byId = C_Item.GetItemIconByID(linkOrId)
            if byId and byId ~= 0 and byId ~= "" then return byId end
        end
        local itemId = type(linkOrId) == "number" and linkOrId or nil
        if not itemId and type(linkOrId) == "string" then
            itemId = tonumber(linkOrId:match("item:(%d+)"))
        end
        if type(linkOrId) == "string" and C_Item and C_Item.GetItemInfo then
            local _, _, _, _, _, _, _, _, _, tex = C_Item.GetItemInfo(linkOrId)
            if tex and tex ~= 0 and tex ~= "" then return tex end
        end
        if not itemId then return nil end
        if C_Item and C_Item.GetItemInfoInstant then
            local _, _, _, _, icon = C_Item.GetItemInfoInstant(itemId)
            if icon and icon ~= 0 and icon ~= "" then return icon end
        end
        if C_Item and C_Item.GetItemInfo then
            local _, _, _, _, _, _, _, _, _, tex2 = C_Item.GetItemInfo(itemId)
            if tex2 and tex2 ~= 0 and tex2 ~= "" then return tex2 end
        end
        return nil
    end)
    return (ok and result) or nil
end

--- True when itemID is a Mythic Keystone template (shared ID across all dungeons).
---@param itemID number|nil
---@return boolean
function Utilities:IsKeystoneItemID(itemID)
    itemID = itemID and tonumber(itemID)
    if not itemID or itemID <= 0 then return false end
    if C_Item and C_Item.IsItemKeystoneByID then
        local ok, isKs = pcall(C_Item.IsItemKeystoneByID, itemID)
        if ok and isKs == true then return true end
    end
    return false
end

--- Parse challenge map ID + level from a keystone item hyperlink.
---@param link string|nil
---@return table|nil { mapID: number, level: number }
function Utilities:ParseKeystoneHyperlink(link)
    if not link or type(link) ~= "string" or (issecretvalue and issecretvalue(link)) then
        return nil
    end
    local mapID, level = link:match("keystone:(%d+):(%d+)")
    mapID = mapID and tonumber(mapID)
    level = level and tonumber(level)
    if mapID and mapID > 0 and level and level > 0 then
        return { mapID = mapID, level = level }
    end
    return nil
end

--[[
    Equipped item level.

    GetAverageItemLevel is the right answer wherever it describes the gear. On WoW Forever it does
    not: all three of its returns read 1.75 for a character whose ten equipped pieces scan as item
    levels 1..10, and GetAverageItemLevelEquipped is absent entirely (/wn charprobe, build 70790).
    The per-item levels behind it are sound, though, and the Gear tab already draws them -- so
    rather than hiding the column where the API misreports, average those instead.

    Shirt (4) and tabard (19) are left out: they carry an item level but no power, and retail's own
    average excludes them. The divisor is the number of slots that actually hold something, so an
    empty slot reads as missing data rather than as an item of level zero -- during vanilla
    levelling most characters have real gaps, and counting those as zeroes would report gear
    quality as a penalty for not owning a helm yet.
]]
local ITEM_LEVEL_AVERAGE_SLOTS = {
    1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
    18,  -- ranged: WoW Forever only; retail answers nil here and the slot is skipped
}

--- Average item level of the equipped gear, computed from the individual pieces.
---@return number|nil average, number count
function Utilities:ComputeEquippedItemLevel()
    if type(GetInventoryItemLink) ~= "function" then return nil, 0 end
    local getIlvl = C_Item and C_Item.GetDetailedItemLevelInfo
    if type(getIlvl) ~= "function" then return nil, 0 end
    local sum, count = 0, 0
    for i = 1, #ITEM_LEVEL_AVERAGE_SLOTS do
        local slot = ITEM_LEVEL_AVERAGE_SLOTS[i]
        local okL, link = pcall(GetInventoryItemLink, "player", slot)
        if okL and link and not (issecretvalue and issecretvalue(link)) then
            local okI, ilvl = pcall(getIlvl, link)
            if okI and type(ilvl) == "number" and ilvl > 0 then
                sum = sum + ilvl
                count = count + 1
            end
        end
    end
    if count == 0 then return nil, 0 end
    return sum / count, count
end

--- The equipped average this client can be trusted to report: the API where it works, our own
--- arithmetic where it does not. Callers store the raw fractional value either way.
---@return number|nil
function Utilities:GetEquippedItemLevel()
    local addon = ns.WarbandNexus
    local trustAPI = true
    if addon and addon.SupportsFeature then
        trustAPI = addon:SupportsFeature("averageItemLevel")
    end
    if trustAPI and type(GetAverageItemLevel) == "function" then
        local ok, _, equipped = pcall(GetAverageItemLevel)
        if ok and type(equipped) == "number" and equipped > 0 then
            if issecretvalue and issecretvalue(equipped) then return nil end
            return equipped
        end
    end
    local computed = self:ComputeEquippedItemLevel()
    return computed
end

-- EXPORT

return Utilities
