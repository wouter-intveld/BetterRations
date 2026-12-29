local ADDON, ns = ...
local BRAND = "|cffcda552Better|rRations"

local DEFAULTS = {
    buffFood = false, -- allow Well Fed food and drink in the eat and drink macros
    healthstone = true, -- use a healthstone from the eat macro in combat
    potions = false, -- healing potion in BR Eat and mana potion in BR Drink, in combat
    buffStat = "any", -- the Well Fed stat BR Buff Food looks for: a BUFF_STATS key
}

-- key: a stat in the buffs of Data.lua, and the word for it in the English Well
-- Fed text, such as "gain 15 stamina".
local BUFF_STATS = {
    { key = "any", label = "Any" },
    { key = "stamina", label = "Stamina" },
    { key = "spirit", label = "Spirit" },
    { key = "strength", label = "Strength" },
    { key = "agility", label = "Agility" },
    { key = "intellect", label = "Intellect" },
    { key = "attack", label = "Attack power" },
    { key = "spell", label = "Spell power" },
    { key = "healing", label = "Healing" },
}

-- empty is part of the saved macros: when changing one, add the old shape to
-- ownShapes, or the macros that hold it count as the player's own.
local KINDS = {
    -- placeholder: an item whose icon the empty macro shows; icon: an icon file to show instead
    { key = "eat", macro = "BR Eat", empty = "no food", placeholder = 4540 }, -- Tough Hunk of Bread
    { key = "drink", macro = "BR Drink", empty = "no drink", placeholder = 159 }, -- Refreshing Spring Water
    { key = "bandage", macro = "BR Bandage", empty = "no usable bandage", placeholder = 1251 }, -- Linen Bandage
    { key = "xp", macro = "BR XP Food", empty = "no XP food", icon = 894556 }, -- xp_icon, as on Well Fed XP Boost
    { key = "buff", macro = "BR Buff Food", empty = "no buff food", icon = 136000 }, -- spell_misc_food, as on Well Fed
}

-- Keys of best: the things a bag item can be good for.
local PICKS = { "eat", "drink", "bandage", "xp", "buff", "healthstone", "healthPotion", "manaPotion" }

local MAX_ACCOUNT_MACROS = Constants.MacroConsts.MAX_ACCOUNT_MACROS
local QUESTION_MARK_ICON = 134400 -- with #showtooltip the macro shows the item's own icon

local db

local perf = { scans = 0, edits = 0, last = 0, lastKB = 0, lastReason = "", slowest = 0, slowestReason = "" }

local function Print(msg)
    print(BRAND .. ": " .. msg)
end

local function Link(itemID)
    return select(2, C_Item.GetItemInfo(itemID)) or ("item " .. itemID)
end

---------------------------------------------------------------------------
-- Item classification, once per itemID: from Data.lua, or for items it does
-- not know from the tooltip, which is only understood in English.
---------------------------------------------------------------------------
---@class BRItemInfo
---@field health number
---@field mana number
---@field bandage number
---@field healthstone number
---@field healthPotion number
---@field manaPotion number
---@field wellFed boolean
---@field conjured boolean
---@field xp boolean Forever's Well Fed XP Boost food and drink
---@field wellFedMap number uiMapID where its Well Fed buff works (Sweetpaw Jam: Mount Hyjal), 0 when not zone-bound
---@field buffs table<string, number> what Well Fed gives: BUFF_STATS key -> amount

-- false marks an item with nothing to offer; nil means not parsed yet.
local itemCache = {} ---@type table<number, BRItemInfo|false>
local awaiting = {} -- item IDs whose data was requested from the server
local awaitingSpell = {} -- spell IDs of item use effects requested from the server
local giveUpAt = {} -- item ID -> when to stop waiting for its "Use:" line
local USE_LINE_WAIT = 120 -- seconds; the retries (RETRIES) take 127
local NO_BUFFS = {}

-- Asks the server for an item's data once: every stack of the item, and
-- every scan until it arrives, lands here.
local function RequestItem(id)
    if not awaiting[id] then
        awaiting[id] = true
        C_Item.RequestLoadItemDataByID(id)
    end
