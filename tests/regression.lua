local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot,readSettings,reactions=...
local function variant(n) return info[widget(n)].variant end
local function value(n) return info[widget(n)].value end
local function place(n) return widget(n):GetPlacementPlain() end
local function expect(condition,reason) diagnostic();assert(condition,reason) end
local function emit(kind,args) fire(kind,args or {});diagnostic() end
local function step()
    emit("EVENT_EFFECT_SEQUENCE_STEP",{wtOwner=widget("hud_FlashTimer")})
end
local all,target={1,2,3,4},2
local active,duplicates={},0
common.EnablePersonalEvent=function(e,id)
    active[e]=active[e] or {}
    if active[e][id] then duplicates=duplicates+1 end
    active[e][id]=true
end
common.DisablePersonalEvent=function(e,id)
    if active[e] then active[e][id]=nil end
end
avatar.GetTarget=function() return target end
avatar.GetUnitList=function() return all end
unit.IsPlayer=function() return true end
object.IsEnemy=function(id) return id==2 or id==4 end
local effects={
    [1]={[101]={name="Guard",isPositive=true,texture="guard",remainingMs=4900,stackCount=2,durationMs=5000}},
    [2]={[201]={name="Guard",isPositive=true,texture="guard",remainingMs=7900,stackCount=3,durationMs=8000}},
    [3]={},[4]={}
}
local reads=0
object.GetBuffsInfo=function(id) reads=reads+1;return effects[id] end
object.GetBuffDynamicInfo=function(id) return {remainingMs=4400,stackCount=4} end
local hp=75
object.GetHealthInfo=function(id) return {valuePercents=hp,additionalPercents=12,isInvulnerable=id==target} end
EA_MONOTONOUS_INCREASE=1
methods.PlayFadeEffectSequence=function() end
cfg.screenContainers=1;cfg.screenFormCount=1
cfg.screenEnabled=true;cfg.screenPreciseNames=true
common.IsValuedText=function() return false end
cfg.screenForms={form1={name="Status",size=40,gap=2,columns=3,enabled=true,container=1}}
cfg.screenBuffRules={guard={name="Guard",form=1,order=1,timer=true,precision=3,enabled=true,stacks=true,filters={Named=true,TargetUnit=true}}}
cfg.showGroup=true;cfg.groupCollapsed=false;cfg.showEnemyRoster=true;cfg.rosterMode="enemy"
cfg.cooldowns={Rally=15};cfg.overviewCooldowns={Rally=15};cfg.showCooldowns=true
cfg.overviewCollapsed=false;cfg.overviewShowHpPercent=true
cfg.noticeEnabled=false;cfg.showTargetMark=false;cfg.dragUnlocked=false;cfg.overviewDragUnlocked=false
cfg.itemOverlayEnabled=false;cfg.petBlockEnabled=true
cfg.trackedBuffs={Guard=true};cfg.trackedDebuffs={Guard=true}
boot()
click("hud_ViewParty")
step()
emit("EVENT_SECOND_TIMER")
expect(shown("hud_ScreenSlot1_1") and value("hud_ScreenSlot1_1Stack")=="3","screen effect missing")
expect(active.EVENT_OBJECT_BUFF_ADDED[2] and active.EVENT_OBJECT_HEALTH_CHANGED[2],"missing subscription")
expect(variant("hud_SideNav_party")==1 and variant("hud_SideToggle_party")==1,"initial selection")
expect(not info[widget("hud_DragArea")].dndEnabled,"raid lock while the settings window is open")
click("hud_GroupMiniLock")
expect(variant("hud_GroupMiniLock")==1 and variant("hud_OverviewLock")==0,"independent locks")
click("hud_GroupMiniLock")
click("hud_OverviewLock")
expect(info[widget("hud_OverviewDrag")].dndEnabled and not info[widget("hud_DragArea")].dndEnabled,"target drag")
click("hud_InspectModeOpen")
expect(variant("hud_InspectModeOpen")==1 and shown("hud_InspectMode_enemy"),"target menu")
click("hud_InspectModeOpen")
expect(variant("hud_InspectModeOpen")==0 and not shown("hud_InspectMode_enemy"),"target menu close")
click("hud_RaidSettingsToggle")
expect(shown("hud_WidthApply") and place("hud_RaidSettingsContent").sizeY>680,"open raid dimensions")
click("hud_RaidSettingsToggle")
expect(not shown("hud_WidthApply") and place("hud_RaidSettingsContent").sizeY<=684,"close raid dimensions")
click("hud_CheckHit_hud_NativeRaid")
expect(variant("hud_NativeRaid")==0 and readSettings().showNativeRaid==false,"checkbox caption")
click("hud_SideToggle_party")
expect(not shown("hud_NativeRaid") and shown("hud_SettingsDisabled"),"module disable")
reactions().button_click({widget=widget("hud_NativeRaid"),sender="hud_NativeRaid"})
expect(readSettings().showNativeRaid==false,"hidden click")
click("hud_SideToggle_party")
click("hud_SideNav_pets")
local v=variant("hud_PetClass_ENGINEER")
click("hud_CheckHit_hud_PetClass_ENGINEER")
expect(variant("hud_PetClass_ENGINEER")==1-v,"pet binding checkbox")
click("hud_SideNav_overview")
local old=variant("hud_OverviewPets")
click("hud_CheckHit_hud_OverviewPets")
expect(variant("hud_OverviewPets")==1-old,"target pets checkbox")
click("hud_SideNav_items")
click("hud_ItemOverlayToggle")
click("hud_CheckHit_hud_ItemOverlay_level")
expect(variant("hud_ItemOverlay_level")==0 and readSettings().itemOverlayHidden.level,"item label")
click("hud_ItemOverlayToggle")
print("PASS: locking, target menu, expandable layout, module state, full label click targets")
local screen=common.GetPosConverterParams
common.GetPosConverterParams=function() return {fullVirtualSizeX=1130,fullVirtualSizeY=870,realSizeX=1920,realSizeY=1080} end
click("hud_SideNav_screen")
local frame=place("hud_SettingsWindow")
expect(frame.posX+frame.sizeX<=1130 and frame.posY+frame.sizeY<=870,"settings clamping")
expect(place("hud_CloseSettings").posX+place("hud_CloseSettings").sizeX<frame.sizeX,"close reachable")
common.GetPosConverterParams=screen
click("hud_CloseSettings")
reads=0
effects[2][201].stackCount=6; hp=43
for i=1,25 do
    emit("EVENT_OBJECT_BUFF_CHANGED",{objectId=2,buffId=201})
    emit("EVENT_OBJECT_HEALTH_CHANGED",{objectId=2})
