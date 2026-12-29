-- Synthetic equipment, bag, bank, auction, vendor and inspection panes.
local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot=...
local function value(name) return info[widget(name)].value end
cfg.itemOverlayEnabled=false
cfg.showGroup=true
boot()
-- Mock the native inspection window. Slot 0 has no declared dimensions.
local windows={}
local function child(parent,name)
    local w=makeWidget(name,parent)
    info[w].children={}
    if parent then info[parent].children[name]=w end
    return w
end
function methods:GetChildUnchecked(name,recursive)
    local children=info[self].children or {}
    if children[name] then return children[name] end
    if recursive then
        for _,w in pairs(children) do
            local result=w:GetChildUnchecked(name,true)
            if result then return result end
        end
    end
end
function methods:SetOnShowNotification() end
function methods:GetVariant() return info[self].variant or 0 end
function methods:AddChild(root) info[root].parent=self;info[self].overlay=root end
function methods:GetSmartPlacementPlain() return {sizeX=46,sizeY=44} end
function methods:SetFormat(fmt) info[self].format=fmt end
common.GetAddonMainForm=function(name) return windows[name] end
local inspect=child(nil,"InspectCharacter")
windows.InspectCharacter=inspect
local window=child(inspect,"MainPanel")
local primary=child(window,"Primary")
local equipment=child(primary,"EquipmentPanel")
local tab=child(child(primary,"RitualPanel"),"Base")
local helm=child(equipment,"EquipmentSlot01")
local armor=child(equipment,"EquipmentSlot04")
local function overlay(w) return assert(info[w].overlay):GetName() end
local function badge(w,k) return overlay(w)..k end
local function refresh(e) fire(e or "EVENT_UNIT_EQUIPMENT_CHANGED",{});diagnostic() end
local allowed,who,inspected,preset=true,2,true,nil
local normal={[0]=10,[3]=11}
local ritual={[0]=101,[3]=102}
local inventories={[70]=normal,[71]=ritual,[73]={}}
local calls=0
avatar.IsInspectAllowed=function() return allowed end
avatar.GetInspectInfo=function() assert(allowed);return {playerId=who} end
avatar.IsTargetInspected=function() return inspected end
avatar.GetTarget=function() return 2 end
unit.GetRitualActivePreset=function(id) assert(id==2 or id==3);return preset end
unit.GetEquipmentItemIds=function(player,container)
    calls=calls+1
    assert(player==(who or 2) and allowed)
    return inventories[container]
end
unit.GetEquipmentItemId=function(player,slot,container)
    assert(player==(who or 2) and allowed)
    if container==70 and slot==3 then return 11 end
end
ITEM_CONT_EQUIPMENT,ITEM_CONT_EQUIPMENT_RITUAL=70,71
ITEM_CONT_EQUIPMENT_RITUAL_1,ITEM_CONT_EQUIPMENT_RITUAL_2,ITEM_CONT_EQUIPMENT_RITUAL_3=72,73,74
DUMMY_TYPE_SECONDARY,DUMMY_TYPE_TERTIARY,DUMMY_TYPE_QUATERNARY=8,9,10
for i,k in ipairs({"HELM","MANTLE","CLOAK","ARMOR","GLOVES","BELT","PANTS","BOOTS","EARRING2","EARRING1",
    "NECKLACE","TABARD","SHIRT","BRACERS","RING1","RING2","MAINHAND","RANGED","OFFHAND","AMMO",
    "DEATHINSURANCE","TRINKET","POWEREDLSWEAPON","ARTIFACT1","ARTIFACT2","ARTIFACT3"}) do
    _G["DRESS_SLOT_"..k]=i-1
