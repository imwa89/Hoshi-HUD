local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot=...
local function value(name) return info[widget(name)].value end
-- Single-talent build and a separate action bar with duplicate bindings.
boot()
avatar.GetClass=function() return "MAGE" end
avatar.GetActiveBuild=function() return 0 end
avatar.GetViewedBuild=avatar.GetActiveBuild
object.IsInCombat=function() return false end
avatar.GetBaseTalentTableSize=function() return {layersCount=1,linesCount=1} end
avatar.GetFieldTalentTableSize=function() return {fieldsCount=1,rowsCount=1,columnsCount=1} end
local rank,ruby=1,true
avatar.GetBaseTalentInfo=function() return {currentRank=rank} end
avatar.GetFieldTalentInfo=function() return {isLearned=ruby} end
avatar.GetMaxActionCount=function() return 84 end
avatar.GetActionInfo=function() return nil end
avatar.SaveActionPanel=function() return "saved" end
local applied,bars=false,false
avatar.LoadActionPanel=function(c,i,b) bars=b=="saved" end
avatar.CanUpdateBaseTalent=function() return true end
avatar.CanUpdateFieldTalent=avatar.CanUpdateBaseTalent
avatar.StoreBaseTalent=function() rank=(rank or 0)+1 end
avatar.StoreFieldTalent=function() ruby=true end
avatar.ApplyStoredTalents=function() applied=true end
click("hud_SideNav_builds")
widget("hud_BuildName"):SetText("Arena")
click("hud_BuildSave")
rank=nil;ruby=false
click("hud_BuildPreview")
assert(shown("hud_BuildTile1"))
click("hud_BuildApply")
assert(applied and rank==1 and ruby)
click("hud_BuildBars")
assert(bars)

print("PASS: talent application and native panel load")
-- The initial no-op restore must not offer an undo.
for i=1,5 do fire("EVENT_SECOND_TIMER",{});diagnostic() end
assert(not shown("hud_BuildUndoBars"))
ACTION_TYPE_SPELL,ACTION_TYPE_ITEM,ACTION_TYPE_MOUNT,ACTION_TYPE_EMOTE,ACTION_TYPE_MOUNT_METAMORPH=1,2,3,4,5
local function a(t,id) return {type=t,id=id} end
local old={[0]=a(1,11),a(1,12),a(1,13),a(2,31),a(3,41),a(4,51),a(5),a(1,12)}
local function copy(t) local r={} for k,v in pairs(t) do r[k]=v end return r end
local slots=copy(old)
local busy,view,active,loads,binds,delay=false,0,0,0,0,false
local backup="live"
local target={[0]=old[1],old[0],[3]=a(1,20),[7]=old[7]}
local function matches(t)
    for i=0,9 do
        local b,c=slots[i],t[i]
        assert((not b and not c) or (b and c and b.type==c.type and b.id==c.id),"slot "..i)
    end
end
avatar.GetMaxActionCount=function() return 10 end
avatar.GetActionInfo=function(i) assert(i>=0 and i<10) return slots[i] end
avatar.GetActiveBuild=function() return active end
avatar.GetViewedBuild=function() return view end
object.IsInCombat=function() return busy end
avatar.SaveActionPanel=function(c,i) return backup end
avatar.LoadActionPanel=function(c,i,data)
    assert(c=="MAGE" and i==0 and not busy and not delay and view==active)
    loads=loads+1
    if data==backup then slots=copy(old)
    else
        assert(data==cfg.MAGE[1].bars)
        slots=copy(target)
    end
end
local loader=avatar.LoadActionPanel
spellLib.GetObjectSpell=function(id) return id+100 end
local function bind(t,id,i)
    assert(not busy and not slots[i] and i>=0 and i<10)
    slots[i]=a(t,id)
    binds=binds+1