end
step()
expect(reads==1,"shared unit snapshot was not reused: "..reads)
expect(value("hud_ScreenSlot1_1Stack")=="6" and value("hud_OverviewHpPct1")=="43%","mixed buff and health batch")
local t0=tonumber(value("hud_ScreenSlot1_1Time"))
for i=1,3 do step() end
target=1;emit("EVENT_AVATAR_TARGET_CHANGED");step()
expect(value("hud_ScreenSlot1_1Stack")=="2","new target effects")
target=2;emit("EVENT_AVATAR_TARGET_CHANGED");step()
expect(tonumber(value("hud_ScreenSlot1_1Time"))<t0,"timer restarted on cached read")
local oldEffect=effects[2][201]
effects[2]={}
emit("EVENT_OBJECT_BUFF_REMOVED",{objectId=2,buffId=201});step()
expect(not shown("hud_ScreenSlot1_1"),"expired effect remained on screen")
effects[2][201]=oldEffect
emit("EVENT_OBJECT_BUFF_ADDED",{objectId=2,buffId=201});step()
expect(tonumber(value("hud_ScreenSlot1_1Time"))==7.9,"same ID reapplication did not reset timer")
effects[2][201].remainingMs=0;effects[2][201].durationMs=0
emit("EVENT_OBJECT_BUFF_CHANGED",{objectId=2,buffId=201});step()
expect(value("hud_ScreenSlot1_1Time")=="" and shown("hud_ScreenSlot1_1"),"permanent effect timer")
effects[2][201].durationMs=8000
effects[2][201].remainingMs=nil
emit("EVENT_OBJECT_BUFF_CHANGED",{objectId=2,buffId=201});step()
expect(value("hud_ScreenSlot1_1Stack")=="4","legacy dynamic fallback")
effects[2][201].remainingMs=7900
emit("EVENT_OBJECT_BUFF_REMOVED",{objectId=2,buffId=201})
emit("EVENT_OBJECT_BUFF_ADDED",{objectId=2,buffId=201});step()
expect(tonumber(value("hud_ScreenSlot1_1Time"))==7.9,"batched reapplication")
print("PASS: precise names, live stacks, permanent effects, time interpolation, reapplication and legacy fallback")
click("hud_CollapseOverview")
expect(active.EVENT_OBJECT_BUFF_ADDED[2] and not active.EVENT_OBJECT_HEALTH_CHANGED[2],"shared subscription lost")
click("hud_Launch");click("hud_ViewParty");click("hud_SideToggle_screen")
expect(not active.EVENT_OBJECT_BUFF_ADDED[2] and not shown("hud_ScreenSlot1_1"),"screen subscription leak")
click("hud_CollapseOverview")
expect(active.EVENT_OBJECT_HEALTH_CHANGED[2],"overview not restored")
click("hud_CloseSettings")
emit("EVENT_UNIT_DAMAGE_RECEIVED",{sourceId=1,spellId=123});step()
expect(shown("hud_CDtime1_1"),"no party cooldown")
local icon=widget("hud_CDtime1_1")
click("hud_CollapseGroup")
expect(not shown("hud_CDtime1_1") and not shown("hud_Name1"),"collapsed party cooldown still visible")
click("hud_CollapseGroup")
expect(shown("hud_CDtime1_1") and icon==widget("hud_CDtime1_1"),"cooldown was recreated")
all={1,3,4}
emit("EVENT_UNITS_CHANGED",{despawned={2}});step()
expect(not active.EVENT_OBJECT_BUFF_ADDED[2] and not active.EVENT_OBJECT_HEALTH_CHANGED[2],"stale subscriptions")
expect(duplicates==0,"duplicate subscriptions")
emit("EVENT_AVATAR_MAP_CHANGED");step()
print("PASS: shared personal events, removal, map change, cached cooldown hiding and reuse")
active={}
boot()
expect(variant("hud_OverviewLock")==1 and variant("hud_GroupMiniLock")==0,"lock persistence")
expect(variant("hud_NativeRaid")==0,"native raid setting was reset")
click("hud_SideNav_overview")
expect(variant("hud_OverviewPets")==1-old,"target settings lost on reload")
click("hud_SideNav_items");click("hud_ItemOverlayToggle")
expect(variant("hud_ItemOverlay_level")==0,"item setting lost on reload")
click("hud_ItemOverlayToggle")
print("PASS: settings persist across addon restart")
