--[[
    Warband Nexus - Currency Cache Service: row state
    What is known about a stored currency row: when it was read, whether a missing row means zero
    or unknown, and how far a recharging currency has grown since the read.
    Pure helpers over the currencyData table; no messages, no UI.

    Stamps live in currencyData.currencyProgressWeek[charKey], next to the week starts of the
    weekly currencies, so character delete / rekey / merge already carry them:
      [rechargingCurrencyID] = time() of the last live read of that amount
      scannedAt, scannedBuild = last complete currency list scan of this character

    currencyData.unlistedCurrencies = { build, ids = { [currencyID] = true | charKey } }, account-wide:
    currencies that sent an event but have no row in the currency list. true = a complete list scan
    did not list it; charKey = that character still has to scan. Dropped on a new client build.
]]

local ADDON_NAME, ns = ...
local RowState = {}
ns.CurrencyRowState = RowState

local issecretvalue = issecretvalue
local floor, max, min = math.floor, math.max, math.min

-- The category tree is written by a full scan only; rescan a character's list after a week.
local TREE_MAX_AGE = 7 * 24 * 60 * 60

local function SafeNumber(v)
    if issecretvalue and issecretvalue(v) then return nil end
    return tonumber(v)
end

local function Stamps(db, charKey, create)
    if not db or not charKey then return nil end
    if not db.currencyProgressWeek then
        if not create then return nil end
        db.currencyProgressWeek = {}
    end
    local row = db.currencyProgressWeek[charKey]
    if not row and create then
        row = {}
        db.currencyProgressWeek[charKey] = row
    end
    return row
end

-- LIST SCAN STAMP (per character)

function RowState.StampScan(db, charKey)
    local row = Stamps(db, charKey, true)
    if not row then return end
    local _, build = GetBuildInfo()
    row.scannedAt = time()
    row.scannedBuild = tonumber(build)
end

function RowState.ForgetScan(db, charKey)
    local row = Stamps(db, charKey)
    if row then row.scannedAt = nil end
end

--- True when this character's currency list was never scanned, or not on this client build,
--- or too long ago for the stored category tree to be trusted.
function RowState.NeedsListScan(db, charKey)
    local row = Stamps(db, charKey)
    local scannedAt = row and tonumber(row.scannedAt)
    if not scannedAt or not db.headers or #db.headers == 0 then return true end
    local _, build = GetBuildInfo()
    if row.scannedBuild ~= tonumber(build) then return true end
    return (time() - scannedAt) > TREE_MAX_AGE
end

-- CURRENCIES WITHOUT A LIST ROW (hidden bookkeeping currencies)

local function UnlistedIDs(db, create)
    local _, build = GetBuildInfo()
    build = tonumber(build)
    local store = db.unlistedCurrencies
    if store and store.build == build then return store.ids end
    if not create then return nil end
    store = { build = build, ids = {} }
    db.unlistedCurrencies = store
    return store.ids
end

--- True when a complete list scan on this client build did not list the currency.
function RowState.IsUnlisted(db, currencyID)
    local ids = UnlistedIDs(db)
    return ids ~= nil and ids[currencyID] == true
end

--- Remember that the next complete scan of this character decides about the currency.
function RowState.AskListed(db, charKey, currencyID)
    UnlistedIDs(db, true)[currencyID] = charKey
end

--- After a complete list scan of `charKey`: settle what it was asked, forget what is listed by now.
function RowState.SettleUnlisted(db, charKey)
    local ids = UnlistedIDs(db)
    if not ids then return end
    local listed = db.visibleCurrencyIDs or {}
    for currencyID, state in pairs(ids) do
        if listed[currencyID] then
            ids[currencyID] = nil
        elseif state == charKey then
            ids[currencyID] = true
        end
    end
end