end
ENUM_FloatingBudgetType_OffenceBudget,ENUM_FloatingBudgetType_DefenceBudget,ENUM_FloatingBudgetType_MainBudget=3,4,5
itemLib={
    GetBudgets=function(id)
        if id==10 then return {[3]=104.6} elseif id==11 then return {[4]=101} end
    end,
    GetSetBonusInfo=function(id)
        if id>=100 then return {hasSetBonus=true,name="Aspect Storm"} end
    end
}
click("hud_SideNav_items")
click("hud_ItemOverlayToggle")
refresh("EVENT_INSPECT_STARTED")
local n=overlay(helm)
assert(value(badge(helm,"upgrade"))=="105%")
assert(value(badge(armor,"upgrade"))=="101%")
assert(info[widget(n)].placement.sizeX==46 and info[widget(n)].placement.sizeY==44)
assert(not shown(badge(armor,"set")))
info[tab].variant=1
refresh()
assert(overlay(helm)==n and shown(badge(helm,"set")) and not shown(badge(helm,"upgrade")))
assert(value(badge(helm,"set"))=="Storm")
assert(info[widget(badge(helm,"set"))].format:find("0xffffff35",1,true))
preset=9
refresh("EVENT_EQUIPMENT_ACTIVE_PRESET_CHANGED")
assert(shown(badge(helm,"set")))
inventories[73]={[0]=103}
refresh()
assert(info[widget(badge(helm,"set"))].format:find("0xffff4545",1,true))
assert(not shown(overlay(armor)))
click("hud_ItemOverlay_set")
assert(not shown(overlay(helm)))
click("hud_ItemOverlay_set")
assert(shown(overlay(helm)))
print("PASS: enemy upgrade, actual slot dimensions, delayed ritual data, active preset fallback, set colors and toggle")
info[tab].variant=0
who=3
normal[3]=nil
refresh()
assert(shown(badge(armor,"upgrade")) and not shown(badge(helm,"set")))
who=nil;refresh()
assert(shown(badge(armor,"upgrade")))
inspected=false;refresh("EVENT_INSPECT_FINISHED")
assert(not shown(overlay(armor)) and not shown(overlay(helm)))
who=2;allowed=false
local before=calls
refresh("EVENT_INSPECT_STARTED")
assert(calls==before and not shown(overlay(helm)))
assert(value("hud_InspectEquipmentStatus")~="")
allowed=true;refresh()
assert(shown(overlay(helm)))
widget(overlay(helm)):Show(false)
refresh()
assert(shown(overlay(helm)))
window:Show(false)
fire("EVENT_WIDGET_SHOW_CHANGED",{widget=window})
assert(not info[widget(n)].visible)
print("PASS: single-slot lookup, friendly inspection, restricted inspection, no stale labels after close")

-- Empty preset list, populated per-slot API, conflicting generic equipment.
window:Show(true)
info[tab].variant=1
inventories[73]={}
inventories[71]={[3]=102}
unit.GetEquipmentItemId=function(p,i,c)
    if p==2 and c==73 and i==0 then return 101 end
end
refresh()
assert(shown(badge(helm,"set")) and not shown(overlay(armor)),"lost selected preset or mixed in generic set")
assert(info[widget(badge(helm,"set"))].format:find("0xffff4545",1,true))
assert(not next(inventories[73]) and not normal[3],"client inventory was mutated")
unit.GetEquipmentItemId=function() end
refresh()
assert(not shown(overlay(helm)) and shown(badge(armor,"set")),"missing generic fallback or stale item")
window:Show(false)
print("PASS: inspected per-slot preset takes precedence, generic fallback and immutable equipment lists")

local character=child(nil,"ContextCharacter2")
windows.ContextCharacter2=character
local gear=child(child(character,"MainPanel"),"FrameEquipment")
local ritualButton=child(child(gear,"RitualPanel"),"RitualButton")
info[ritualButton].variant=1
local ownHelm=child(gear,"Slot01")
local ownArmor=child(gear,"Slot04")
avatar.GetRitualActivePreset=function() return 9 end
local ownItems={[0]=101}
containerLib={
    GetItems=function(c) if c==73 then return ownItems end end,
    GetItem=function(c,slot) if c==73 and slot==3 then return 102 end end
}
refresh()
for _,cell in ipairs({ownHelm,ownArmor}) do
    assert(shown(badge(cell,"set")) and info[widget(badge(cell,"set"))].format:find("0xffffff35",1,true),
        "two matching own ritual items must both be yellow")
end
assert(ownItems[3]==nil)
containerLib.GetItem=function() end
refresh()
assert(not shown(overlay(ownArmor)))
assert(info[widget(badge(ownHelm,"set"))].format:find("0xffff4545",1,true))
print("PASS: own ritual set colors include individual slots and update on unequip")

