--[[
    Warband Nexus - trade probe (`/wn tradeprobe on|off|clear`). TEMPORARY.

    The planned trade recorder books an auction when its mail is taken. Whether the game still shows
    the invoice at that moment, what a "taken" mail looks like and which auction events arrive in
    which order can only be seen in the game. This probe writes those facts down; the recorder
    replaces it, and it goes away together with db.global.tradeProbe.

    Off by default. It only reads: it never takes, posts, buys, cancels or queries anything. Off
    means that no event is registered and an installed hook returns at once (a post-hook cannot be
    removed before the next /reload).

    Never stored: names, subjects, texts, links. Of a sender, buyer or seller only "was there" is
    kept. Safe() lets numbers and booleans through and nothing else.

    db.global.tradeProbe = { on = bool, lines = { line, ... }, dropped = n }, newest MAX_LINES kept.
    Every line: n (running number), t (time()), at (GetTime()), purse (own money, copper), and
      c = "<call>"   a call as the game made it, read right after it (post-hook)
      e = "<event>"  an event; `of` = number of the call before it
    The readings are described in TradeProbe_Mail.lua and TradeProbe_Auctions.lua.

    Signatures: Blizzard_APIDocumentationGenerated (AuctionHouse, MailInfo, EventUtils, PlayerScript)
    and the calls in Blizzard_MailFrame/MailFrame.lua and Blizzard_AuctionHouseFrame.lua;
    live 12.1.7 (71586) and forever 1.60.1 (71619), read 2026-12-23.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local issecretvalue = issecretvalue

local TradeProbe = {}
ns.TradeProbe = TradeProbe

-- One take writes up to 7 lines (call, 3 updates, answer, update after it, money) and a deletion 6:
-- 80 mails must not push out the auction house steps before them.
local MAX_LINES = 1500
local SECRET = "secret"

local ProbeEvents = {}
local parts = {}                -- what the two reading files hand in: { owner, calls, events, reset }
local hooked = false
local missingCalls = {}         -- calls this client does not have
local counter = 0
local lastCall                  -- number of the last recorded call
local lastPurse                 -- money at the last PLAYER_MONEY
local windowOpen = false        -- mailbox or auction house

-- ── Values ──

local function IsSecret(value)
    return (issecretvalue and issecretvalue(value)) and true or false
end

---Numbers and booleans pass; a string can hold a name, so it never does.
local function Safe(value)
    if IsSecret(value) then return SECRET end
    local kind = type(value)
    if kind == "number" or kind == "boolean" then return value end
    return nil
end

---A flag that the game gives as 1/nil or as true/false.
local function Flag(value)
    if IsSecret(value) then return SECRET end
    return (value and value ~= 0) and true or false
end

---Was a text there? The text itself is not kept.
local function Present(value)
    if IsSecret(value) then return SECRET end
    return type(value) == "string" and value ~= ""
end

-- ── Storage ──

local function Store()
    local global = WarbandNexus.db and WarbandNexus.db.global
    local store = global and global.tradeProbe
    return type(store) == "table" and store or nil
end

local function Lines()
    local store = Store()
    return store and type(store.lines) == "table" and store.lines or {}
end

local function IsOn()
    local store = Store()
    return store ~= nil and store.on == true
end

---@return number|nil the line's number, nil while the probe is off
local function Write(line)
    if not IsOn() then return nil end
    local store = Store()
    if type(store.lines) ~= "table" then store.lines = {} end
    counter = counter + 1
    line.n = counter
    line.t = time()
    line.at = math.floor(GetTime() * 100) / 100
    line.purse = Safe(GetMoney())
    if line.c then lastCall = counter end
    local lines = store.lines
    lines[#lines + 1] = line
    while #lines > MAX_LINES do
        table.remove(lines, 1)
        store.dropped = (store.dropped or 0) + 1
    end
    return counter
end

---The probe must never raise an error inside the game's own call. A failure is a line without the
---error's text, because that text can quote a value.
local function Guard(label, handler, ...)
    if not IsOn() then return end
    if not pcall(handler, ...) then
        pcall(Write, { e = "PROBE_ERROR", where = label })
    end
end

-- ── Hooks and events ──

---@param part table { owner = function returning the table that holds the calls, calls = { [name] = handler(...) }, events = { [name] = handler(event, ...) }, reset = function }
function TradeProbe:AddPart(part)
    parts[#parts + 1] = part
end

TradeProbe._bind = {
    IsSecret = IsSecret,
    Safe = Safe,
    Flag = Flag,
    Present = Present,
    Lines = Lines,
    Write = Write,
}

TradeProbe:AddPart({
    events = {
        MAIL_SHOW = function() windowOpen = true end,
        MAIL_CLOSED = function() windowOpen = false end,
        AUCTION_HOUSE_SHOW = function() windowOpen = true end,
        AUCTION_HOUSE_CLOSED = function() windowOpen = false end,
        PLAYER_MONEY = function(event)
            local before = lastPurse
            lastPurse = Safe(GetMoney())
            if windowOpen then Write({ e = event, of = lastCall, before = before }) end
        end,
    },
})

local function InstallHooks()
    if hooked then return end
    hooked = true
    for i = 1, #parts do
        local owner = parts[i].owner and parts[i].owner()
        for name, handler in pairs(parts[i].calls or {}) do
            if type(owner) == "table" and type(owner[name]) == "function" then
                hooksecurefunc(owner, name, function(...)
                    windowOpen = true
                    Guard(name, handler, ...)
                end)
            else
                missingCalls[#missingCalls + 1] = name
            end
        end
    end
end

---Every event once, with the handlers of all parts that want it.
local function EventHandlers()
    local handlers = {}
    for i = 1, #parts do
        for event, handler in pairs(parts[i].events) do
            handlers[event] = handlers[event] or {}
            table.insert(handlers[event], handler)
        end
    end
    return handlers
end

local function Start()
    InstallHooks()
    for i = 1, #parts do
        if parts[i].reset then parts[i].reset() end
    end
    lastCall, windowOpen = nil, false
    lastPurse = Safe(GetMoney())
    local lines = Lines()
    local last = lines[#lines]
    counter = last and last.n or 0

    local missing = {}
    for i = 1, #missingCalls do missing[i] = missingCalls[i] end
    for event, handlers in pairs(EventHandlers()) do
        if C_EventUtils.IsEventValid(event) then
            WarbandNexus.RegisterEvent(ProbeEvents, event, function(...)
                for i = 1, #handlers do Guard(event, handlers[i], ...) end
            end)
        else
            missing[#missing + 1] = event
        end
    end
    local version, build, _, toc = GetBuildInfo()
    Write({ e = "SESSION", version = version, build = build, toc = toc, lang = GetLocale(), missing = missing })
end

local function Stop()
    for event in pairs(EventHandlers()) do
        WarbandNexus.UnregisterEvent(ProbeEvents, event)
    end
end

-- ── Command ──

local function Text(key)
    return (ns.L and ns.L[key]) or key
end

---@param addon table WarbandNexus
---@param sub string|nil "on", "off", "clear"; anything else shows the state
function TradeProbe:HandleCommand(addon, sub)
    local global = addon.db and addon.db.global
    if not global then return end
    if IsSecret(sub) or type(sub) ~= "string" then sub = "" end
    sub = sub:lower()
    local message
    if sub == "on" then
        if not IsOn() then
            local store = Store() or { lines = {} }
            store.on = true
            global.tradeProbe = store
            Start()
        end
        message = Text("TRADE_PROBE_ON")
    elseif sub == "off" then
        if IsOn() then
            Stop()
            Store().on = false
        end
        message = Text("TRADE_PROBE_OFF")
    elseif sub == "clear" then
        if IsOn() then
            local store = Store()
            store.lines, store.dropped = {}, nil
        else
            global.tradeProbe = nil
        end
        message = Text("TRADE_PROBE_CLEARED")
    else
        local key = IsOn() and "TRADE_PROBE_STATUS_ON" or "TRADE_PROBE_STATUS_OFF"
        message = string.format(Text(key), #Lines(), MAX_LINES)
    end
    addon:Print("|cff00ccff[WN]|r " .. message)
end

-- Switched on before a /reload or logout: go on without a command.
WarbandNexus.RegisterEvent(ProbeEvents, "PLAYER_ENTERING_WORLD", function()
    WarbandNexus.UnregisterEvent(ProbeEvents, "PLAYER_ENTERING_WORLD")
    if IsOn() then Start() end
end)
