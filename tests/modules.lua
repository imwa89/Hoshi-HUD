-- Modules can be independently enabled, including sound-only configurations.
local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot,readSettings=...
local active,duplicates={},0
local function variant(n) return info[widget(n)].variant end
local function enabled(event,id) return active[event] and active[event][id] end
common.EnablePersonalEvent=function(event,id)
    active[event]=active[event] or {}
    if active[event][id] then duplicates=duplicates+1 end
    active[event][id]=true
end
common.DisablePersonalEvent=function(event,id)
    if active[event] then active[event][id]=nil end
end
local played={}
common.GetAddonRelatedSoundGroup=function(name)
    assert(name=="PartyCues")
    return {HasSound=function() return true end,GetSound=function(_,id) return id end}
end
common.CreateSound=function(id) return {Play=function() played[#played+1]=id end} end
local groupMembers={{id=1,name="Own"},{id=3,name="Party"}}
group.IsExist=function() return true end
group.GetMembers=function() return groupMembers end
unit.IsPlayer=function() return true end
cfg.showGroup=true
cfg.showEnemyRoster=true
cfg.overviewCollapsed=false
cfg.groupCollapsed=false
cfg.noticeEnabled=false
cfg.screenEnabled=false
cfg.showTargetMark=false
cfg.soundModuleEnabled=true
cfg.soundRules={}
cfg.dragUnlocked=false
cfg.overviewDragUnlocked=false
cfg.frameWidth=310
cfg.overviewWidth=318
cfg.cooldowns={Rally=15}
cfg.overviewCooldowns={Rally=15}
common.GetIntIdFromResource=function(v) return v end
boot()
click("hud_ViewParty")
click("hud_SideNav_general")
click("hud_LayoutLock")
assert(variant("hud_GroupMiniLock")==1 and variant("hud_OverviewLock")==0)
click("hud_LayoutTargetLock")
assert(variant("hud_LayoutTargetLock")==1 and variant("hud_OverviewLock")==1)
click("hud_OverviewLock")
assert(variant("hud_LayoutTargetLock")==0 and variant("hud_LayoutLock")==1)
click("hud_LayoutPartyWidthInc")
assert(readSettings().frameWidth==315 and readSettings().overviewWidth==318)
click("hud_LayoutOverviewWidthDec")
assert(readSettings().overviewWidth==313 and readSettings().frameWidth==315)
click("hud_SideToggle_party")
assert(not shown("hud_LayoutPartyWidthInc") and shown("hud_LayoutDisabled1"))
assert(shown("hud_LayoutOverviewWidthInc") and shown("hud_LayoutTargetLock"))
click("hud_SideToggle_overview")
assert(not shown("hud_LayoutTargetLock") and shown("hud_LayoutDisabled2"))
assert(not enabled("EVENT_UNIT_DAMAGE_RECEIVED",1))
assert(not enabled("EVENT_UNIT_HEAL_RECEIVED",2))
local lookups=0
spellLib.GetDescription=function() lookups=lookups+1;return {name="Rally"} end
fire("EVENT_UNIT_DAMAGE_RECEIVED",{sourceId=2,spellId=42})
fire("EVENT_UNIT_HEAL_RECEIVED",{sourceId=3,spellId=42})
assert(lookups==0,"disabled rosters handled casts")
print("PASS: general page, independent sizes and locks, disabled module controls and combat listeners")
local added="EVENT_OBJECT_BUFF_ADDED"
click("hud_SideNav_sounds")
widget("hud_SoundName"):SetText("Guard")
click("hud_SoundTrigger")
click("hud_SoundTrigger")
click("hud_SoundSide")
click("hud_SoundSave")
assert(enabled(added,1) and enabled(added,3) and not enabled(added,2))
assert(not enabled("EVENT_OBJECT_BUFF_CHANGED",3) and not enabled("EVENT_OBJECT_HEALTH_CHANGED",3))
local reads=0
object.GetBuffInfo=function() reads=reads+1;return {name="Guard"} end
local function apply(id)
    fire(added,{objectId=id,buffId=500+id,buffName="Guard"})
    diagnostic()
end
apply(1);apply(2);apply(3);apply(4)
assert(#played==2 and played[1]=="Ding" and played[2]=="Ding" and reads==0)
click("hud_SideToggle_sounds")
assert(not enabled(added,3))
apply(1);apply(3)
assert(#played==2)
click("hud_SideToggle_sounds")
assert(enabled(added,3))
click("hud_SoundSide")
click("hud_SoundSave")
assert(enabled(added,2) and not enabled(added,3))
apply(1);apply(2);apply(3);apply(4)
assert(#played==3 and reads==0)
click("hud_SoundRemove1")
assert(not enabled(added,2) and not enabled(added,1))
assert(duplicates==0)
print("PASS: sound-only party and enemy filters, reuse of event name, removal and disabling")
click("hud_SideToggle_party")
click("hud_SideToggle_overview")
assert(enabled("EVENT_UNIT_HEAL_RECEIVED",3) and enabled("EVENT_UNIT_DAMAGE_RECEIVED",2))
local invalid=0
object.IsValidBuff=function() return false end
object.IsUnit=function(id) return id~=99 end
unit.IsPlayer=function(id) if id==99 then invalid=invalid+1 end;return true end
apply(2)
fire("EVENT_UNIT_HEAL_RECEIVED",{sourceId=99,spellId=42})
fire("EVENT_UNIT_DAMAGE_RECEIVED",{sourceId=99,spellId=42})
diagnostic()
assert(reads==0 and invalid==0,"unloaded unit or deleted buff was queried")
print("PASS: no calls on invalid buff IDs or despawned combat sources")