character:Show(false)
local bagHost=child(nil,"ContextBag")
windows.ContextBag=bagHost
local bag=child(bagHost,"Bag")
local bagSlot=child(child(child(bag,"Area"),"SlotLine01"),"Item01")
ITEM_CONT_INVENTORY=99
avatar.InventoryGetBaseBagSlotCount=function() return 1 end
containerLib.GetItems=function(c) if c==99 then return {[0]=10} end end
refresh()
local root=widget(overlay(bagSlot))
assert(shown(badge(bagSlot,"upgrade")))
root:Show(false)
refresh()
assert(root:IsVisibleEx())
bag:Show(false);refresh()
assert(not info[root].visible)
bag:Show(true);refresh()
assert(root:IsVisibleEx() and root==widget(overlay(bagSlot)))
print("PASS: bag labels return after hidden native widget and window reopen")
do
    function methods:GetNamedChildren()
        local list={}
        for _,w in pairs(info[self].children or {}) do list[#list+1]=w end
        return list
    end
    function methods:At(i) return info[self].items[i] end
    local function open(addon,name)
        windows[addon]=child(nil,addon)
        return child(windows[addon],name)
    end
    itemLib.GetTemporaryInfo=function(id) if id==101 then return {remainingMs=3600000} end end
    ITEM_CONT_DEPOSITE=100
    local inv={[0]=10,[12]=101}
    containerLib.GetItems=function(c) if c==100 then return inv end end
    local bank=open("ContextDepositeBox","MainPanel")
    local box=child(bank,"DepositeBoxContainer")
    local a,b=child(nil,"Plate01"),child(nil,"Plate02")
    info[box].items={a,b}
    for i=1,12 do child(a,("Slot%02d"):format(i)) end
    local s=child(b,"Slot01")
    itemLib.GetBindingInfo=function() return {isBound=true} end
    refresh("EVENT_DEPOSITE_BOX_CHANGED")
    local function layout(cell,key,y,size,align)
        local w=widget(badge(cell,key))
        local p=w:GetPlacementPlain()
        assert(p.posX==2 and p.sizeX==42 and p.posY==y)
        local fmt=info[w].format
        assert(fmt:find('AllodsFantasy') and fmt:find('fontsize="'..size..'"') and fmt:find('alignx="'..align..'"'))
    end
    layout(s,"time",1,15,"right")
    layout(s,"set",28,12,"left")
    layout(info[a].children.Slot01,"upgrade",26,14,"left")
    layout(info[a].children.Slot01,"level",1,14,"right")
    local lock=widget(badge(s,"Lock")):GetPlacementPlain()
    assert(lock.posY==14 and lock.posX==2 and lock.sizeX==14 and lock.sizeY==16)
    itemLib.GetTemporaryInfo=function(id) if id==101 then return {remainingMs=86400000} end end
    refresh()
    assert(info[widget(badge(s,"time"))].format:find("0xffffffff",1,true))
    itemLib.GetTemporaryInfo=function(id) if id==101 then return {remainingMs=86399999} end end
    refresh()
    itemLib.GetBindingInfo=nil
    assert(shown(badge(s,"time")) and value(badge(s,"set"))=="Storm")
    assert(info[widget(badge(s,"time"))].format:find("0xffff5555",1,true))
    inv[12]=nil;refresh()
    assert(not shown(overlay(s)))
    bank:Show(false)
    local market=open("ContextAuction","Main")
    local list=child(market,"List")
    local icon=child(child(child(list,"Line01"),"SlotFrame"),"Icon")
    local lot=101
    auction={GetAuctions=function() return {[0]=99} end,GetAuctionInfo=function(k) assert(k==99);return {itemId=lot,timeLeftSeconds=123} end}
    refresh("EVENT_AUCTION_SEARCH_RESULT")
    assert(shown(badge(icon,"time")) and shown(badge(icon,"set")))
    lot=10;refresh("EVENT_AUCTION_UPDATE_RESULT")
    assert(not shown(badge(icon,"time")) and shown(badge(icon,"upgrade")))
    local line=list:GetChildUnchecked("Line01")
    function methods:GetRealRect()
        if self==line then return {x1=0,x2=760,y1=0,y2=60} end
        if self==icon then return {x1=120,x2=175,y1=2,y2=56} end
    end
    local oldBudgets=itemLib.GetBudgets
    itemLib.GetBudgets=function(id) if id==101 then return {[4]=108} end;return oldBudgets(id) end
    lot=101;refresh("EVENT_AUCTION_UPDATE_RESULT")
    local details=overlay(line)
    assert(shown(details) and value(details)=="108%   Aspect Storm",tostring(value(details)))
    lot=10;refresh("EVENT_AUCTION_UPDATE_RESULT")
    do
        local getPos=common.GetPosConverterParams
        common.GetPosConverterParams=function()
            return {fullVirtualSizeX=1600,fullVirtualSizeY=900,realSizeX=1920,realSizeY=1080}
        end
        refresh("EVENT_AUCTION_UPDATE_RESULT")
        local p=widget(details):GetPlacementPlain()
        assert(p.posX==154 and p.posY==33 and p.sizeX==240)
        common.GetPosConverterParams=getPos
        print("PASS: scaled auction row geometry and full auction label")
        local original=itemLib.GetBudgets
        local calls=0
        itemLib.GetBudgets=function(id) calls=calls+1; if id==10 then return {[3]=0,[4]=103} else return original(id) end end
        refresh("EVENT_AUCTION_UPDATE_RESULT")
        assert(value(details)=="103%")
        assert(calls>0)
        calls=0
        fire("EVENT_SECOND_TIMER",{});diagnostic()
        assert(calls==0,"metadata reloaded for idle slot")
        itemLib.GetBudgets=original
        refresh("EVENT_INVENTORY_CHANGED")
        print("PASS: defensive stat after a zero budget, inventory refresh and no idle metadata reread")
    end
    assert(value(details)=="105%")
    lot=12;refresh("EVENT_AUCTION_UPDATE_RESULT")
    assert(not shown(details))
    methods.GetRealRect=nil
    itemLib.GetBudgets=oldBudgets
    print("PASS: auction full set and percentage, percentage only, empty lot")
    market:Show(false)
    local trade=open("ContextPlayerTrade","MainPanel")
    local gift=child(child(child(trade,"CustomerFrame"),"Plate01"),"ItemIcon")
    interaction={GetExchangeInviter=function() return {playerId=2,items={[0]=101}} end}
    refresh("EVENT_ITEMS_EXCHANGE_OFFER_ITEMS_CHANGED")
    assert(shown(badge(gift,"time")) and not shown(overlay(icon)))
    trade:Show(false)
    local shop=open("ContextVendorTrade","ParentForm")
    local offer=child(child(child(shop,"BackFrame"),"Plate01"),"ItemIcon")
    info[child(child(shop,"TabPanel"),"TabTrade")].variant=1
    avatar.GetVendorList=function() return {[0]={id=101}} end
    refresh()
    assert(shown(badge(offer,"set")) and not shown(overlay(gift)))
    shop:Show(false)
    local direct=open("InspectCharacter","Primary")
    local gear=child(direct,"EquipmentPanel")
    local base=child(gear,"Base")
    local enemy=child(gear,"EquipmentSlot01")
    info[base].variant=1
    inventories[73]={[0]=101}
    refresh("EVENT_INSPECT_STARTED")
    assert(shown(badge(enemy,"time")) and shown(badge(enemy,"set")))
    info[base].variant=0
    refresh()
    assert(shown(badge(enemy,"upgrade")) and not shown(badge(enemy,"set")))
    direct:Show(false)
    print("PASS: bank blocks, red expiration, auction page reuse, trade and vendor")
end

-- A remote raid member may still have an object ID before a usable unit exists.
bag:Show(false)
local loaded,exists,bad,good=false,true,0,0
raid.IsExist=function() return true end
raid.GetMembers=function() return {{{id=88,name="Remote",className="BARD"}}} end
object.IsExist=function(id) return id and (id~=88 or exists) end
object.IsUnit=function(id) return id~=88 or loaded end
unit.GetClass=function(id)
    if id==88 then
        if not loaded then bad=bad+1;error("not a unit yet") end
        good=good+1
    end
    return {className="MAGE"}
end
unit.IsPet=function(id) if id==88 and not loaded then bad=bad+1 end return false end
click("hud_CloseSettings")
fire("EVENT_RAID_MEMBER_CHANGED",{})
diagnostic()
assert(value("hud_Name1")=="Remote")
assert(bad==0,"unit API called for a non-unit raid member")
loaded=true
fire("EVENT_UNITS_CHANGED",{})
assert(good>0 and value("hud_Name1")=="Remote")
loaded,exists=false,false
fire("EVENT_RAID_CHANGED",{})
diagnostic()
assert(bad==0 and value("hud_Name1")=="Remote")
print("PASS: a remote raid member keeps the same row through loading and unloading")

-- Fast path coalesces inventory notifications, but must evict old metadata on teleport.
local reads=0
local upgrade=113
itemLib.GetBudgets=function(id)
    if id==10 then reads=reads+1;return {[3]=upgrade} end
end
containerLib.GetItems=function(c) if c==99 then return {[0]=10} end end
bag:Show(true)
local function step()
    fire("EVENT_EFFECT_SEQUENCE_STEP",{wtOwner=widget("hud_FlashTimer")})
    diagnostic()
end
step()
reads=0
for i=1,20 do fire("EVENT_CONTAINER_CHANGED",{}) end
assert(reads==0)
step()
assert(reads==1 and value(badge(bagSlot,"upgrade"))=="113%","missed or redundant item refresh")
upgrade=119
fire("EVENT_AVATAR_MAP_CHANGED",{})
step()
assert(reads==2 and value(badge(bagSlot,"upgrade"))=="119%","old map item metadata")
assert(root==widget(overlay(bagSlot)),"bag overlay recreated")
print("PASS: container coalescing and location change refresh without recreating the overlay")
