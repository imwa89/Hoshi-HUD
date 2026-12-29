-- Minimal in-memory Allods client. Run from the repository root with LuaJIT.
local dir=arg[2] or "AllodsPartyHUD"
local root=dir.."/Scripts/"
local function read(path)
    local f=assert(io.open(path,"rb"))
    local s=f:read("*a")
    f:close()
    return s
end
local templateNames={}
local widgetsDir=dir.."/Widgets/"
for path in read(widgetsDir.."Templates.(WidgetPanel).xdb"):gmatch('<Item%s+href="([^"#]+)') do
    local xml=read(widgetsDir..path)
    local name=assert(xml:match("<Name>(.-)</Name>"),path)
    local variants=xml:match("<Variants>(.-)</Variants>") or ""
    local _,n=variants:gsub("<Item>","")
    templateNames[name]={variants=n,hasBackground=xml:find("<BackLayer",1,true)~=nil}
end
local handlers,reactions,widgets,info={},{},{},{}
local id=0
local makeWidget
local methods={}
local function clone(a)
    local r={}
    for k,v in pairs(a) do r[k]=v end
    return r
end
function methods:SetName(name) local a=info[self];a.name=name;widgets[name]=self end
function methods:GetName() return info[self].name end
function methods:GetInstanceId() return info[self].id end
function methods:GetParent() return info[self].parent end
function methods:GetRealRect() return {x1=0,y1=0,x2=1920,y2=1080} end
function methods:IsValid() return true end
function methods:IsVisibleEx()
    local a=info[self]
    return a.visible and (not a.parent or a.parent:IsVisibleEx())