end
avatar.BindSpellToActionPanel=function(id,i) bind(1,id-100,i) end
avatar.BindItemToActionPanel=function(id,i) bind(2,id,i) end
avatar.BindMountSkinToActionPanel=function(id,i) bind(3,id,i) end
avatar.BindEmoteToActionPanel=function(id,i) bind(4,id,i) end
avatar.BindMountMetamorphToActionPanel=function(i) bind(5,nil,i) end
busy=true;click("hud_BuildBars");busy=false
view=1;click("hud_BuildBars");view=0
local talents=avatar.GetBaseTalentInfo
avatar.GetBaseTalentInfo=function() return {currentRank=0} end
click("hud_BuildBars")
avatar.GetBaseTalentInfo=talents
local rubies=avatar.GetFieldTalentInfo
avatar.GetFieldTalentInfo=function() return {isLearned=false} end
click("hud_BuildBars")
avatar.GetFieldTalentInfo=rubies
backup=nil;click("hud_BuildBars");click("hud_BuildSave");backup="live"
assert(loads==0 and cfg.MAGE[1].bars=="saved")
matches(old)
click("hud_BuildBars")
local expected=copy(old)
expected[0],expected[1],expected[3],expected[8]=old[1],old[0],target[3],old[3]
matches(expected)
assert(binds==5 and loads==1 and shown("hud_BuildUndoBars"))
active=1;view=1;click("hud_BuildUndoBars")
assert(loads==1)
active=0;view=0;click("hud_SideNav_builds");click("hud_BuildUndoBars")
matches(old)
assert(not shown("hud_BuildUndoBars"))
print("PASS: active build, talent readiness, no empty overwrite, moved buttons, duplicates, displaced buttons and undo")
do
    local oldItem=rawget(_G,"itemLib")
    local originalLoads,originalBinds=loads,binds
    local itemCalls,lookups=0,0
    local original=avatar.BindItemToActionPanel
    itemLib={GetItemInfo=function(id) assert(id==31);lookups=lookups+1;return nil end}
    avatar.BindItemToActionPanel=function() itemCalls=itemCalls+1 end
    click("hud_BuildBars")
    assert(shown("hud_BuildUndoBars"))
    assert(itemCalls==0 and lookups>0,"invalid item went to game")
    assert(slots[3].id==20 and slots[7].id==12 and not slots[8])
    click("hud_BuildUndoBars")
    matches(old)
    itemLib.IsItem=function(id) assert(id==31);return false end
    lookups=0
    click("hud_BuildBars")
    assert(lookups==0 and itemCalls==0,"queried invalid item details after IsItem failed")
    click("hud_BuildUndoBars")
    matches(old)
    avatar.BindItemToActionPanel=original
    itemLib=oldItem
    loads,binds=originalLoads,originalBinds
    print("PASS: disappeared item never reaches native BindItemToActionPanel, undo remains available")
end
avatar.LoadActionPanel=function() error("declined") end
click("hud_BuildBars")
matches(old)
assert(not shown("hud_BuildUndoBars"))
local function delayed()
    avatar.LoadActionPanel=function() delay=true end
    click("hud_BuildBars")
    assert(delay)
    avatar.LoadActionPanel=loader
    slots=copy(target)
    delay=false
    fire("EVENT_SECOND_TIMER",{})
    diagnostic()
end
delayed()
matches(expected)
click("hud_BuildUndoBars")
matches(old)
avatar.LoadActionPanel=function() busy=true end
click("hud_BuildBars")
slots=copy(target)
fire("EVENT_SECOND_TIMER",{})
matches(target)
busy=false
avatar.LoadActionPanel=loader
click("hud_BuildUndoBars")
matches(old)
print("PASS: load error, delayed refresh, no rebinding in combat")
do
    local original=target
    target={}
    click("hud_BuildBars")
    for i=1,5 do fire("EVENT_SECOND_TIMER",{}) end
    diagnostic()
    matches(old)
    click("hud_BuildUndoBars")
    target=original
    local native=cfg.MAGE[1].bars
    cfg.MAGE[1].bars={[0]="one",[1]="two"}
    click("hud_BuildBars")
    matches(expected)
    click("hud_BuildUndoBars")
    cfg.MAGE[1].bars=native
    matches(old)
    local originalBook=common.GetIntIdFromResource
    common.GetIntIdFromResource=function(id) return id%100 end
    target={[0]=a(1,112),a(1,111),[3]=a(1,20),[7]=a(1,112)}
    click("hud_BuildBars")
    assert(slots[8].id==31 and not slots[9])
    click("hud_BuildUndoBars")
    matches(old)
    common.GetIntIdFromResource=originalBook
    target=original
    print("PASS: empty native result, multi-form table and recreated spell objects")
