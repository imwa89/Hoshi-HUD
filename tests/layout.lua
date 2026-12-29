-- Check hit boxes and label rectangles in the settings window.
local click,widget,info,fire,makeWidget,methods,shown,diagnostic,cfg,boot=...
for _,name in ipairs({"showGroup","showEnemyRoster","showTargetMark","petBlockEnabled",
    "overviewShowDiminishing","autoAcceptEnabled","screenEnabled","noticeEnabled",
    "soundModuleEnabled","itemOverlayEnabled","manualMarksEnabled","manualMarkPanelVisible"}) do
    cfg[name]=true
end
cfg.groupCollapsed=false
cfg.overviewCollapsed=false
boot()
local window=widget("hud_SettingsWindow")
local count=0
local function check(page)
    diagnostic()
    count=count+1
    local boxes={}
    local function bounds(w)
        if not w then return nil end
        if boxes[w] then return boxes[w] end
        local state=info[w]
        local parent=state.scroll or state.parent
        local p=state.placement
        local x,y=0,0
        local scrolling=false
        if w~=window then
            local base=bounds(parent)
            if not base then return nil end
            x,y=base.x+p.posX,base.y+p.posY
            scrolling=base.scrolling
            if state.scroll then
                scrolling=true
                y=base.y-parent:GetContainerOffset()
                for _,item in ipairs(info[parent].items) do
                    if item==w then break end
                    y=y+info[item].placement.sizeY+2
                end
                if y>=base.bottom or y+p.sizeY<=base.y then return nil end
            end
        end
        local box={name=state.name,x=x,y=y,right=x+p.sizeX,bottom=y+p.sizeY,scrolling=scrolling}
        boxes[w]=box
        return box
    end
    local frame=bounds(window)
    local targets={}
    for w,state in pairs(info) do
        if state.kind and w:IsVisibleEx() then
            local box=bounds(w)
            if box then
                local kind=state.kind
                local clickTarget=not state.transparent and (kind:match("Btn") or kind:match("Button")
                    or kind:match("Edt") or kind:match("Slider") or kind:match("Hoshi")
                    or kind=="TM_Chk" or kind=="Edit" or kind=="CodeBox")
                local hasLabel=(state.button_label or state.value or state.text or "")~=""
                if clickTarget and not box.scrolling then
                    assert(box.x>=-1 and box.y>=-1 and box.right<=frame.right+1 and box.bottom<=frame.bottom+1,
                        page..": inaccessible button "..box.name)
                end
                if clickTarget or hasLabel then
                    for _,b in ipairs(targets) do
                        if (clickTarget and b.click) or (hasLabel and b.label) then
                            local dx=math.min(box.right,b.right)-math.max(box.x,b.x)
                            local dy=math.min(box.bottom,b.bottom)-math.max(box.y,b.y)
                            assert(dx<=5 or dy<=4,page..": overlapping controls "..box.name.." / "..b.name)
                        end
                    end
                    box.click,box.label=clickTarget,hasLabel
                    targets[#targets+1]=box
                end
            end
        end
    end
end
for _,page in ipairs({"general","party","overview","dr","encyclopedia","screen","builds","stats",
    "accept","pets","notices","sounds","mark","manualmarks","minimap","items","share"}) do
    click("hud_SideNav_"..page)
    assert(info[widget("hud_SideNav_"..page)].variant==1)
    check(page)
    if page=="party" or page=="overview" then
        for _,tab in ipairs({"Effects","Cooldowns","Alerts","Filters"}) do
            if shown("hud_Tab_"..tab) then
                click("hud_Tab_"..tab)
                check(page.."/"..tab)
            end
        end
    end
end
click("hud_SideNav_party")
click("hud_Tab_General")
click("hud_ViewPreview")
check("preview")
click("hud_RaidSettingsToggle")
check("raid/sizes")
click("hud_SideNav_general")
click("hud_SideToggle_party")
check("general/party-disabled")
click("hud_SideToggle_overview")
check("general/both-disabled")
print("PASS: "..count.." settings layouts and selected button states")