end
function methods:Show(value) info[self].visible=not not value end
function methods:SetPos(value) info[self].sliderPos=value end
function methods:GetPos() return info[self].sliderPos or 0 end
function methods:GetPlacementPlain() return clone(info[self].placement) end
function methods:SetPlacementPlain(p) info[self].placement=clone(p) end
function methods:GetElementCount() return #(info[self].items or {}) end
function methods:PushBack(widget)
    local state=info[self]
    state.items=state.items or {}
    state.items[#state.items+1]=widget
    info[widget].scroll=self
end
function methods:Remove(widget)
    local items=info[self].items
    assert(items[#items]==widget)
    table.remove(items)
    info[widget].scroll=nil
end
function methods:ForceReposition() end
function methods:GetContainerOffset() return info[self].offset or 0 end
function methods:GetMaxContainerOffset()
    return math.max(0,self:GetElementCount()*27-2-info[self].placement.sizeY)
end
function methods:SetContainerOffset(offset)
    info[self].offset=math.max(0,math.min(offset,self:GetMaxContainerOffset()))
end
function methods:EnsureVisible(widget)
    for i,entry in ipairs(info[self].items) do
        if entry==widget then
            local offset=self:GetContainerOffset()
            local top=(i-1)*27
            local bottom=top+25-info[self].placement.sizeY
            self:SetContainerOffset(math.max(bottom,math.min(top,offset)))
            return
        end
    end
    error("Missing scroll row")
end
local templates={}
function methods:CreateChildByDesc(d)
    local w=makeWidget("unassigned",self)
    info[w].spec=templateNames[d.template]
    info[w].kind=d.template
    return w
end
function methods:GetChildChecked(name)
    if templateNames then assert(templateNames[name],"Missing resource template: "..name) end
    if not templates[name] then
        templates[name]=makeWidget("template:"..name)
        info[templates[name]].template=name
    end
    return templates[name]
end
function methods:GetWidgetDesc() return {template=info[self].template} end
function methods:SetText(t) info[self].text=t end
function methods:GetText() return info[self].text or "" end
function methods:SetVal(k,v) info[self][k]=v end
function methods:DNDGetState() return info[self].dnd and 1 or 0 end
function methods:DNDRegisterGeneric(dragOnly)
    info[self].dnd=true
    info[self].dragOnly=dragOnly
    return info[self].id
end
function methods:DNDEnable(v) info[self].dndEnabled=v end
function methods:DNDConfirmPickAttempt() end
function methods:DNDConfirmDropAttempt() end
local invalidBackgroundCalls=0
function methods:SetBackgroundColor(color)
    assert(type(color)=="table")
    local spec=info[self].spec
    if type(spec)=="table" and not spec.hasBackground then
        invalidBackgroundCalls=invalidBackgroundCalls+1
        error("Can't get current color (Back layer not exist): "..info[self].name)
    end
end
function methods:SetBackgroundTexture(texture) assert(texture~=nil);info[self].texture=texture end
function methods:SetTransparentInput(on) info[self].transparent=on end
function methods:SetVariant(variant)
    info[self].variant=variant
    local spec=info[self].spec
    if type(spec)=="table" then assert(variant>=0 and variant<spec.variants,info[self].name) end
end
function methods:SetPriority() end
function methods:SetRotation() end
function methods:SetAlpha() end
function methods:SetFade() end
function methods:PlayEffect() error("No animation in mock") end
function methods:GetSequenceCounter() return 1 end
function makeWidget(name,parent)
    id=id+1
    local widget=newproxy(true)
    getmetatable(widget).__index=function(_,key)
        return assert(methods[key],"Unmocked widget API: "..tostring(key))
    end
    info[widget]={id=id,parent=parent,visible=true,
        placement={alignX=0,alignY=0,posX=0,posY=0,highPosX=0,highPosY=0,sizeX=0,sizeY=0}}
    widget:SetName(name)
    return widget
end
mainForm=makeWidget("AllodsPartyHUD")
function Global(k,v) _G[k]=v end
WIDGET_ALIGN_LOW=0
WIDGET_ALIGN_HIGH=1
WIDGET_ALIGN_LOW_ABS=2
WIDGET_ALIGN_CENTER=3
WIDGET_ALIGN_BOTH=4
DND_STATE_NOT_REGISTERED=0
local cfg={}
local iconCfg={}
local assignmentCfg
userMods={GetGlobalConfigSection=function(name) if name=="AllodsPartyHUD_IconSources" then return iconCfg end if name=="AllodsPartyHUD_Assignments" then return assignmentCfg end return cfg end,
SetGlobalConfigSection=function(name,value) if name=="AllodsPartyHUD_IconSources" then iconCfg=value elseif name=="AllodsPartyHUD_Assignments" then assignmentCfg=value else cfg=value end end}
function userMods.ToWString(s) return s end
function userMods.FromWString(s) return s end
common={
    GetAddonName=function() return "AllodsPartyHUD" end,
    RegisterReactionHandler=function(fn,k) reactions[k]=fn end,
    RegisterEventHandler=function(fn,k)
        handlers[k]=handlers[k] or {}
        table.insert(handlers[k],fn)
    end,
    UnRegisterEventHandler=function(fn,k)
        for i,f in ipairs(handlers[k]) do if f==fn then table.remove(handlers[k],i);break end end
    end,
    GetPosConverterParams=function() return {fullVirtualSizeX=1920,fullVirtualSizeY=1080,realSizeX=1920,realSizeY=1080} end,
    SetCursor=function() end,
    GetAddonRelatedTextureGroup=function() return {GetTexture=function(_,key) return key end} end,
    LogInfo=function(system,message) assert(system=="AllodsPartyHUD" and type(message)=="string") end,
    FromWString=function(s) return s end
}
function common.ToWString(s) return s end
local selected,captured,immune
avatar={IsExist=function() return true end,GetId=function() return 1 end,
    GetTarget=function() return selected end,GetUnitList=function() return {1,2,3,4} end,
    SelectTarget=function(id) captured=id end}
object={IsExist=function(id) return id~=nil end,IsEnemy=function(id) return id==2 end,
    IsUnit=function(id) return id~=nil end,GetName=function(id) return "Player"..id end,
    GetHealthInfo=function(id) return {valuePercents=55,additionalPercents=10,isInvulnerable=id==immune} end,
    GetBuffsInfo=function() return {
        [20]={name="Rally",isPositive=true,texture="rally",remainingMs=6000},
        [21]={name="Manual Effect",isPositive=true,texture="manual",remainingMs=6000}
    } end}
unit={GetClass=function() return {className="MAGE"} end,IsPlayer=function(id) return id~=3 end,
    IsPet=function() return false end,GetTarget=function(id) return id==2 and 1 or nil end}
group={}
raid={}
spellLib={GetDescription=function() return {name="Rally"} end,GetIcon=function() return "rally" end,
    GetCurrentValues=function() return {predictedCooldown=15000} end}
local undeclared={}
local clientGlobals={
    ENUM_DiminishingGroup_Stun=true,ENUM_DiminishingGroup_Fear=true,
    ENUM_DiminishingGroup_Slow=true,ENUM_DiminishingGroup_Blind=true,ENUM_DiminishingGroup_Disable=true,ENUM_DiminishingGroup_Silence=true,
    stateMainForm=true
}
setmetatable(_G,{__index=function(_,key)
    if clientGlobals[key] then return nil end
    undeclared[key]=true
    error("Undeclared client global: "..key)
end})
avatar.GetSpellBook=function() return {} end
local function fire(k,arg)
    for _,handler in ipairs(handlers[k] or {}) do handler(arg) end
end
local function widget(name) return assert(widgets[name],"No widget: "..name) end
local function shown(n) return widget(n):IsVisibleEx() end
local function diagnostic()
    local d=widgets.hud_RosterDiagnostic
    if d and d:IsVisibleEx() then error(info[d].value or "HUD diagnostic") end
end
local function click(name)
    assert(shown(name),"Hidden control: "..name)
    reactions.button_click({sender=name,widget=widget(name)})
    diagnostic()
end
local function boot()
    handlers,reactions,widgets={},{},{}
    mainForm=makeWidget("AllodsPartyHUD")
    assert(loadfile(root.."LibDnD.lua"))()
    assert(loadfile(root.."Main.lua"))()
    click("hud_Launch")
    click("hud_SideNav_party")
end

assert(loadfile(arg[1] or "tests/regression.lua"))(
    click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot,
    function() return cfg end,function() return reactions end
)
assert(invalidBackgroundCalls==0,"a control without a background was tinted")
