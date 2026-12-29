local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot=...
local count={}
local function measure(t,key)
    local f=t[key]
    t[key]=function(...)
        count[key]=(count[key] or 0)+1
        return f(...)
    end
end
local all,raidMembers,buffs={},{ {},{} },{}
for i=1,80 do
    all[i]=i
    if i<=12 then table.insert(raidMembers[i>6 and 2 or 1],{id=i,name="Player"..i,className="MAGE"}) end
    buffs[i]={}
    for n=1,25 do buffs[i][n]={name="Effect"..n,texture=n,isPositive=true,remainingMs=60000,stackCount=1} end
end
local health=75
raid.IsExist=function() return true end
raid.GetMembers=function() return raidMembers end
avatar.GetTarget=function() return 13 end
avatar.GetUnitList=function() return all end
unit.IsPlayer=function() return true end
unit.IsPet=function() return false end
object.IsEnemy=function(id) return id>12 end
object.GetBuffsInfo=function(id) return buffs[id] end
object.GetBuffDynamicInfo=function(id) return {remainingMs=60000} end
object.GetHealthInfo=function(id) return {valuePercents=health,additionalPercents=12,isInvulnerable=health==40} end
EA_MONOTONOUS_INCREASE=1
methods.PlayFadeEffectSequence=function() end
cfg.rosterMode="enemy";cfg.overviewPageSize=12;cfg.showGroup=true;cfg.showEnemyRoster=true
cfg.overviewCollapsed=false;cfg.groupCollapsed=false;cfg.petBlockEnabled=false
cfg.screenEnabled=false;cfg.noticeEnabled=false;cfg.showTargetMark=false
cfg.raidShow1=true;cfg.raidShow2=true;cfg.overviewShowHpPercent=true
cfg.overviewCooldowns={Rally=15}
cfg.cooldowns={Rally=15}
local created=0
local createWidget=methods.CreateChildByDesc
function methods:CreateChildByDesc(desc)
    created=created+1
    return createWidget(self,desc)
end
boot()
print("Controls loaded  "..created)
click("hud_CloseSettings")
local timer=widget("hud_FlashTimer")
local function step()
    fire("EVENT_EFFECT_SEQUENCE_STEP",{wtOwner=timer})
    diagnostic()
end
step()
assert(shown("hud_OverviewName12") and shown("hud_Name12"))
local enemy=assert(tonumber(info[widget("hud_OverviewName1")].value:match("%d+")))
for _,k in ipairs({"Show","SetPlacementPlain","SetBackgroundColor","SetBackgroundTexture","SetVal","GetPlacementPlain","SetVariant"}) do measure(methods,k) end
for _,k in ipairs({"GetBuffsInfo","GetHealthInfo","GetBuffDynamicInfo"}) do measure(object,k) end
measure(avatar,"GetUnitList")
measure(spellLib,"GetDescription")
local function run(name,f)
    count={}
    collectgarbage("collect")
    local t=os.clock()
    f()
    local elapsed=(os.clock()-t)*1000
    local sum=0
    for _,k in ipairs({"Show","SetPlacementPlain","SetBackgroundColor","SetBackgroundTexture","SetVal","SetVariant"}) do sum=sum+(count[k] or 0) end
    print(string.format("%-15s writes=%d scans=%d buffs=%d hp=%d dynamic=%d spells=%d %.1fms",name,sum,count.GetUnitList or 0,count.GetBuffsInfo or 0,count.GetHealthInfo or 0,count.GetBuffDynamicInfo or 0,count.GetDescription or 0,elapsed))
    diagnostic()
end
run("HP burst",function()
    for n=1,10 do
        health=30+n
        for j=1,20 do
            fire("EVENT_OBJECT_HEALTH_CHANGED",{id=enemy})
            fire("EVENT_OBJECT_HEALTH_CHANGED",{id=1})
        end
        step()
    end
end)
assert(info[widget("hud_OverviewHpPct1")].value=="40%","health not updated")
assert(shown("hud_OverviewInvulnGlass1"))
run("Buff burst",function()
    for n=1,10 do
        for j=1,20 do fire("EVENT_OBJECT_BUFF_CHANGED",{id=enemy,buffId=5}) end
        step()
    end
end)
run("Units burst",function()
    for n=1,20 do fire("EVENT_UNITS_CHANGED",{}) end
    step()
end)
run("Idle 5s",function()
    for i=1,5 do fire("EVENT_SECOND_TIMER",{});for n=1,10 do step() end end
end)
run("Combat spam",function()
    for i=1,1000 do fire("EVENT_UNIT_DAMAGE_RECEIVED",{sourceId=enemy,spellId=123}) end
    step()
end)
run("Select target",function()
    for i=1,10 do avatar.GetTarget=function() return i end;fire("EVENT_AVATAR_TARGET_CHANGED",{});step() end
end)
run("UI navigation",function()
    click("hud_Launch")
    for _,k in ipairs({"general","party","overview","dr","encyclopedia","screen","builds","stats","accept","pets","notices","sounds","mark","items"}) do click("hud_SideNav_"..k) end
    click("hud_CloseSettings")
end)
