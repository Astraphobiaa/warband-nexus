--[[
    Warband Nexus - Try Counter container opens (split from TryCounterService_LootSession / _Handlers)
    One open can be seen by a loot window, by chat lines and by the item leaving the bags. This file keeps
    the ledger that makes those one attempt, and counts the opens that never show a loot window.
    Loaded after TryCounterService_LootSession.lua; uses ns.TryCounter.Runtime + TC.Fns.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime
local V = RT and RT.vars

assert(Fns and RT and V, "TryCounterService_Containers: load TryCounterService.lua first")

local GetTime = GetTime
local C_Timer = C_Timer
local C_Container = C_Container
local issecretvalue = issecretvalue
local math = math
local pairs = pairs
local pcall = pcall
local tostring = tostring
local tonumber = tonumber
local type = type

---Bag count of a container item (carried bags only; C_Item.GetItemCount defaults exclude banks).
---C_Item.GetItemCount(itemInfo [, includeBank ...]) -> count (warcraft.wiki.gg, checked 2026-10-09).
function Fns.GetCarriedContainerCount(itemID)
    if not (C_Item and C_Item.GetItemCount) then return nil end
    local ok, count = pcall(C_Item.GetItemCount, itemID)
    if not ok or type(count) ~= "number" or (issecretvalue and issecretvalue(count)) then return nil end
    return count
end

-- [containerItemID] = opens counted in this session, by any lane. The bag-count check subtracts what the
-- loot window or a chat line already counted, so quick opens need no time debounce.
local containerOpensCounted = {}
-- [containerItemID] = how many of those opens already took their item out of the bags. The item stays
-- there until its loot window closes, so a counted open can be older than the check that sees it go.
local containerOpensSettled = {}
local containerLastCount = {} -- [containerItemID] = carried count at the end of the last check

function Fns.NoteContainerOpenCounted(cItemID, times)
    containerOpensCounted[cItemID] = (containerOpensCounted[cItemID] or 0) + (times or 1)
end

-- [item GUID] = { itemID, held, total } : container windows seen; stack size and bag count at that use
local seenWindows = {}

---Full bags leave loot in the box, and the box in the bags. Opening it again is the same attempt: the same
---item GUID, and nothing was used up in between (a stack keeps its GUID but gets smaller).
function Fns.IsReopenedContainer(used)
    if not used.held then return false end
    for i = 1, #RT.lootSession.sourceGUIDs do
        local guid = RT.lootSession.sourceGUIDs[i]
        if type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) and guid:match("^Item") then
            local seen = seenWindows[guid]
            seenWindows[guid] = { itemID = used.itemID, held = used.held, total = used.total }
            return seen ~= nil and seen.held == used.held
        end
    end
    return false
end

---Size of the carried stack with this GUID (C_Item docs, live 2026-12-27); nil = not known.
local function StackSizeByGUID(guid)
    if not (C_Item and C_Item.GetItemLocation and C_Item.GetStackCount) then return nil end
    local ok, location = pcall(C_Item.GetItemLocation, guid)
    if not ok or not location then return nil end
    local okCount, size = pcall(C_Item.GetStackCount, location)
    if not okCount or type(size) ~= "number" or (issecretvalue and issecretvalue(size)) then return nil end
    return size
end

---One was used up: a stack that is filled up again to the same size holds a new box.
local function ForgetUsedUpStacks(cItemID, count)
    if not count then return end
    for guid, seen in pairs(seenWindows) do
        if seen.itemID == cItemID and seen.held > 1 then
            local size = StackSizeByGUID(guid)
            local usedUp
            if size then usedUp = size < seen.held else usedUp = count < seen.total end
            if usedUp then seenWindows[guid] = nil end
        end
    end
end

---Size of the stack in this slot, or every carried one when the slot is unknown.
local function StackSize(cItemID, bagID, slotID, total)
    if not (bagID and slotID) then return total end
    local ok, info = pcall(C_Container.GetContainerItemInfo, bagID, slotID)
    if not ok or type(info) ~= "table" or (issecretvalue and (issecretvalue(info.itemID) or issecretvalue(info.stackCount)))
        or info.itemID ~= cItemID or type(info.stackCount) ~= "number" then return total end
    return info.stackCount
end

-- The container used last { itemID, bag, slot, time, counted = true|nil }. Its loot window can open after
-- the bag check gave up on the use (lag), and names no item. `counted`: a chat line counted this use
-- before its window opened, so the window may only show what was found.
local lastUsed
local LAST_USED_TTL = 15

---The box left this slot or lies unlocked in it: the end of a use, a delete or a move, not a new use.
local function IsSlotReleased(cItemID, bagID, slotID)
    if not (bagID and slotID) then return false end
    local ok, info = pcall(C_Container.GetContainerItemInfo, bagID, slotID)
    if not ok then return false end
    if type(info) ~= "table" then return true end
    if issecretvalue and (issecretvalue(info.itemID) or issecretvalue(info.isLocked)) then return false end
    return info.itemID ~= cItemID or info.isLocked == false
end

---Only for a loot window the client flagged as coming from an item. While that window is open the item
---still lies locked in its slot; a tracked container that was merely moved does not. Single use.
---@param knownItemID number|nil the container is known already; the record is only used up
---@return number|nil containerItemID
---@return boolean|nil counted the open already has its attempt
function Fns.TakeLastUsedContainer(knownItemID)
    local used = lastUsed
    lastUsed = nil
    if knownItemID then
        local same = used and used.itemID == knownItemID
        return knownItemID, same and (used.counted or Fns.IsReopenedContainer(used))
    end
    if not used or (GetTime() - used.time) >= LAST_USED_TTL then return nil end
    if not (used.bag and used.slot) then return used.itemID, used.counted end -- used by name: no slot to compare
    local ok, info = pcall(C_Container.GetContainerItemInfo, used.bag, used.slot)
    if not ok or type(info) ~= "table" then return nil end
    if issecretvalue and (issecretvalue(info.itemID) or issecretvalue(info.isLocked)) then return nil end
    if info.itemID ~= used.itemID or info.isLocked ~= true then return nil end
    return used.itemID, used.counted or Fns.IsReopenedContainer(used)
end

---A chat line is about to count the last use. Not for the bag check: a fresher use may still wait then.
function Fns.MarkLastUseCounted(cItemID)
    if lastUsed and lastUsed.itemID == cItemID then lastUsed.counted = true end
end

-- What the last open counted without its loot window: { itemID, time, added = { [drop] = attempts } }.
local lastMiss

---Give the tracked drops of a container their misses and remember them: one open prints several chat
---lines, and the find can come after a line that already counted the open.
---@param foundDrop table|nil the drop this open did yield
local function CountMisses(self, cItemID, times, label, foundDrop)
    local cData = RT.containerDropDB[cItemID]
    local cDrops = cData.drops or cData
    local trackable, before = {}, {}
    for i = 1, #cDrops do
        local drop = cDrops[i]
        if drop ~= foundDrop and Fns.IsDropLootableByPlayer(drop) and not Fns.IsDropAttemptDone(drop) then
            trackable[#trackable + 1] = drop
            local tcType, tryKey = Fns.GetTryCountTypeAndKey(drop)
            before[drop] = tryKey and WarbandNexus:GetTryCount(tcType, tryKey) or 0
        end
    end
    lastMiss = nil
    if #trackable == 0 then return end
    Fns.TryCounterLootDebugDropLines(self, label, trackable)
    Fns.ProcessMissedDrops(trackable, { sync = true, attemptTimes = times })
    lastMiss = { itemID = cItemID, time = GetTime(), added = {} }
    for drop, count in pairs(before) do
        local tcType, tryKey = Fns.GetTryCountTypeAndKey(drop)
        lastMiss.added[drop] = math.max(0, (tryKey and WarbandNexus:GetTryCount(tcType, tryKey) or 0) - count)
    end
end

---Count opens of a container that held none of its tracked drops, and release it: later loot lines
---belong to something else.
function Fns.CommitContainerMiss(self, cItemID, times, label)
    Fns.NoteContainerOpenCounted(cItemID, times)
    V.lastContainerItemID = nil
    V.lastContainerItemTime = 0
    V.lastObservedContainerItemID = nil
    V.lastTryCountSourceKey = "container_" .. tostring(cItemID)
    V.lastTryCountSourceTime = GetTime()
    CountMisses(self, cItemID, times, label)
end

---A chat line belongs to an open that was just counted (one open prints several lines).
function Fns.IsContainerOpenJustCounted(cItemID, now)
    return V.lastTryCountSourceKey == "container_" .. tostring(cItemID)
        and (now - (V.lastTryCountSourceTime or 0)) < RT.CHAT_LOOT_DEBOUNCE
end

local CONTAINER_CHECK_SEC = 0.75
local CONTAINER_LAG_SEC = 2.25 -- second look when the item was still there: the server can be slow
local CONTAINER_JUST_USED_SEC = 0.5 -- a second use this fresh is a new open, not the unlock of the first
-- [containerItemID] = running check { baseline, usedAgain = true|nil, cutoff = count|nil, nextBaseline = count|nil }
local containerChecks = {}
local containerCutAt = {} -- [containerItemID] = GetTime() of its last delete
local CUT_ANSWER_SEC = 5 -- the server has answered a delete by then

local GAIN_SETTLE_SEC = 0.5 -- a gain line and the bag count it announces can come this far apart
local GAIN_LINE_SEC = 0.12 -- how long after its box a gain line usually comes

---Is there a sign that the box was opened, beyond being touched? Moving one also locks its slot.
function Fns.HasContainerLeftBags(cItemID)
    local check = containerChecks[cItemID]
    local count = check and check.baseline and (check.cutoff or Fns.GetCarriedContainerCount(cItemID))
    if not count then return true end
    -- A box whose gain line came just now may not be in the bags yet.
    local onTheWay = check.gainedAt and GetTime() - check.gainedAt < GAIN_SETTLE_SEC and check.gained or 0
    return count < check.baseline - onTheWay
end

---This box leaves the bags from now on because it is deleted, sold, banked or handed over. The server
---answers those later, so what is gone already was opened.
function Fns.CutOffContainerCheck(cItemID)
    if cItemID and RT.containerDropDB[cItemID] then containerCutAt[cItemID] = GetTime() end
    local check = cItemID and containerChecks[cItemID]
    if check and check.baseline and not check.cutoff then check.cutoff = Fns.GetCarriedContainerCount(cItemID) end
    if check and check.cutoff and check.cutoff < check.baseline then return end -- opened: its lines may still come
    if cItemID and V.lastContainerItemID == cItemID then V.lastContainerItemID = nil end
    if cItemID and V.lastObservedContainerItemID == cItemID then V.lastObservedContainerItemID = nil end
end

---Loot line of a box: another one of the kind comes in. While an open waits for its bag check, that would
---hide the one that left.
---@param message string loot line, already known to be the player's own and readable
function Fns.NoteContainerGained(cItemID, message)
    if not RT.containerDropDB[cItemID] then return end
    local count = Fns.GetCarriedContainerCount(cItemID)
    ForgetUsedUpStacks(cItemID, count)
    local check, now = containerChecks[cItemID], GetTime()
    if not check or not check.baseline or check.cutoff then return end
    -- The box was in the bags just before this use, so the baseline has it already.
    if now - check.sampledAt < GAIN_LINE_SEC and count and count <= check.baseline then return end
    local gained = tonumber(message:match("|h|r%s*x(%d+)")) or 1
    check.baseline = check.baseline + gained
    if check.gainedAt and now - check.gainedAt < GAIN_SETTLE_SEC then gained = gained + check.gained end
    check.gained, check.gainedAt = gained, now
end

local deletesHooked = false

---The delete dialog calls one of two functions (Blizzard_StaticPopup_Game, checked 2026-12-27).
function Fns.HookItemDeletes()
    if deletesHooked then return end
    deletesHooked = true
    if type(_G.DeleteCursorItem) == "function" then
        hooksecurefunc("DeleteCursorItem", function() Fns.CutOffContainerCheck(V.lastLockedItemID) end)
    end
    if C_Item and C_Item.DeleteItem then
        hooksecurefunc(C_Item, "DeleteItem", function(itemGUID)
            local ok, itemID = pcall(C_Item.GetItemIDByGUID, itemGUID)
            if not ok or (issecretvalue and issecretvalue(itemID)) then return end
            Fns.CutOffContainerCheck(itemID)
        end)
    end
end

---Match consumed items with counted opens. Returns the consumed items that no lane has counted yet.
local function SettleContainerOpens(cItemID, consumed)
    local settled = containerOpensSettled[cItemID] or 0
    containerOpensCounted[cItemID] = containerOpensCounted[cItemID] or 0 -- compared with the settled ones
    local matched = math.min(consumed, containerOpensCounted[cItemID] - settled)
    containerOpensSettled[cItemID] = settled + matched
    return consumed - matched
end

---Safety net: if no LOOT_OPENED, CHAT_MSG_LOOT or CHAT_MSG_CURRENCY counted the open (silent unpack, slow
---client event dispatch), count what was really consumed. "Consumed" is the carried count dropping: a
---slot that merely changed is a move, sort or bag swap, not an open.
---@param lagBaseline number|nil bag count of the first look, for the second look at the same use
---@param usedAtCount number|nil bag count at a use that had to wait for the check before it
local function StartContainerCheck(cItemID, bagID, slotID, isFollowUp, lagBaseline, usedAtCount)
    local baseline = lagBaseline or usedAtCount or Fns.GetCarriedContainerCount(cItemID)
    -- Items that left since the last check belong to opens it already saw counted.
    local gone = not lagBaseline and baseline and containerLastCount[cItemID] and containerLastCount[cItemID] - baseline or 0
    if gone > 0 then SettleContainerOpens(cItemID, gone) end
    local check = { baseline = baseline, sampledAt = (lagBaseline or usedAtCount) and -math.huge or GetTime() }
    containerChecks[cItemID] = check
    local function Look()
        if check.gainedAt and GetTime() - check.gainedAt < GAIN_SETTLE_SEC then
            C_Timer.After(GAIN_SETTLE_SEC, Look)
            return
        end
        containerChecks[cItemID] = nil
        baseline = check.baseline -- boxes that came in meanwhile are part of it
        local consumed
        local nowCount = baseline and Fns.GetCarriedContainerCount(cItemID)
        if baseline and nowCount then
            consumed = baseline - nowCount
        elseif bagID and slotID and C_Container and C_Container.GetContainerItemID then
            consumed = (C_Container.GetContainerItemID(bagID, slotID) == cItemID) and 0 or 1
        else
            consumed = 0   -- no evidence either way (UseItemByName / GUID with no count API)
        end
        ForgetUsedUpStacks(cItemID, nowCount)
        if check.cutoff then consumed = baseline - check.cutoff end
        local justUsed = (GetTime() - (V.lastContainerItemTime or 0)) < CONTAINER_JUST_USED_SEC
        local owed = consumed > 0 and SettleContainerOpens(cItemID, consumed) or 0
        if owed > 0 then
            -- That use is counted; a fresher one still waits for its window.
            if not justUsed and lastUsed and lastUsed.itemID == cItemID then lastUsed = nil end
            Fns.CommitContainerMiss(WarbandNexus, cItemID, owed, "Container-Direct-Fallback")
            SettleContainerOpens(cItemID, owed)
        elseif not justUsed then
            -- Not an open, or a counted one: stop the CHAT_MSG_* container paths from claiming the next loot.
            if V.lastContainerItemID == cItemID then
                V.lastContainerItemID = nil
                V.lastContainerItemTime = 0
            end
            if V.lastObservedContainerItemID == cItemID then V.lastObservedContainerItemID = nil end
        end
        containerLastCount[cItemID] = nowCount or nil
        -- Used again meanwhile: the server may consume that one only after this look. After a cutoff the rest
        -- leaves unopened, and a new look would take that for opens.
        if check.nextBaseline then
            StartContainerCheck(cItemID, bagID, slotID, false, nil, check.nextBaseline)
        elseif check.usedAgain and baseline and not check.cutoff then
            StartContainerCheck(cItemID, bagID, slotID)
        elseif consumed <= 0 and baseline and nowCount and not lagBaseline and not isFollowUp and not check.cutoff
            and containerOpensSettled[cItemID] == containerOpensCounted[cItemID] then
            StartContainerCheck(cItemID, bagID, slotID, true, baseline)
        elseif not RT.lootWindowOpen and containerOpensSettled[cItemID] ~= containerOpensCounted[cItemID] then
            if baseline and not isFollowUp and not check.cutoff then
                StartContainerCheck(cItemID, bagID, slotID, true) -- the item may leave just after its window
            else
                -- No open is in progress: a counted one that never took an item must not hide a later open.
                containerOpensSettled[cItemID] = containerOpensCounted[cItemID]
            end
        end
    end
    C_Timer.After(lagBaseline and CONTAINER_LAG_SEC or CONTAINER_CHECK_SEC, Look)
end

function Fns.ScheduleContainerOpenAttempt(cItemID, bagID, slotID)
    if not cItemID or not RT.containerDropDB[cItemID] then return end
    -- Merchant / bank / mail / trade: a right-click or drag there sells, stores or hands the cache over.
    if V.isBlockingInteractionOpen then
        Fns.CutOffContainerCheck(cItemID)
        return
    end
    local now = GetTime()
    local released = IsSlotReleased(cItemID, bagID, slotID)
    if released and now - (containerCutAt[cItemID] or -math.huge) < CUT_ANSWER_SEC then return end
    V.lastContainerItemID = cItemID
    V.lastContainerItemTime = now
    V.lastObservedContainerItemID = cItemID
    V.lastObservedContainerItemTime = now
    local total = Fns.GetCarriedContainerCount(cItemID)
    local held = StackSize(cItemID, bagID, slotID, total)
    if not released then ForgetUsedUpStacks(cItemID, total) end
    if released and lastUsed and lastUsed.itemID == cItemID and not lastUsed.counted
        and lastUsed.bag == bagID and lastUsed.slot == slotID then
        lastUsed.time = now -- its window may still be on the way and needs the stack size from before
    elseif bagID and slotID or not lastUsed or lastUsed.itemID ~= cItemID or lastUsed.counted then
        lastUsed = { itemID = cItemID, bag = bagID, slot = slotID, time = now, held = held, total = total }
    else
        lastUsed.time = now -- the same use, reported without its slot
    end

    -- One check at a time. A drag or a use fires ITEM_LOCK_CHANGED for the lock and again for the
    -- unlock (and for both slots of a move); the later events must not replace the baseline count,
    -- which is taken while the item is still in the bags (hooks and the lock event run before the
    -- server consumes it).
    local running = containerChecks[cItemID]
    if running then
        running.usedAgain = true
        -- The delete is answered, so this one is opened: the next look starts from here.
        if running.cutoff and total and total < running.cutoff then running.nextBaseline = running.nextBaseline or total end
        return
    end
    StartContainerCheck(cItemID, bagID, slotID)
end

-- CHAT LINES OF AN OPEN ---------------------------------------------------------------------------

---A chat line named a drop of this container: latch, reset, announce.
local function ApplyFind(self, cItemID, foundDrop, now)
    Fns.LatchDropObtained(foundDrop)
    local tcType, tryKey = Fns.GetTryCountTypeAndKey(foundDrop)
    if tryKey and not Fns.IsObtainOutcomeApplied(tcType, tryKey, foundDrop) then
        Fns.MarkDropObtainedThisKill(tcType, tryKey, foundDrop)
        local preResetCount = self:GetTryCount(tcType, tryKey) or 0
        local didReset = Fns.ShouldResetOnObtain(tcType, tryKey, foundDrop)
        if didReset then
            Fns.ResetTryCountOnObtain(tcType, tryKey)
        end
        V.lastTryCountSourceKey = "container_" .. tostring(cItemID)
        V.lastTryCountSourceTime = now
        local itemLink = Fns.GetDropItemLink(foundDrop)
        local chatKey = didReset and "TRYCOUNTER_CONTAINER_RESET" or "TRYCOUNTER_CONTAINER"
        local chatFallback = didReset and "Obtained %s from container! Try counter reset." or "Obtained %s from container!"
        Fns.TryChat(Fns.BuildObtainedChat(chatKey, chatFallback, itemLink, preResetCount))
        local GetItemInfoFn = C_Item and C_Item.GetItemInfo or _G.GetItemInfo
        -- `a and f()` keeps only f's first return; itemIcon (10th) was always nil.
        local itemName, _, _, _, _, _, _, _, _, itemIcon
        if GetItemInfoFn then itemName, _, _, _, _, _, _, _, _, itemIcon = GetItemInfoFn(foundDrop.itemID) end
        RT.SendTryCounterCollectibleObtained(self, {
            type = foundDrop.type,
            id = (foundDrop.type == "item") and foundDrop.itemID or tryKey,
            name = itemName or foundDrop.name or "Unknown", icon = itemIcon,
            preResetTryCount = preResetCount, fromTryCounter = true,
        }, foundDrop.itemID)
        Fns.MarkObtainOutcomeApplied(tcType, tryKey, foundDrop)
    end
end

local function FindDrop(cItemID, itemID)
    local cData = RT.containerDropDB[cItemID]
    local cDrops = cData.drops or cData
    for i = 1, #cDrops do
        if cDrops[i].itemID == itemID then return cDrops[i] end
    end
    return nil
end

---A looted item while a container open waits for its result.
---@return boolean handled
function Fns.ProcessContainerChatLine(self, cItemID, itemID, now)
    local foundDrop = FindDrop(cItemID, itemID)
    if not foundDrop then
        -- Two kinds opened at once: the line can belong to the one used before.
        for otherID in pairs(containerChecks) do
            local otherDrop = otherID ~= cItemID and FindDrop(otherID, itemID)
            if otherDrop then
                Fns.NoteContainerOpenCounted(otherID)
                ApplyFind(self, otherID, otherDrop, now)
                CountMisses(self, otherID, 1, "Chat-Container", otherDrop)
                return true
            end
        end
        if Fns.IsContainerOpenJustCounted(cItemID, now) then return false end
        -- Still in the bags: only touched so far. The bag check counts it if it goes.
        if not Fns.HasContainerLeftBags(cItemID) then return false end
        Fns.MarkLastUseCounted(cItemID)
        Fns.CommitContainerMiss(self, cItemID, 1, "Chat-Container")
        return true
    end
    Fns.MarkLastUseCounted(cItemID)
    Fns.NoteContainerOpenCounted(cItemID)
    V.lastContainerItemID = nil
    V.lastContainerItemTime = 0
    V.lastObservedContainerItemID = nil
    ApplyFind(self, cItemID, foundDrop, now)
    -- The same open did not yield the other drops.
    CountMisses(self, cItemID, 1, "Chat-Container", foundDrop)
    return true
end

---Take back the attempt that lastMiss gave the drop, then treat it as the find it is.
---@return boolean handled
local function TakeBackMissForFind(self, itemID, now)
    for drop, added in pairs(lastMiss.added) do
        if drop.itemID == itemID then
            local cItemID = lastMiss.itemID
            lastMiss.added[drop] = nil
            local tcType, tryKey = Fns.GetTryCountTypeAndKey(drop)
            if tryKey and added > 0 then
                WarbandNexus:SetTryCount(tcType, tryKey, WarbandNexus:GetTryCount(tcType, tryKey) - 1, "Taken back: item found")
            end
            ApplyFind(self, cItemID, drop, now)
            return true
        end
    end
    return false
end

---A find whose open was counted as a miss a moment ago, by an earlier line or by the bag check.
---@return boolean handled
function Fns.ProcessLateContainerFind(self, itemID, now)
    if not lastMiss or (now - lastMiss.time) >= RT.CHAT_LOOT_DEBOUNCE then return false end
    -- Used again meanwhile: the line may belong to the new open.
    if V.lastContainerItemID or V.lastObservedContainerItemID then return false end
    return TakeBackMissForFind(self, itemID, now)
end

local countedWindowItemID -- container of the open loot window whose attempt a chat line already counted

---Restart the time in which loot lines and unlock events belong to an open that already has its attempt.
local function KeepContainerOpenCounted(cItemID)
    V.lastTryCountSourceKey = "container_" .. tostring(cItemID)
    V.lastTryCountSourceTime = GetTime()
end

---LOOT_CLOSED.
function Fns.CloseCountedContainerWindow()
    if not countedWindowItemID then return end
    KeepContainerOpenCounted(countedWindowItemID)
    countedWindowItemID = nil
end

---The loot window of an open that a chat line counted: no second attempt, but a find in it counts,
---however late the window is. Lines that follow while it is open or just after it closes belong to it too.
function Fns.ProcessCountedContainerWindow(self, cItemID, now)
    KeepContainerOpenCounted(cItemID)
    if RT.lootWindowOpen then countedWindowItemID = cItemID end
    local counted = containerOpensCounted[cItemID] or 0
    if counted > 0 and containerOpensSettled[cItemID] == counted then
        -- The bag check gave up on this open too early: the item leaves when the window closes.
        containerOpensSettled[cItemID] = counted - 1
    end
    if not lastMiss or lastMiss.itemID ~= cItemID then return end
    local drops = {}
    for drop in pairs(lastMiss.added) do drops[#drops + 1] = drop end
    local found = Fns.BuildNpcLootFoundMap(drops, RT.lootSession.numLoot, RT.lootSession.slotData)
    for i = 1, #drops do
        if found[drops[i].itemID] then TakeBackMissForFind(self, drops[i].itemID, now) end
    end
end
