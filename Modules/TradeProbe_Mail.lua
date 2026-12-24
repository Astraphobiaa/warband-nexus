--[[
    Warband Nexus - trade probe: what a mail looks like when it is taken. TEMPORARY, see TradeProbe.lua.

    A line is written at the call, at the next inbox updates and at the game's answer. Its fields:
      i      place in the mailbox; slot = attachment of the call
      inbox  mails in the box
      equal  mails that look exactly like the taken one did (the look is compared in memory only)
      same   the mail now at that place still looks like it
      mail   header; false = no mail at that place. sender = was a sender named
      first  first attachment; false = none
      kind   which auction mail, from the subject; absent = not recognized
      inv    invoice; false = none. party = was the buyer or seller named, named = was the item named
      text, inv2  only at the take of an auction mail: after GetInboxText
    `of` is the call an answer belongs to. The game does not say which; it is taken in order, so it
    is a guess whenever `open` (takes without an answer) is above 1.

    GetInboxText marks a mail as read. It is called once per take and only for auction house mails.
]]

local _, ns = ...

local TradeProbe = ns.TradeProbe
local B = assert(TradeProbe and TradeProbe._bind, "TradeProbe_Mail: load TradeProbe.lua first")

local IsSecret = B.IsSecret
local Safe = B.Safe
local Flag = B.Flag
local Present = B.Present
local Write = B.Write

local MAX_ATTACHMENTS = 16      -- ATTACHMENTS_MAX_RECEIVE in MailFrame.lua
local MAX_UPDATES = 3           -- inbox updates written per take before the game's answer
local MAX_OPEN_TAKES = 20

local openTakes = {}

local MAIL_SUBJECTS = {
    { "sold", "AUCTION_SOLD_MAIL_SUBJECT" },
    { "won", "AUCTION_WON_MAIL_SUBJECT" },
    { "expired", "AUCTION_EXPIRED_MAIL_SUBJECT" },
    { "canceled", "AUCTION_REMOVED_MAIL_SUBJECT" },
    { "outbid", "AUCTION_OUTBID_MAIL_SUBJECT" },
    { "pending", "AUCTION_INVOICE_MAIL_SUBJECT" },
}