end
do
    local function tick(n)
        for i=1,n do
            fire("EVENT_SECOND_TIMER",{})
            diagnostic()
        end
    end

    -- The load request succeeded, but the client has not updated its slots yet.
    local requested=0
    avatar.LoadActionPanel=function() requested=requested+1 end
    click("hud_BuildBars")
    click("hud_BuildBars")
    assert(requested==1,"second load while the first is pending")
    click("hud_BuildSave")
    assert(cfg.MAGE[1].bars=="saved","saved the old panel during a pending load")
    tick(2)
    matches(old)
    click("hud_BuildBars")
    assert(requested==1,"pending load expired before the client replied")
    slots=copy(target)
    fire("EVENT_ACTION_PANEL_CHANGED",{})
    tick(1)
    matches(expected)
    assert(shown("hud_BuildUndoBars"))
    print("PASS: delayed panel after two ticks, no repeat load or overwrite while pending")

    -- A second request after completion is a no-op. It must not replace the
    -- only snapshot that can take the player back to the original panel.
    backup="before-repeat"
    click("hud_BuildBars")
    tick(6)
    matches(expected)
    assert(shown("hud_BuildUndoBars"),"no-op restore dropped the previous undo")
    backup="live"
    avatar.LoadActionPanel=loader
    click("hud_BuildUndoBars")
    matches(old)
    assert(not shown("hud_BuildUndoBars"))
    print("PASS: no-op repeat retains the original panel for undo")

    -- GetActionInfo does not reflect Bind* until all three writes are queued.
    -- Item 31 wants its old slot 3, spells 11 and 12 need slots 8 and 9.
    local original,syncBind=target,bind
    target=copy(old)
    target[0],target[1],target[3]=a(1,111),a(1,112),nil
    local queued={}
    bind=function(t,id,i) queued[#queued+1]={index=i,action=a(t,id)} end
    click("hud_BuildBars")
    matches(target)
    assert(#queued==3,"expected three asynchronous bindings")
    local want={[11]=1,[12]=1,[31]=2}
    for _,write in ipairs(queued) do
        local i,act=write.index,write.action
        assert(i>=0 and i<10 and not slots[i],"overlapping queued write at slot "..i)
        assert(want[act.id]==act.type,"wrong or duplicate action in the bind queue")
        want[act.id]=nil
        slots[i]=act
    end
    assert(slots[3].id==31 and not next(want))
    bind=syncBind
    fire("EVENT_ACTION_PANEL_CHANGED",{})
    tick(1)
    click("hud_BuildUndoBars")
    matches(old)
    target=original
    print("PASS: delayed bindings reserve distinct slots and preserve displaced duplicates")

    -- Re-applying the same build can remove the additional bindings briefly,
    -- only to be repaired to the exact same layout by the add-on.
    click("hud_BuildBars")
    matches(expected)
    backup="identical-result"
    click("hud_BuildBars")
    matches(expected)
    backup="live"
    click("hud_BuildUndoBars")
    matches(old)
    print("PASS: a repeat restore with identical final bindings keeps the initial undo")

    click("hud_BuildBars")
    avatar.LoadActionPanel=function() end
    click("hud_BuildUndoBars")
    tick(2)
    click("hud_BuildSave")
    assert(cfg.MAGE[1].bars=="saved" and not shown("hud_BuildUndoBars"))
    tick(3)
    assert(shown("hud_BuildUndoBars"))
    click("hud_BuildUndoBars")
    slots=copy(old)
    tick(1)
    assert(not shown("hud_BuildUndoBars"))
    avatar.LoadActionPanel=loader
    print("PASS: pending undo protects the saved layout and can be retried if unconfirmed")
end
