--[[
    Warband Nexus - trade probe: auction house calls and events. TEMPORARY, see TradeProbe.lua.

    Calls: what was posted, bought or canceled, with the deposit or cancel cost the game names right
    after the call; `purse` is then usually still the money before it. PLAYER_MONEY shows it after.
    Events: `id` = auction number, `of` = number of the last call here.
    OWNED_AUCTIONS_UPDATED: only when the game itself loads the player's auctions. Rows are written
    if they are new or changed; `gone` = numbers that are missing in a second complete list. The
    first list of a session is only counted, except for auctions this probe wrote about before.
]]

local _, ns = ...

local TradeProbe = ns.TradeProbe
local B = assert(TradeProbe and TradeProbe._bind, "TradeProbe_Auctions: load TradeProbe.lua first")

local IsSecret = B.IsSecret
local Safe = B.Safe
local Lines = B.Lines
local Write = B.Write

local MAX_ROWS = 20

local lastTrade                 -- number of the last post, buy or cancel call
local ownedSeen, ownedFull      -- the last list: [auction number] = look, and whether it was complete

local function ReadOwned(info)
    if IsSecret(info) or type(info) ~= "table" then return nil end
    local key = info.itemKey
    if IsSecret(key) or type(key) ~= "table" then key = {} end
    return {
        id = Safe(info.auctionID),
        item = Safe(key.itemID),
        ilvl = Safe(key.itemLevel),
        suffix = Safe(key.itemSuffix),
        pet = Safe(key.battlePetSpeciesID),
        status = Safe(info.status),
        qty = Safe(info.quantity),
        left = Safe(info.timeLeftSeconds),
        bid = Safe(info.bidAmount),
        buyout = Safe(info.buyoutAmount),
    }
end

---@return table|nil list nil = not readable
local function OwnedList()
    local list = C_AuctionHouse.GetOwnedAuctions()
    if IsSecret(list) or type(list) ~= "table" then return nil end
    return list
end

local function OwnedAuction(auctionID)
    local list = OwnedList()
    if not list or type(auctionID) ~= "number" then return nil end
    for i = 1, #list do
        local row = ReadOwned(list[i])
        if row and row.id == auctionID then return row end
    end
    return nil
end

---A number the game may refuse to give; refused = absent.
local function Ask(read, ...)
    local ok, value = pcall(read, ...)
    if not ok then return nil end
    return Safe(value)
end

local function WriteCall(call, line)
    line.c = call
    lastTrade = Write(line) or lastTrade
end

local function OnPostItem(call, location, duration, quantity, bid, buyout)
    WriteCall(call, {
        item = Ask(C_Item.GetItemID, location),
        duration = Safe(duration),
        qty = Safe(quantity),
        bid = Safe(bid),
        buyout = Safe(buyout),
        deposit = Ask(C_AuctionHouse.CalculateItemDeposit, location, duration, quantity),
    })
end

local function OnPostCommodity(call, location, duration, quantity, unitPrice)
    local item = Ask(C_Item.GetItemID, location)
    WriteCall(call, {
        item = item,
        duration = Safe(duration),
        qty = Safe(quantity),
        unit = Safe(unitPrice),
        deposit = type(item) == "number"
            and Ask(C_AuctionHouse.CalculateCommodityDeposit, item, duration, quantity) or nil,
    })
end

local function OnBuyCommodity(call, itemID, quantity)
    WriteCall(call, { item = Safe(itemID), qty = Safe(quantity) })
end

local function OnPlaceBid(call, auctionID, amount)
    WriteCall(call, { id = Safe(auctionID), bid = Safe(amount) })
end

local function OnCancel(call, auctionID)
    WriteCall(call, {
        id = Safe(auctionID),
        cost = Ask(C_AuctionHouse.GetCancelCost, auctionID),
        owned = OwnedAuction(Safe(auctionID)),
    })
end