---Which auction house mail the subject belongs to. Only for mails nobody can answer: a player can
---write the same subject. (Korean uses one subject for sold and won; the invoice tells them apart.)
local function SubjectKind(subject, canReply)
    if IsSecret(subject) or Flag(canReply) ~= false or type(subject) ~= "string" then return nil end
    for i = 1, #MAIL_SUBJECTS do
        local pattern = _G[MAIL_SUBJECTS[i][2]]
        local first, last
        if type(pattern) == "string" then first, last = pattern:find("%%[%d$]*s") end
        if first then
            local before, after = pattern:sub(1, first - 1), pattern:sub(last + 1)
            if #before + #after > 0 and #subject >= #before + #after
                and subject:sub(1, #before) == before
                and (after == "" or subject:sub(-#after) == after) then
                return MAIL_SUBJECTS[i][1]
            end
        end
    end
    return nil
end

---Item and pet species number out of a link. The link itself is not kept: it can name a crafter.
local function LinkIDs(link)
    if IsSecret(link) or type(link) ~= "string" then return nil, nil end
    return tonumber(link:match("item:(%d+)")), tonumber(link:match("battlepet:(%d+)"))
end

---@return table|false mail false = nothing at this place
---@return string|nil kind
---@return string|nil look for comparing in memory, holds texts, never stored
local function ReadHeader(index)
    local _, _, sender, subject, money, cod, _, items, wasRead, returned, _, canReply, gm, quantity, link =
        GetInboxHeaderInfo(index)
    if not IsSecret(money) and money == nil then return false, nil, nil end
    local item, pet = LinkIDs(link)
    local mail = {
        money = Safe(money),
        cod = Safe(cod),
        items = Safe(items),
        read = Flag(wasRead),
        returned = Flag(returned),
        reply = Flag(canReply),
        gm = Flag(gm),
        qty = Safe(quantity),
        item = item,
        pet = pet,
        sender = Present(sender),
    }
    local look
    if not (IsSecret(sender) or IsSecret(subject) or IsSecret(money) or IsSecret(items) or IsSecret(link)) then
        look = table.concat({ tostring(sender), tostring(subject), tostring(money), tostring(items),
            tostring(link) }, "\031")
    end
    return mail, SubjectKind(subject, canReply), look
end

local function ReadFirstAttachment(index)
    for slot = 1, MAX_ATTACHMENTS do
        local _, itemID, _, count = GetInboxItem(index, slot)
        if IsSecret(itemID) or itemID then
            return { slot = slot, id = Safe(itemID), qty = Safe(count) }
        end
    end
    return false
end

local INVOICE_TYPES = { buyer = true, seller = true, seller_temp_invoice = true }

local function ReadInvoice(index)
    local kind, itemName, playerName, bid, buyout, deposit, consignment, _, _, _, count, commerce =
        GetInboxInvoiceInfo(index)
    if IsSecret(kind) then
        kind = Safe(kind)
    elseif not kind then
        return false
    elseif not INVOICE_TYPES[kind] then
        kind = "other"
    end
    return {
        type = kind,
        named = Present(itemName),
        party = Present(playerName),
        bid = Safe(bid),
        buyout = Safe(buyout),
        deposit = Safe(deposit),
        cut = Safe(consignment),
        count = Safe(count),
        commerce = Flag(commerce),
    }
end

local function InboxCount()
    local count = GetInboxNumItems()
    return Safe(count)
end

local function CountEqual(look)
    local total = InboxCount()
    if not look or type(total) ~= "number" then return nil end
    local equal = 0
    for i = 1, total do
        local _, _, other = ReadHeader(i)
        if other == look then equal = equal + 1 end
    end
    return equal
end

local function OnCall(call, isTake, index, slot)
    local line = { c = call, i = Safe(index), slot = Safe(slot), inbox = InboxCount() }
    if type(line.i) ~= "number" then
        Write(line)
        return
    end
    local look
    line.mail, line.kind, look = ReadHeader(index)
    if line.mail then
        line.first = ReadFirstAttachment(index)
        line.equal = CountEqual(look)
        line.inv = ReadInvoice(index)
        if isTake and (line.kind or line.inv) then
            local body, _, _, _, isInvoice = GetInboxText(index)
            line.text = { body = Present(body), invoice = Flag(isInvoice) }
            line.inv2 = ReadInvoice(index)
        end
    end
    local number = Write(line)
    if not number then return end
    openTakes[#openTakes + 1] = { n = number, i = index, look = look, updates = 0 }
    if #openTakes > MAX_OPEN_TAKES then table.remove(openTakes, 1) end
end

---The same place in the mailbox again, after the game said something.
local function WriteAfter(event, take, itemID)
    local line = { e = event, of = take.n, open = #openTakes, i = take.i, item = Safe(itemID), inbox = InboxCount() }
    local look
    line.mail, line.kind, look = ReadHeader(take.i)
    if line.mail then
        line.first = ReadFirstAttachment(take.i)
        line.inv = ReadInvoice(take.i)
        if look and take.look then line.same = look == take.look end
    end
    line.equal = CountEqual(take.look)
    Write(line)
end

---A take is finished with the first update after its answer. Loading a text can cause an update of
---its own, so one update alone does not finish it.
local function OnInboxUpdate(event)
    local waiting = {}
    for i = 1, #openTakes do
        local take = openTakes[i]
        take.updates = take.updates + 1
        if take.answered or take.updates <= MAX_UPDATES then WriteAfter(event, take) end
        if not take.answered then waiting[#waiting + 1] = take end
    end
    openTakes = waiting
end

local function OnAnswer(event, itemID)
    local take = openTakes[#openTakes]
    for i = 1, #openTakes do
        if not openTakes[i].answered then
            take = openTakes[i]
            break
        end
    end
    -- Without a take it belongs to something else, for example a mail that was sent.
    if not take then return end
    take.answered = true
    WriteAfter(event, take, itemID)
end

local function Reset()
    openTakes = {}
end

TradeProbe:AddPart({
    owner = function() return _G end,
    calls = {
        TakeInboxMoney = function(...) OnCall("TakeInboxMoney", true, ...) end,
        TakeInboxItem = function(...) OnCall("TakeInboxItem", true, ...) end,
        AutoLootMailItem = function(...) OnCall("AutoLootMailItem", true, ...) end,
        DeleteInboxItem = function(...) OnCall("DeleteInboxItem", false, ...) end,
    },
    events = {
        MAIL_INBOX_UPDATE = OnInboxUpdate,
        MAIL_SUCCESS = OnAnswer,
        MAIL_FAILED = OnAnswer,
        MAIL_CLOSED = Reset,
    },
    reset = Reset,
})