end

local function Number(s)
    return s and tonumber((s:gsub(",", ""))) or 0
end

-- From Data.lua, generated from the game's own data: works in every language.
---@return BRItemInfo|nil
local function FromData(id)
    local d = ns.DATA[id]
    if not d then return nil end
    return {
        health = d[1], mana = d[2], bandage = d[3], healthstone = d[4], healthPotion = d[5], manaPotion = d[6],
        wellFed = d[7], conjured = d[8], xp = d[9], wellFedMap = d[10], buffs = d[11] or NO_BUFFS,
    }
end

-- The tooltip's lines, or nil while the item is still loading. That can also
-- happen when the client reports the item as cached.
local function LoadedLines(data)
    if not data or not data.lines then return nil end
    for _, l in ipairs(data.lines) do
        if l.leftText == RETRIEVING_ITEM_INFO then return nil end
    end
    return data.lines
end

-- Fallback for items Data.lua does not know, from the English tooltip.
---@return BRItemInfo|false|nil info false when the item has no use, nil when its data is not loaded yet
local function ParseTooltip(id, bag, slot)
    if not C_Item.IsItemDataCachedByID(id) then
        -- The tooltip would only say "Retrieving item information".
        RequestItem(id)
        return nil
    end
    -- Recipes quote the tooltip of what they make, so judge by item class first.
    if select(6, C_Item.GetItemInfoInstant(id)) ~= Enum.ItemClass.Consumable then return false end
    -- After a cold start the "Use:" line stays missing until the item's spell
    -- is loaded, and the client does not load it by itself.
    local _, spellID = C_Item.GetItemSpell(id)
    if spellID and not C_Spell.IsSpellDataCached(spellID) then
        if not awaitingSpell[spellID] then
            awaitingSpell[spellID] = true
            C_Spell.RequestLoadSpellData(spellID)
        end
        return nil
    end
    local lines = LoadedLines(C_TooltipInfo.GetBagItem(bag, slot))
    if not lines then return nil end
    local parts = {}
    for _, l in ipairs(lines) do
        if l.leftText then parts[#parts + 1] = l.leftText end
    end
    local text = table.concat(parts, "\n")
    -- The "Use:" line or its text can still be missing here, even with the spell
    -- reported as loaded, so try again later: a result from this tooltip would be
    -- cached for the whole session. Some items never get one, so not forever.
    if spellID and not text:find("Use: *%S") then
        giveUpAt[id] = giveUpAt[id] or GetTime() + USE_LINE_WAIT
        if GetTime() < giveUpAt[id] then return nil end
        return false
    end
    local info = {
        health = 0, mana = 0, bandage = 0, healthstone = 0, healthPotion = 0, manaPotion = 0,
        wellFed = false, conjured = false, xp = false, wellFedMap = 0, buffs = {},
    }
    local name = parts[1] or ""
    -- Food and drink require sitting; this keeps potions and healthstones out.
    if text:find("seated") then
        info.health = Number(text:match("Restores ([%d%.,]+) health"))
        -- Anchored on "Restores": Well Fed lines like "gain 8 mana every 5 seconds" also say mana.
        info.mana = Number(text:match("Restores ([%d%.,]+) mana")
            or text:match("Restores [%d%.,]+ health and ([%d%.,]+) mana"))
        local lower = text:lower()
        info.wellFed = lower:find("well fed") ~= nil
        -- "...become well fed and gain 15 Stamina for 15 min."
        local buff = lower:match("well fed and (.-) for %d") or ""
        for _, s in ipairs(BUFF_STATS) do
            if buff:find(s.key, 1, true) then info.buffs[s.key] = Number(buff:match("([%d%.,]+)")) end
        end
        info.xp = text:find("experience gained from kills is increased") ~= nil
    elseif name:find("Healthstone") then
        info.healthstone = Number(text:match("[Rr]estores ([%d%.,]+)"))
    elseif name:find("Potion") then
        -- Potions restore a range; rank them by the low end.
        info.healthPotion = Number(text:match("Restores ([%d%.,]+) to [%d%.,]+ health"))
        info.manaPotion = Number(text:match("Restores ([%d%.,]+) to [%d%.,]+ mana"))
    end
    info.bandage = Number(text:match("Heals ([%d%.,]+) damage over"))
    for _, l in ipairs(parts) do
        if l == ITEM_CONJURED then info.conjured = true end
    end
    if info.health == 0 and info.mana == 0 and info.bandage == 0 and info.healthstone == 0
        and info.healthPotion == 0 and info.manaPotion == 0 then
        return false
    end
    return info
end

-- The tooltip parse reads English text only.
local ENGLISH = GetLocale():sub(1, 2) == "en"

-- Data.lua wins, so that an item counts the same in every language.
---@return BRItemInfo|false|nil info false when the item has no use, nil when its data is not loaded yet
local function ParseItem(id, bag, slot)
    local data = FromData(id)
    if data then return data end
    if not ENGLISH then return false end
    return ParseTooltip(id, bag, slot)
end

---------------------------------------------------------------------------
-- Picking the best item per kind
---------------------------------------------------------------------------
-- Whether the player is in this map or in a map inside it, such as a cave.
local function InMap(mapID)
    local id = C_Map.GetBestMapForUnit("player")
    while id and id ~= 0 do
        if id == mapID then return true end
        local m = C_Map.GetMapInfo(id)
        id = m and m.parentMapID
    end
    return false
end

-- Zone food: 1 in its zone, where its buff works; -1 elsewhere, so it is
-- kept for its zone and only used when nothing else is left. 0 for the rest.
local function ZoneRank(info)
    if info.wellFedMap == 0 then return 0 end
    return InMap(info.wellFedMap) and 1 or -1
end

-- In its zone, zone food only goes first where its buff counts. Elsewhere it is
-- kept in every kind.
local function KindRank(kind, rank)
    if rank == 1 and kind ~= "xp" and kind ~= "buff" then return 0 end
    return rank
end

-- Zone food is buff food only in its zone.
local function IsBuffFood(info, rank)
    return info.wellFed or rank == 1
end

-- How good an item is for a kind, 0 when it is no use for it under the current
-- settings. rank is its ZoneRank.
---@return number amount
---@return number|nil tiebreak decides between equal amounts, higher first
local function Amount(kind, info, rank)
    if kind == "eat" or kind == "drink" then
        if not db.buffFood and IsBuffFood(info, rank) then return 0 end
        return kind == "eat" and info.health or info.mana
    elseif kind == "xp" then
        -- The XP bonus is the same on all of them; the strongest restores the most.
        return info.xp and info.health + info.mana or 0
    elseif kind == "buff" then
        if not IsBuffFood(info, rank) then return 0 end
        local restores = info.health + info.mana
        if db.buffStat == "any" then return restores end
        return info.buffs[db.buffStat] or 0, restores
    elseif kind == "bandage" then
        return info.bandage
    elseif kind == "healthstone" then
        return db.healthstone and info.healthstone or 0
    elseif kind == "healthPotion" then
        return db.potions and info.healthPotion or 0
    elseif kind == "manaPotion" then
        return db.potions and info.manaPotion or 0
    end
    return 0
end

-- Best = the higher rank (KindRank), then most restored or the biggest buff; at equal
-- strength conjured wins (it vanishes on logout anyway), then the smallest stack.
local function Better(rank, amount, tiebreak, conjured, stack, b)
    if rank ~= b.rank then return rank > b.rank end
    if amount ~= b.amount then return amount > b.amount end
    if tiebreak ~= b.tiebreak then return tiebreak > b.tiebreak end
    if conjured ~= b.conjured then return conjured end
    return stack < b.stack
end

local best = {}    -- kind -> the record of its best item, this scan
local records = {} -- kind -> that record, reused from scan to scan
local seen = {} ---@type table<number, BRItemInfo> consumables in the bags right now
local smallest = {} ---@type table<number, number> itemID -> the size of its smallest stack
local unresolved = 0 -- items the last scan could not read yet

-- itemID -> true once the character meets every requirement on its tooltip.
-- Wiped when level or skills may have changed.
local meetsRequirements = {} ---@type table<number, boolean>

local function IsRed(c)
    return c and c.r > 0.99 and c.g < 0.2 and c.b < 0.2
end

-- The tooltip shows each requirement the character does not meet in red:
-- level, First Aid skill, class, race, reputation. In any client language.
---@return boolean|nil ok nil when the item data is not loaded yet
local function MeetsRequirements(id)
    local ok = meetsRequirements[id]
    if ok ~= nil then return ok end
    local lines = LoadedLines(C_TooltipInfo.GetItemByID(id))
    if not lines then return nil end
    ok = true
    for _, l in ipairs(lines) do
        if IsRed(l.leftColor) or IsRed(l.rightColor) then
            ok = false
            break
        end
    end
    -- A red line can be temporary, so only a yes is remembered.
    if ok then meetsRequirements[id] = true end
    return ok
end

-- IsUsableItem alone lets some items through that the character cannot use.
local function CanUse(id)
    -- Data.lua items skip the tooltip parse, so their data may not be loaded.
    -- Until it is, a no from IsUsableItem means nothing.
    if not C_Item.IsItemDataCachedByID(id) then
        RequestItem(id)
        unresolved = unresolved + 1
        return false
    end
    if not C_Item.IsUsableItem(id) then return false end
    local ok = MeetsRequirements(id)
    if ok == nil then unresolved = unresolved + 1 end
    return ok == true
end

local function ScanBags()
    wipe(best)
    wipe(seen)
    wipe(smallest)
    unresolved = 0
    for bag = 0, NUM_BAG_SLOTS do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local id = C_Container.GetContainerItemID(bag, slot)
            if id then
                local info = itemCache[id] ---@type BRItemInfo|false|nil
                if info == nil then
                    info = ParseItem(id, bag, slot)
                    itemCache[id] = info
                    if info == nil then unresolved = unresolved + 1 end
                end
                if info then
                    seen[id] = info
                    local stack = C_Container.GetContainerItemInfo(bag, slot).stackCount
                    smallest[id] = math.min(stack, smallest[id] or stack)
                end
            end
        end
    end
    for id, info in pairs(seen) do
        if CanUse(id) then
            local count, stack = C_Item.GetItemCount(id), smallest[id]
            local rank = ZoneRank(info)
            for _, key in ipairs(PICKS) do
                local amount, tiebreak = Amount(key, info, rank)
                tiebreak = tiebreak or 0
                if amount > 0 then
                    local cur, kindRank = best[key], KindRank(key, rank)
                    if not cur or Better(kindRank, amount, tiebreak, info.conjured, stack, cur) then
                        cur = cur or records[key] or {}
                        records[key] = cur
                        cur.itemID, cur.rank, cur.amount, cur.conjured = id, kindRank, amount, info.conjured
                        cur.tiebreak, cur.count, cur.stack = tiebreak, count, stack
                        best[key] = cur
                    end
                end
            end
        end
    end
end

local function OnCooldown(itemID)
    -- The C_Container function of this name may return nothing.
    local start, duration = C_Item.GetItemCooldown(itemID)
    -- Up to a global cooldown counts as ready: it is over by the next press.
    return duration > 1.5 and start + duration > GetTime()
end

-- What the macro uses in combat instead of food or drink: up to two items.
-- With two, the macro steps through them, healthstone first, then potions.
local function CombatItems(key)
    if key == "eat" then
        local stone, potion = best.healthstone, best.healthPotion
        -- /castsequence only moves on when a step succeeds, so a stone still
        -- cooling down from the last fight would keep the potion out of reach.
        if stone and potion and OnCooldown(stone.itemID) then stone = nil end
        return stone or potion, stone and potion or nil
    elseif key == "drink" then
        return best.manaPotion, nil
    end
    return nil, nil
end

---------------------------------------------------------------------------
-- Macros (account-wide). Macros can't be edited in combat.
---------------------------------------------------------------------------
local dirty = false

local warned = {} -- messages shown already; they would otherwise repeat at every scan

local function WarnOnce(msg)
    if not warned[msg] then Print(msg) end
    warned[msg] = true
end

-- A macro body without its item IDs and the addon's name, which earlier
-- versions coloured differently.
local function Shape(body)
    return (body:gsub("%s+$", ""):gsub("item:%d+", "item"):gsub("|cff%x+Better|?r?Rations|?r?: ", ""))
end

-- The shape of every body MacroBody can write, filled in below it. A macro of
-- another shape is the player's own, with the same name. The ones listed here
-- are from earlier versions: add the old shape when MacroBody changes.
local ownShapes = { ---@type table<string, boolean>
    ["#showtooltip\n/castsequence reset=combat item, item"] = true,
    ["#showtooltip\n/castsequence [combat] reset=combat item, item; item"] = true,
    ["#showtooltip [combat] item; item\n/castsequence [combat] reset=combat item, item\n"
        .. "/run if not InCombatLockdown() then print(\"no food\") end"] = true,
}

-- GetMacroIndexByName also finds character macros (indexes past the account
-- ones), and a player's own character macro of the same name is not ours.
local function AccountMacroIndex(name)
    local index = GetMacroIndexByName(name)
    if index <= MAX_ACCOUNT_MACROS then return index end
    for i = 1, (GetNumMacros()) do
        if GetMacroInfo(i) == name then return i end
    end
    return 0
end

-- icon is only given for empty macros; filled ones show their item via #showtooltip.
local function SetMacro(name, body, icon)
    local index = AccountMacroIndex(name)
    if index == 0 then
        local accountMacros = GetNumMacros()
        if accountMacros >= MAX_ACCOUNT_MACROS then
            WarnOnce("no free account macro slot; delete one for the BR macros")
            return
        end
        CreateMacro(name, icon or QUESTION_MARK_ICON, body, nil)
        perf.edits = perf.edits + 1
        return
    end
    local _, storedIcon, storedBody = GetMacroInfo(index)
    if not ownShapes[Shape(storedBody)] then
        WarnOnce(("your own macro %s is left alone; rename or delete it to let the addon use that name"):format(name))
        return
    end
    -- The client stores bodies with a trailing newline; compare without it.
    if storedBody:gsub("%s+$", "") ~= body or (icon and storedIcon ~= icon) then
        EditMacro(index, name, icon or QUESTION_MARK_ICON, body)
        perf.edits = perf.edits + 1
    end
end

-- Out of combat the macro says what is missing instead of spending a healthstone.
local function MissingLine(k)
    return ("/run if not InCombatLockdown() then print(\"%s: %s\") end"):format(BRAND, k.empty)
end

-- The macro for one kind: b its best item out of combat, c1 and c2 what it uses
-- in combat (CombatItems), entering true as combat starts. The client does not
-- redraw a macro's icon when combat starts, so [combat] icons stay on the
-- out-of-combat item: entering combat names the combat item in #showtooltip.
-- What it uses stays behind [combat], as this body can outlast the fight: it is
-- only replaced a moment after coming back to life or logging in.
local function MacroBody(k, b, c1, c2, entering)
    if c1 then
        local show = "#showtooltip"
        if entering then
            show = "#showtooltip item:" .. c1.itemID
        elseif not b then
            show = ("#showtooltip [combat] item:%d; item:%d"):format(c1.itemID, k.placeholder)
        end
        local use = "/use [combat] item:" .. c1.itemID
        if c2 then
            -- After its last step the sequence is back at the used-up healthstone and
            -- does nothing until the fight ends, hence the potion three times.
            use = ("/castsequence [combat] reset=combat item:%d, item:%d, item:%d, item:%d"):format(
                c1.itemID, c2.itemID, c2.itemID, c2.itemID)
        end
        -- Without food or drink the combat items stay combat-only.
        return show .. "\n" .. use .. (b and "; item:" .. b.itemID or "\n" .. MissingLine(k))
    elseif b and k.key == "bandage" then
        -- Right-click always bandages yourself; left-click keeps the usual target.
        return "#showtooltip\n/use [btn:2,@player][] item:" .. b.itemID
    elseif b then
        return "#showtooltip\n/use item:" .. b.itemID
    end
    return ("/run print(\"%s: %s\")"):format(BRAND, k.empty)
end

do
    local item = { itemID = 0 }
    for _, k in ipairs(KINDS) do
        for _, b in ipairs({ false, item }) do
            ownShapes[Shape(MacroBody(k, b))] = true
            if k.key == "eat" or k.key == "drink" then -- the kinds with CombatItems
                for _, c2 in ipairs({ false, item }) do
                    ownShapes[Shape(MacroBody(k, b, item, c2, false))] = true
                    ownShapes[Shape(MacroBody(k, b, item, c2, true))] = true
                end
            end
        end
    end
end

-- A freshly crafted or looted item can be unreadable for a moment (its data
-- or its spell not loaded yet). A scan that hit one is retried after 1, 2, 4...
-- seconds, about two minutes in all. Something new in the bags starts over at 1.
local RETRIES = 7
local retriesLeft = 0
local retryTimer, retryAt -- the next retry and when it is due
local Retry -- defined after Update; they call each other

local function Update(reason)
    -- No macro edits in combat, and on a flight path or while dead items are
    -- not usable, so a scan there would empty the macros. With the macro window
    -- open, any edit wipes what the player typed there and did not save yet.
    -- The update runs afterwards.
    if InCombatLockdown() or UnitOnTaxi("player") or UnitIsDeadOrGhost("player")
        or (MacroFrame and MacroFrame:IsShown()) then
        dirty = true
        return
    end
    dirty = false
    if reason ~= "retry" then retriesLeft = RETRIES end
    local t0, kb0 = debugprofilestop(), collectgarbage("count")
    ScanBags()
    -- Entering combat, which fires just before macros lock, swaps in the
    -- combat-only bodies (MacroBody); leaving combat restores the others.
    local entering = reason == "PLAYER_REGEN_DISABLED"
    for _, k in ipairs(KINDS) do
        local b = best[k.key]
        local c1, c2 = CombatItems(k.key)
        -- A fixed icon would override #showtooltip, so only a fully empty macro gets one;
        -- a combat-only macro names the placeholder in its #showtooltip line instead.
        local icon = not (b or c1) and (k.icon or C_Item.GetItemIconByID(k.placeholder)) or nil
        SetMacro(k.macro, MacroBody(k, b, c1, c2, entering), icon)
    end
    if entering then dirty = true end -- restore the normal bodies after the fight
    local ms = debugprofilestop() - t0
    perf.scans = perf.scans + 1
    perf.last, perf.lastKB, perf.lastReason = ms, collectgarbage("count") - kb0, reason
    if ms > perf.slowest then perf.slowest, perf.slowestReason = ms, reason end
    if unresolved > 0 and retriesLeft > 0 then
        local delay = 2 ^ (RETRIES - retriesLeft)
        if not retryTimer or GetTime() + delay < retryAt then
            if retryTimer then retryTimer:Cancel() end
            retriesLeft = retriesLeft - 1
            retryAt = GetTime() + delay
            retryTimer = C_Timer.NewTimer(delay, Retry)
        end
    end
end

function Retry()
    retryTimer = nil
    Update("retry")
end

-- Bag events come in bursts; update once shortly after.
local pending, pendingReason = false, ""

local function RunPending()
    pending = false
    Update(pendingReason)
end

local function RequestUpdate(reason)
    if pending then return end
    pending, pendingReason = true, reason
    C_Timer.After(0.5, RunPending)
end

EventUtil.ContinueOnAddOnLoaded("Blizzard_MacroUI", function()
    MacroFrame:HookScript("OnHide", function()
        if dirty then RequestUpdate("macro window closed") end
    end)
end)


---------------------------------------------------------------------------
-- Settings panel
---------------------------------------------------------------------------
local settingsCategory

local function RegisterSettings()
    local category = Settings.RegisterVerticalLayoutCategory(BRAND)
    local function Checkbox(key, name, tooltip)
        local setting = Settings.RegisterProxySetting(category, "BR_" .. key, Settings.VarType.Boolean, name,
            DEFAULTS[key], function() return db[key] end, function(value)
                db[key] = value
                Update("settings")
            end)
        Settings.CreateCheckbox(category, setting, tooltip)
    end
    Checkbox("buffFood", "Buff food and drink",
        "Let BR Eat and BR Drink use food and drink that make you Well Fed. Off keeps them for when you want the buff.")
    local stat = Settings.RegisterProxySetting(category, "BR_buffStat", Settings.VarType.String, "Buff Food stat",
        DEFAULTS.buffStat, function() return db.buffStat end, function(value)
            db.buffStat = value
            Update("settings")
        end)
    Settings.CreateDropdown(category, stat, function()
        local container = Settings.CreateControlTextContainer()
        for _, s in ipairs(BUFF_STATS) do container:Add(s.key, s.label) end
        return container:GetData()
    end, "The Well Fed stat BR Buff Food looks for. Any picks the buff food that restores the most.")
    Checkbox("healthstone", "Healthstone in combat",
        "In combat, BR Eat uses your best healthstone instead of food.")
    Checkbox("potions", "Potions in combat",
        "In combat, BR Eat uses your best healing potion (after a healthstone, if you have one) and BR Drink your best mana potion.")
    Settings.RegisterAddOnCategory(category)
    settingsCategory = category
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
SLASH_BETTERRATIONS1 = "/br"
SLASH_BETTERRATIONS2 = "/betterrations"
SlashCmdList.BETTERRATIONS = function(msg)
    local cmd, arg = (msg or ""):lower():match("^(%S*)%s*(%S*)")
    if cmd == "buff" then
        db.buffFood = not db.buffFood
        Print("buff food and drink " .. (db.buffFood and "on" or "off"))
        Update("buff")
    elseif cmd == "buffstat" then
        for _, s in ipairs(BUFF_STATS) do
            if s.key == arg then db.buffStat = arg end
        end
        if db.buffStat ~= arg then
            local keys = {}
            for _, s in ipairs(BUFF_STATS) do keys[#keys + 1] = s.key end
            Print("buff stats: " .. table.concat(keys, ", "))
        end
        Print("BR Buff Food stat: " .. db.buffStat)
        Update("buffstat")
    elseif cmd == "healthstone" then
        db.healthstone = not db.healthstone
        Print("healthstone in combat " .. (db.healthstone and "on" or "off"))
        Update("healthstone")
    elseif cmd == "potions" then
        db.potions = not db.potions
        Print("potions in combat " .. (db.potions and "on" or "off"))
        Update("potions")
    elseif cmd == "options" or cmd == "config" then
        Settings.OpenToCategory(settingsCategory:GetID())
    elseif cmd == "perf" then
        if arg == "reset" then
            perf.scans, perf.edits, perf.slowest, perf.slowestReason = 0, 0, 0, ""
        end
        local cached, useful = 0, 0
        for _, v in pairs(itemCache) do
            cached = cached + 1
            if v then useful = useful + 1 end
        end
        UpdateAddOnMemoryUsage()
        Print(("memory %.1f KB, %d items cached (%d consumables, %d unresolved), %d scans, %d macro edits"):format(
            GetAddOnMemoryUsage(ADDON), cached, useful, unresolved, perf.scans, perf.edits))
        Print(("scan: last %.2f ms / %.1f KB (%s), slowest %.2f ms (%s)"):format(
            perf.last, perf.lastKB, perf.lastReason, perf.slowest, perf.slowestReason))
        if C_AddOnProfiler and C_AddOnProfiler.IsEnabled and C_AddOnProfiler.IsEnabled()
            and Enum.AddOnProfilerMetric then
            local metric = Enum.AddOnProfilerMetric
            Print(("cpu recent avg %.3f ms/frame, peak %.3f ms"):format(
                C_AddOnProfiler.GetAddOnMetric(ADDON, metric.RecentAverageTime),
                C_AddOnProfiler.GetAddOnMetric(ADDON, metric.PeakTime)))
        end
    elseif cmd == "" or cmd == "status" then
        wipe(warned) -- asking for the status shows the warnings again
        Update("status")
        if dirty then -- Update left the scan for later
            local scanned = next(best) ~= nil
            Print("cannot check your bags in combat, on a flight path, while dead or with the macro window open"
                .. (scanned and "; these are the last results" or ""))
            if not scanned then return end
        end
        for _, k in ipairs(KINDS) do
            local b = best[k.key]
            local c1, c2 = CombatItems(k.key)
            if b then
                Print(("%s: %s (%g, %d in bags)"):format(k.macro, Link(b.itemID), b.amount, b.count))
            else
                Print(k.macro .. ": " .. k.empty)
            end
            if c1 then
                local line = ("%s in combat: %s (%s, %d in bags)"):format(k.macro, Link(c1.itemID), c1.amount, c1.count)
                if c2 then
                    line = line .. (", then %s (%s, %d in bags)"):format(Link(c2.itemID), c2.amount, c2.count)
                end
                Print(line)
            end
        end
    else
        Print("commands:")
        print("  /br - show the chosen items")
        print("  /br options - open the settings")
        print("  /br perf - scan count, timing and memory; add reset to zero the counters")
        print("  /br buff - toggle Well Fed food and drink (now " .. (db.buffFood and "on" or "off") .. ")")
        print("  /br buffstat <stat> - the Well Fed stat for BR Buff Food (now " .. db.buffStat .. ")")
        print("  /br healthstone - toggle the healthstone in combat (now " .. (db.healthstone and "on" or "off") .. ")")
        print("  /br potions - toggle potions in combat (now " .. (db.potions and "on" or "off") .. ")")
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        BetterRationsDB = BetterRationsDB or {}
        db = BetterRationsDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        if db.buffStat == "mana" then db.buffStat = DEFAULTS.buffStat end -- an option of earlier versions
        frame:UnregisterEvent("ADDON_LOADED")
        RegisterSettings()
        for _, e in ipairs({
            "PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "PLAYER_LEVEL_UP",
            "SKILL_LINES_CHANGED", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "PLAYER_CONTROL_GAINED",
            "PLAYER_ALIVE", "PLAYER_UNGHOST", "ZONE_CHANGED_NEW_AREA",
            "ITEM_DATA_LOAD_RESULT", "SPELL_DATA_LOAD_RESULT",
        }) do
            frame:RegisterEvent(e)
        end
        return
    end
    -- After a load that failed, or succeeded without the data being there, the
    -- next retry asks again: scanning now would ask at once, without end.
    if event == "ITEM_DATA_LOAD_RESULT" then
        -- Other addons request item data too; only act on our own requests.
        if awaiting[arg1] then
            awaiting[arg1] = nil
            if arg2 and C_Item.IsItemDataCachedByID(arg1) then RequestUpdate(event) end
        end
        return
    end
    if event == "SPELL_DATA_LOAD_RESULT" then
        if awaitingSpell[arg1] then
            awaitingSpell[arg1] = nil
            if arg2 and C_Spell.IsSpellDataCached(arg1) then RequestUpdate(event) end
        end
        return
    end
    if event == "PLAYER_REGEN_DISABLED" then
        Update(event) -- immediately: a debounced update would land after the lock
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        if dirty then Update(event) end
        return
    end
    if event == "PLAYER_ENTERING_WORLD" and arg1 then
        -- On a cold login, items can read as unusable for a few seconds
        -- (level and skills not known yet); scan again once that settles.
        C_Timer.After(5, function()
            wipe(meetsRequirements)
            RequestUpdate("login")
        end)
    end
    if event == "PLAYER_LEVEL_UP" or event == "PLAYER_CONTROL_GAINED"
        or event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        -- Usability lags a level-up, landing and coming back to life by a moment.
        C_Timer.After(1, function()
            wipe(meetsRequirements)
            RequestUpdate(event)
        end)
        return
    end
    if event == "SKILL_LINES_CHANGED" then wipe(meetsRequirements) end
    RequestUpdate(event)
end)