local CALL_HANDLERS = {
    PostItem = OnPostItem,
    ConfirmPostItem = OnPostItem,
    PostCommodity = OnPostCommodity,
    ConfirmPostCommodity = OnPostCommodity,
    PlaceBid = OnPlaceBid,
    StartCommoditiesPurchase = OnBuyCommodity,
    ConfirmCommoditiesPurchase = OnBuyCommodity,
    CancelAuction = OnCancel,
}

---Auctions the probe wrote about, so that a list read after a /reload still shows them.
local function KnownAuctions()
    local known, lines = {}, Lines()
    for i = 1, #lines do
        local id = lines[i].id
        if type(id) == "number" then known[id] = true end
    end
    return known
end

local function OnOwnedAuctions(event)
    local list = OwnedList()
    if not list then return end
    local full = Safe(C_AuctionHouse.HasFullOwnedAuctionResults())
    local before = ownedSeen
    local known = before or KnownAuctions()
    local seen, rows, gone, more = {}, {}, {}, 0
    for i = 1, #list do
        local row = ReadOwned(list[i])
        if row and row.id then
            local look = table.concat({ tostring(row.status), tostring(row.qty), tostring(row.bid),
                tostring(row.buyout) }, ":")
            seen[row.id] = look
            local wanted
            if before then wanted = known[row.id] ~= look else wanted = known[row.id] end
            if wanted and #rows < MAX_ROWS then
                rows[#rows + 1] = row
            elseif wanted then
                more = more + 1
            end
        end
    end
    if before and ownedFull == true and full == true then
        for id in pairs(before) do
            if not seen[id] then
                if #gone < MAX_ROWS then gone[#gone + 1] = id else more = more + 1 end
            end
        end
    end
    ownedSeen, ownedFull = seen, full
    if not before or #rows > 0 or #gone > 0 then
        Write({ e = event, of = lastTrade, first = not before, full = full, total = #list, rows = rows,
            gone = gone, more = more })
    end
end

-- Payload fields in their order; false = a value that is not written (a text).
local EVENT_FIELDS = {
    AUCTION_HOUSE_AUCTION_CREATED = { "id" },
    AUCTION_CANCELED = { "id" },
    AUCTION_HOUSE_AUCTIONS_EXPIRED = { "id" },
    AUCTION_HOUSE_PURCHASE_COMPLETED = { "id" },
    ITEM_PURCHASED = { "item" },
    COMMODITY_PURCHASED = { "item", "qty" },
    COMMODITY_PURCHASE_SUCCEEDED = {},
    COMMODITY_PURCHASE_FAILED = {},
    COMMODITY_PRICE_UPDATED = { "unit", "sum" },
    AUCTION_MULTISELL_START = { "qty" },
    AUCTION_MULTISELL_UPDATE = { "made", "qty" },
    AUCTION_MULTISELL_FAILURE = {},
    AUCTION_HOUSE_POST_ERROR = {},
    AUCTION_HOUSE_SHOW_ERROR = { "code" },
    AUCTION_HOUSE_SHOW_NOTIFICATION = { "code" },
    AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION = { "code", false, "id" },
}

local function OnAuctionEvent(event, ...)
    local fields = EVENT_FIELDS[event]
    local line = { e = event, of = lastTrade }
    for i = 1, #fields do
        if fields[i] then line[fields[i]] = Safe((select(i, ...))) end
    end
    Write(line)
end

local calls, events = {}, { OWNED_AUCTIONS_UPDATED = OnOwnedAuctions }
for name, handler in pairs(CALL_HANDLERS) do
    calls[name] = function(...) handler(name, ...) end
end
for event in pairs(EVENT_FIELDS) do events[event] = OnAuctionEvent end

TradeProbe:AddPart({
    owner = function() return C_AuctionHouse end,
    calls = calls,
    events = events,
    reset = function() lastTrade, ownedSeen, ownedFull = nil, nil, nil end,
})