--- Amount for a character without a stored row of a currency: 0 when the character was read (it has
--- not discovered the currency), nil when it was not. A bucket alone proves nothing: the account sync
--- also creates one. Only the character's own reads write the scan stamp or a totalEarned bucket.
function RowState.MissingAmount(db, charKey)
    local row = Stamps(db, charKey)
    if (row and row.scannedAt) or (db.totalEarned and db.totalEarned[charKey]) then return 0 end
    return nil
end

-- RECHARGING CURRENCIES (Venomblight Manaflux: +1 every 14 days up to 8)

--- CurrencyInfo.rechargingAmountPerCycle / rechargingCycleDurationMS (CurrencyInfoDocumentation, 12.1.7).
---@return table|nil { amount, seconds, cap }
function RowState.RechargeOf(info)
    local amount = SafeNumber(info and info.rechargingAmountPerCycle) or 0
    local ms = SafeNumber(info and info.rechargingCycleDurationMS) or 0
    if amount <= 0 or ms <= 0 then return nil end
    return { amount = amount, seconds = ms / 1000, cap = SafeNumber(info.maxQuantity) or 0 }
end

--- Remember when a recharging amount was read live.
function RowState.StampRead(db, charKey, currencyID, info)
    local amount = SafeNumber(info and info.rechargingAmountPerCycle) or 0
    if amount <= 0 then return end
    local row = Stamps(db, charKey, true)
    if row then row[currencyID] = time() end
end

--- Amount of a recharging currency on a character that is not logged in.
--- The moment of the tick is not known, but every full cycle since the read contains one, so the
--- result is the lowest amount the character can have. Without a read time the amount stays as stored.
---@return number quantity
---@return boolean approx true when the character may hold more than `quantity`
---@return number|nil readAt
---@return number|nil nextTickAt time() at which `quantity` must be computed again
function RowState.Project(db, charKey, currencyID, stored, recharge)
    if not recharge or (recharge.cap > 0 and stored >= recharge.cap) then return stored, false end
    local row = Stamps(db, charKey)
    local readAt = row and tonumber(row[currencyID])
    if not readAt then return stored, true end
    local cycles = max(0, floor((time() - readAt) / recharge.seconds))
    local quantity = stored + cycles * recharge.amount
    local nextTickAt = readAt + (cycles + 1) * recharge.seconds
    if recharge.cap > 0 and quantity >= recharge.cap then
        quantity, nextTickAt = recharge.cap, nil
    end
    return quantity, true, readAt, nextTickAt
end

--- "~8": an amount computed from an old read, or one whose read time is unknown.
---@param cd table WarbandNexus:GetCurrencyData result with isApprox
function RowState.ApproxText(cd)
    local fmt = ns.UI_FormatNumber or tostring
    return "~" .. fmt(cd.quantity or 0)
end

--- Tooltip line for such an amount: "Last Updated: 2026-10-05".
function RowState.ApproxNote(cd)
    local L = ns.L
    local when = cd.readAt and date("%Y-%m-%d", cd.readAt) or (L and L["UNKNOWN"]) or UNKNOWN or "Unknown"
    return ((L and L["PROF_INFO_LAST_UPDATE"]) or "Last Updated") .. ": " .. when
end

-- WEEKLY CAPS

--- Bounty's Remnants (3216) and the like: a weekly earning cap and no cap on the held amount.
function RowState.IsWeeklyOnlyCap(info)
    if not info or info.isHeader or info.useTotalEarnedForMaxQty == true then return false end
    return (SafeNumber(info.maxQuantity) or 0) == 0 and (SafeNumber(info.maxWeeklyQuantity) or 0) > 0
end

--- How much can still be earned this week: the smaller of the weekly room and the room under the
--- held cap (Blizzard_CurrencyTransfer.lua CalculateEarnableCurrencyLimit).
---@param holdCap number|nil cap on the held amount; nil or 0 = none
function RowState.WeeklyRemaining(weeklyCap, earned, holdCap, held)
    local room = weeklyCap - (earned or 0)
    if holdCap and holdCap > 0 then room = min(room, holdCap - (held or 0)) end
    return max(0, room)
end
