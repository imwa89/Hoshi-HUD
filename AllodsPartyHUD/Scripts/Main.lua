-- Hoshi HUD 2.1.0 / AllodsPartyHUD
-- Implemented against the Lua/XDB patterns in ControlChecker, TetraMeter and ADSC.
-- The numeric ally shield display uses GetHealthInfo().additionalPercents,
-- as in Universe. This is a percentage indicator, not verified absorption in HP.

-- Embedded codec: keep profile export/import in the same Lua chunk as Main.
-- Avoid relying on whether the client loads additional ScriptFileRefs.
-- Encyclopedia data layer is embedded here rather than loaded as an
-- independent ScriptFileRef. Game clients may execute UI scripts in isolated
-- environments or in an unexpected order: separate globals were nil on click.
-- Source of truth: Scripts/Encyclopedia.lua (sync this embedded copy on edits).
-- A field of the lexical HUD table cannot be lost to global-environment resets.
-- Do not introduce a fresh top-level local (this chunk is near Lua's 200-local limit).
local HUD = {
    blinkPhase = true, flashTicks = 0, fastTimerRunning = false, flashSelectedPage = nil, flashSelectedName = nil,
    rows = {}, roster = {}, byId = {}, personalSubscribed = {}, active = {}, casts = {}, castSequence = 0, buffOrder = {}, buffTimerCache = {}, buffSequence = 0, effectTextureCache = {}, encyclopediaSeen = {}, tick = 0, clockMs = 0, diminishingTrack = {},
    targeterRows = {}, targeterEntries = {}, targetersChecked = 0, enemyAttacks = {}, viewMode = "preview",
    markTargetId = nil, markWidget = nil, markIcon = nil, markControl3D = nil, markTextures = {}, markPulseTick = 0, markConfigSignature = nil, markError = nil,
    markInfo = nil, markLastAttemptTick = -100, markRetryTick = 0, markAttachFailures = 0, markRetryTarget = nil, markSelectedCategory = "enemy",
    page = "General", settingsContext = "global", targetProfile = "enemy", effectScope = "ally", cooldownScope = "party", listPage = 0, overviewPage = 1, widgets = {}, MAX_MEMBERS = 12, MAX_CAST_ICONS = 5, MAX_BUFF_ICONS = 10
}

-- BEGIN APH_EMBEDDED_ENCYCLOPEDIA
-- AllodsPartyHUD encyclopedia data layer (v2.0.3).
-- Only plain Lua values are persisted; game texture userdata stays in RAM.
HUD.Encyclopedia = (function()
    local M={}
    local EFFECT_KEYS={
        party={buff="trackedBuffs",debuff="trackedDebuffs"},
        target={buff="targetBuffs",debuff="targetDebuffs"},
        overview={buff="enemyTrackedBuffs",debuff="enemyTrackedDebuffs"}
    }
    local KNOWN_LISTS={
        {"trackedBuffs","buff"},{"trackedDebuffs","debuff"},
        {"targetBuffs","buff"},{"targetDebuffs","debuff"},{"targetCooldowns","spell"},
        {"enemyTrackedBuffs","buff"},{"enemyTrackedDebuffs","debuff"},
        {"viewAllyTrackedBuffs","buff"},{"viewAllyTrackedDebuffs","debuff"},
        {"mobTrackedBuffs","buff"},{"mobTrackedDebuffs","debuff"},
        {"cooldowns","spell"},{"overviewCooldowns","spell"},
        {"viewAllyCooldowns","spell"},{"mobCooldowns","spell"},
        {"alertBuffs","unknown"},{"enemyAlertBuffs","unknown"},
        {"viewAllyAlertBuffs","unknown"},{"mobAlertBuffs","unknown"}
    }
    local AUDIENCE_KEYS={enemy=true,viewally=true,mob=true,spectator=true}
    local DIRECT_KEYS={
        cdParty="cooldowns",cdEnemy="overviewCooldowns",cdTarget="targetCooldowns",
        alertParty="alertBuffs",alertEnemy="enemyAlertBuffs",alertAlly="viewAllyAlertBuffs",alertMob="mobAlertBuffs",cdMob="mobCooldowns"
    }
    -- Russian game names are commonly CP1251. Lua's C-locale lower() does
    -- not necessarily lowercase Cyrillic, so fold the CP1251 range too.
    local function searchFold(value)
        local s=tostring(value or ""):lower()
        s=s:gsub("[\192-\223]",function(c) return string.char(c:byte()+32) end)
        return s:gsub("\168","\184")
    end
    local function normalKind(k)
        return (k=="buff" or k=="debuff" or k=="spell" or k=="unknown") and k or "unknown"
    end
    -- The client may return spell hyperlinks as raw UI markup rather than
    -- a readable name: <html><t href="..."/>. Such data must never become
    -- a trackable effect, because it cannot be matched by its display text.
    function M.PlainName(raw)
        if type(raw)~="string" then return nil end
        local name=raw:match("^%s*(.-)%s*$")
        if not name or name=="" then return nil end
        if name:find("[<>]") then
            name=name:gsub("<[^>]*>"," ")
            -- Unclosed tags are especially common in truncated hyperlinks.
            if name:find("[<>]") then return nil end
        end
        name=name:gsub("&nbsp;"," "):gsub("&quot;",'"')
                 :gsub("&amp;","&"):gsub("&apos;", "'")
        name=name:gsub("[%z\1-\31\127]"," "):gsub("%s+"," ")
        name=name:match("^%s*(.-)%s*$")
        if name=="" or #name>120 or not name:find("[%a\128-\255]") then return nil end
        -- These fragments are not spell names, even if they contain letters.
        local lower=name:lower()
        if lower:find("href%s*=") or lower:find("^html%s*[/=]") then return nil end
        if name:match("^0[xX][%x]+$") or name:match("^[%x]+$") and #name>16 then return nil end
        return name
    end
    function M.NormalizeName(raw)
        local name=M.PlainName(raw)
        return name and searchFold(name)
    end
    function M.Ensure(cfg)
        if type(cfg.encyclopediaEntries)~="table" then cfg.encyclopediaEntries={} end
        if type(cfg.effectCatalog)~="table" then cfg.effectCatalog={} end
        if type(cfg.effectAudiences)~="table" then cfg.effectAudiences={} end
        for audience in pairs(AUDIENCE_KEYS) do
            if type(cfg.effectAudiences[audience])~="table" then cfg.effectAudiences[audience]={} end
        end
        -- Manual-only catalog: previously saved encyclopedia entries remain,
        -- but tracked effects, old effectCatalog and observed game buffs must
        -- NEVER create entries during Ensure/List.
        local entries=cfg.encyclopediaEntries
        for name,entry in pairs(entries) do
            if not M.PlainName(name) or type(entry)~="table" then
                entries[name]=nil
            else
                entry.kind=normalKind(entry.kind)
            end
        end
        return entries
    end
    function M.Add(cfg,name,kind)
        if type(name)~="string" then return nil end
        name=M.PlainName(name)
        if not name then return nil end
        local entries=M.Ensure(cfg)
        if not entries[name] then
            local last=0
            for _,entry in pairs(entries) do
                last=math.max(last,tonumber(entry.addedOrder) or 0)
            end
            entries[name]={kind=normalKind(kind),addedOrder=last+1}
        end
        if entries[name].kind=="unknown" and kind~="unknown" then
            entries[name].kind=normalKind(kind)
        end
        cfg.effectCatalog[name]=true
        return name
    end
    -- The encyclopedia is manually populated. The optional `seen` argument
    -- is accepted for compatibility with older callers but is deliberately
    -- ignored. Observed gameplay effects may still supply artwork through
    -- the independent HUD.effectTextureCache, never a catalog record.
    function M.List(cfg,seen,search,filter)
        local out={}
        local query=type(search)=="string" and searchFold(search) or ""
        for name,entry in pairs(M.Ensure(cfg)) do
            local original=M.PlainName(name)
            local label=M.PlainName(entry.label) or original
            if original then
                local item={name=name,label=label,iconName=M.PlainName(entry.iconName),kind=normalKind(entry.kind),saved=true,addedOrder=tonumber(entry.addedOrder) or 0}
                if (filter==nil or filter=="all" or item.kind==filter or
                    (filter=="favorite" and entry.favorite==true)) and
                    (query=="" or searchFold(label):find(query,1,true) or searchFold(original):find(query,1,true)) then
                    out[#out+1]=item
                end
            end
        end
        table.sort(out,function(a,b)
            if a.addedOrder~=b.addedOrder then return a.addedOrder<b.addedOrder end
            local first,second=searchFold(a.label),searchFold(b.label)
            if first~=second then return first<second end
            return a.name<b.name
        end)
        return out
    end
    function M.EffectBinding(cfg,name,action,kind)
        local map=AUDIENCE_KEYS[action] and EFFECT_KEYS.overview or EFFECT_KEYS[action]
        if not map then return false end
        local rules=cfg[map[kind]]
        if not rules or rules[name]~=true then return false end
        if not AUDIENCE_KEYS[action] then return true end
        local state=cfg.effectAudiences[action][name]
        if state~=nil then return state==true end
        return action~="mob"
    end
    function M.Binding(cfg,name,action)
        if not name then return false end
        if AUDIENCE_KEYS[action] or EFFECT_KEYS[action] then
            return M.EffectBinding(cfg,name,action,"buff") or M.EffectBinding(cfg,name,action,"debuff")
        end
        local key=DIRECT_KEYS[action]
        return key~=nil and type(cfg[key])=="table" and cfg[key][name]~=nil or false
    end
    function M.Toggle(cfg,name,action)
        if not M.Add(cfg,name,"unknown") then return nil,"Неверное название" end
        local audience=AUDIENCE_KEYS[action]
        local map=audience and EFFECT_KEYS.overview or EFFECT_KEYS[action]
        if map then
            local buffs,debuffs=cfg[map.buff],cfg[map.debuff]
            local enabled=not M.Binding(cfg,name,action)
            if audience then
                if not (buffs[name] or debuffs[name]) then
                    for group in pairs(AUDIENCE_KEYS) do cfg.effectAudiences[group][name]=false end
                end
                cfg.effectAudiences[action][name]=enabled
                buffs[name],debuffs[name]=true,true
                for group in pairs(AUDIENCE_KEYS) do
                    if M.Binding(cfg,name,group) then return enabled end
                end
                buffs[name],debuffs[name]=nil,nil
            else
                buffs[name],debuffs[name]=enabled or nil,enabled or nil
            end
            return enabled
        end
        local key=DIRECT_KEYS[action]
        if not key then return nil,"Неизвестное назначение" end
        if type(cfg[key])~="table" then cfg[key]={} end
        if cfg[key][name]~=nil then cfg[key][name]=nil;return false end
        cfg[key][name]=action:sub(1,2)=="cd" and "auto" or true
        return true
    end
    function M.ToggleFavorite(cfg,name,kind)
        if not M.Add(cfg,name,kind or "unknown") then return false end
        local entry=cfg.encyclopediaEntries[name]
        entry.favorite=not (entry.favorite==true)
        return entry.favorite
    end
    function M.Forget(cfg,name)
        if not name then return false end
        for _,spec in ipairs(KNOWN_LISTS) do
            if type(cfg[spec[1]])=="table" and cfg[spec[1]][name] then return false end
        end
        if type(cfg.encyclopediaEntries)=="table" then cfg.encyclopediaEntries[name]=nil end
        if type(cfg.effectCatalog)=="table" then cfg.effectCatalog[name]=nil end
        return true
    end
    return M
end)()

-- END APH_EMBEDDED_ENCYCLOPEDIA

local APH_CodeExchange = (function()
-- AllodsPartyHUD text profile exchange APH1.
-- Self-contained, deterministic, non-executable format: typed tree + Base64 + Adler-32.
-- Never execute text pasted by the player (no loadstring or eval).
local APH_CodeExchange = {}
local BASE64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local char = string.char
local function b64encode(data)
    local out = {}
    for i=1,#data,3 do
        local a,b,c=data:byte(i,i+2)
        b=b or 0; c=c or 0
        local n=a*65536+b*256+c
        local x=math.floor(n/262144)%64
        local y=math.floor(n/4096)%64
        local z=math.floor(n/64)%64
        local w=n%64
        out[#out+1]=BASE64:sub(x+1,x+1)
        out[#out+1]=BASE64:sub(y+1,y+1)
        out[#out+1]=(i+1<=#data) and BASE64:sub(z+1,z+1) or '='
        out[#out+1]=(i+2<=#data) and BASE64:sub(w+1,w+1) or '='
    end
    return table.concat(out)
end
local INV={}
for i=1,#BASE64 do INV[BASE64:sub(i,i)]=i-1 end
local function b64decode(s)
    if #s%4~=0 or #s==0 or s:find('[^%w%+/%=]') then return nil,'Неверный Base64' end
    local out={}
    for i=1,#s,4 do
        local a,b,c,d=s:sub(i,i+3):match('(.)(.)(.)(.)')
        if not INV[a] or not INV[b] then return nil,'Неверный Base64' end
        local pad=(c=='=' and 2 or d=='=' and 1 or 0)
        if pad>0 and i+3~=#s then return nil,'Ошибка заполнения Base64' end
        if c=='=' and d~='=' then return nil,'Ошибка заполнения Base64' end
        if c~='=' and not INV[c] then return nil,'Неверный Base64' end
        if d~='=' and not INV[d] then return nil,'Неверный Base64' end
        local n=INV[a]*262144+INV[b]*4096+(INV[c] or 0)*64+(INV[d] or 0)
        out[#out+1]=char(math.floor(n/65536)%256)
        if pad<2 then out[#out+1]=char(math.floor(n/256)%256) end
        if pad<1 then out[#out+1]=char(n%256) end
    end
    return table.concat(out)
end
local function checksum(s)
    local a,b=1,0
    for i=1,#s do
        a=(a+s:byte(i))%65521
        b=(b+a)%65521
    end
    return string.format('%04X%04X',b,a)
end
local MAX_RAW=90000
local function encodeNode(value,out,depth)
    if depth>7 then error('Слишком глубокая структура') end
    local ty=type(value)
    if ty=='string' then
        if #value>8192 then error('Слишком длинная строка') end
        out[#out+1]='S'..#value..':'..value
    elseif ty=='boolean' then
        out[#out+1]=value and 'T' or 'F'
    elseif ty=='number' then
        if value~=value or math.abs(value)>1000000000 then error('Неверное число') end
        out[#out+1]='N'..tostring(value)..';'
    elseif ty=='table' then
        local keys={}
        for k,v in pairs(value) do
            if type(k)~='string' then error('Неверный ключ профиля') end
            keys[#keys+1]=k
        end
        table.sort(keys)
        if #keys>2000 then error('Слишком много записей') end
        out[#out+1]='M'..#keys..':'
        for _,k in ipairs(keys) do
            encodeNode(k,out,depth+1)
            encodeNode(value[k],out,depth+1)
        end
    else
        error('Тип данных не поддерживается')
    end
end
local function readNode(raw,state,depth)
    if depth>7 then error('Глубина данных превышена') end
    state.count=state.count+1
    if state.count>9000 then error('Слишком много элементов') end
    local pos=state.pos
    local tag=raw:sub(pos,pos)
    state.pos=pos+1
    if tag=='T' then return true end
    if tag=='F' then return false end
    if tag=='S' or tag=='M' then
        local start=state.pos
        local e=raw:find(':',start,true)
        if not e or e-start>8 then error('Неверная длина') end
        local size=tonumber(raw:sub(start,e-1))
        if not size or size<0 or size~=math.floor(size) then error('Неверная длина') end
        state.pos=e+1
        if tag=='S' then
            if size>8192 or state.pos+size-1>#raw then error('Повреждена строка') end
            local s=raw:sub(state.pos,state.pos+size-1)
            state.pos=state.pos+size
            return s
        end
        if size>2000 then error('Слишком большая таблица') end
        local t={}
        for i=1,size do
            local key=readNode(raw,state,depth+1)
            if type(key)~='string' or t[key]~=nil then error('Неверный ключ') end
            t[key]=readNode(raw,state,depth+1)
        end
        return t
    end
    if tag=='N' then
        local e=raw:find(';',state.pos,true)
        if not e or e-state.pos>28 then error('Неверное число') end
        local number=tonumber(raw:sub(state.pos,e-1))
        if not number or number~=number or math.abs(number)>1000000000 then error('Неверное число') end
        state.pos=e+1
        return number
    end
    error('Неизвестный тип данных')
end
function APH_CodeExchange.Encode(scope,data)
    if scope~='all' and scope~='effects' and scope~='cooldowns' then return nil,'Неизвестный раздел' end
    local chunks={}
    local ok,err=pcall(encodeNode,{scope=scope,data=data},chunks,0)
    if not ok then return nil,tostring(err) end
    local raw=table.concat(chunks)
    if #raw>MAX_RAW then return nil,'Профиль слишком большой' end
    return 'APH1:'..b64encode(raw)..':'..checksum(raw)
end
function APH_CodeExchange.Decode(code)
    if type(code)~='string' then return nil,'Пустой код' end
    code=code:gsub('%s','')
    if #code>130000 then return nil,'Код слишком длинный' end
    local payload,sum=code:match('^APH1:([A-Za-z0-9+/=]+):(%x%x%x%x%x%x%x%x)$')
    if not payload then return nil,'Нужен код PartyHUD формата APH1' end
    local raw,err=b64decode(payload)
    if not raw then return nil,err end
    if #raw>MAX_RAW then return nil,'Слишком большой профиль' end
    if checksum(raw)~=sum:upper() then return nil,'Код повреждён (контрольная сумма)' end
    local state={pos=1,count=0}
    local ok,result=pcall(readNode,raw,state,0)
    if not ok then return nil,'Не удалось прочитать: '..tostring(result) end
    if state.pos~=#raw+1 or type(result)~='table' then return nil,'Лишние данные' end
    if result.scope~='all' and result.scope~='effects' and result.scope~='cooldowns' then return nil,'Неизвестный раздел' end
    if type(result.data)~='table' then return nil,'Нет настроек' end
    return result
end
return APH_CodeExchange
end)()

local DEFAULT = {
    overviewModesEnabled={enemy=true,ally=true,mob=true,spectator=true},
    itemOverlayEnabled=false, itemOverlayHidden={},
    minimapAllies=false, minimapDomination=false,
    manualMarksEnabled=false, manualMarkPanelVisible=true, manualMarkNames={},
    manualMarkWidth=75, manualMarkHeight=75, manualMarkOffset=10, manualMarkVertical=false,
    targetEffectsTab=0,     petBlockEnabled=false, petBlockedClasses={}, soundModuleEnabled=true, showGroup = true, showNativeRaid = true, groupCollapsed = false, overviewCollapsed = false, targetersCollapsed = false, raidShow1 = true, raidShow2 = true, raidOrder = {}, showTargeters = true, targeterMode = "attacks", showCooldowns = true,
    targetWidth=218,targetHeight=30,targetGap=3,targetColumns=1,targetLimit=12,targetOpacity=90,
    targetShowClass=true,targetShowSelected=true,targetOnly={},targetExclude={},
    targetBuffs={},targetDebuffs={},targetCooldowns={},targetCooldownEntryMode="auto",
    drKinds={},drShowTimers=true,drBlink=true,
    showTargetMark = true, targetMarkStyle = "classic", targetMarkColorMode = "custom",
    targetMarkColor = "#FFE533", targetMarkSize = 100, targetMarkOffsetX = 0, targetMarkOffsetY = 0, targetMarkPulse = false,
    targetMarkProfiles = {}, showEnemyRoster = true, showTargetSelector = true, viewerDefaultsV197 = false, rosterMode = "enemy", targetShowBuffs=true, targetShowDebuffs=true, overviewV199 = false, overviewClickTarget = false, overviewPageSize = 12, overviewWidth = 318, overviewRowHeight = 36, overviewRowGap = 1, overviewShowClass = true, overviewShowAspect = false, overviewClassBuffMode=false, overviewClassBuffName="", overviewShowHpPercent = true, overviewShowPets = true, overviewShowArmor = true, overviewClassIconSize = 20, overviewArmorIconSize = 17, overviewDiminishingIconSize = 20, overviewShowDiminishing = true, overviewColorStyle = "serious", overviewDarken = 25, overviewGradient = 55, showPartyArmor = true, partyClassSize=20, partyClassBuffMode=false, partyClassBuffName="", partyArmorSize=17, partyShieldHeight=6, overviewArmorBuffName = "Адаптивная броня;Броня", dragUnlocked = false, overviewDragUnlocked = false, unifiedMarkV1912 = false, cooldownPosition = "right", cooldownRightDefaultApplied=false, cooldownEntryMode = "auto",
    hudStyleVersion = 0, overviewEffectsSharedV1944 = false,
    layoutSelected = "custom", layoutPresets = {},
    frameWidth = 310, rowHeight = 65, rowSpacing = 0, iconSize = 20, buffPosition = "right", buffIconSize = 22, buffIconCount = 6,
    partyBuffIconGap = 2, partyCooldownIconGap = 0,
    overviewBuffIconSize = 22, overviewBuffIconGap = 2, overviewCooldownIconGap = 0, overviewCooldownIconSize = 22, overviewCooldownSide = "right", overviewCooldownsSides={}, mobCooldownsSides={}, cooldownsSides={},
    showClass = true, showHpPercent = true, colorMode = "class",
    hpColor = "#FA8655", shieldColor = "#409BF4", frameColor = "#E7CFB3",
    alertColor = "#090909", alertControls = true, alertDispellable = true, alertBuffs = {}, enemyAlertBuffs = {}, viewAllyAlertBuffs = {}, mobAlertBuffs = {},
    enemyAlertColor="#090909",viewAllyAlertColor="#090909",mobAlertColor="#090909",
    enemyAlertControls=true,viewAllyAlertControls=true,mobAlertControls=true,
    enemyAlertDispellable=true,viewAllyAlertDispellable=true,mobAlertDispellable=true,
    autoAcceptEnabled=false, autoAcceptTypes={}, autoAcceptTrusted="", acceptPrefs={},
    screenPreciseNames=false, screenResetMap=false, screenContainers=1, screenFormCount=3, screenEnabled=false, screenForms={}, screenBuffRules={},
    noticeEnabled=false, noticeRules={}, noticeSize=45, noticeTime=5, noticeSound=0,
    soundRules = {},
    trackedBuffs = {}, trackedDebuffs = {}, enemyTrackedBuffs = {}, enemyTrackedDebuffs = {}, viewAllyTrackedBuffs = {}, viewAllyTrackedDebuffs = {}, mobTrackedBuffs = {}, mobTrackedDebuffs = {}, effectCatalog = {}, encyclopediaEntries = {}, catalogIconSources={}, effectAudiences = {enemy={},viewally={},mob={},spectator={}}, overviewEffectSides={}, effectAddKind = "buff",
    -- Each tracked effect has its own screen side (left/right).
    buffSides = {}, debuffSides = {}, enemyBuffSides = {}, enemyDebuffSides = {}, viewAllyBuffSides = {}, viewAllyDebuffSides = {}, mobBuffSides = {}, mobDebuffSides = {},
    -- Per-effect visual highlights; keys are exact buff/debuff names.
    buffFlashRules = {}, debuffFlashRules = {}, enemyBuffFlashRules = {}, enemyDebuffFlashRules = {}, viewAllyBuffFlashRules = {}, viewAllyDebuffFlashRules = {}, mobBuffFlashRules = {}, mobDebuffFlashRules = {}, flashPeriod = 0.5, enemyFlashPeriod = 0.5, viewAllyFlashPeriod = 0.5, mobFlashPeriod = 0.5,
    defenses = {
        ["Древесная кора"] = true, ["Крепкая броня"] = true,
        ["Преодоление"] = true, ["Праведный Дух"] = true,
        ["Благословение Покровителя"] = true
    },
    shields = { ["Акустический барьер"] = true, ["Силовое поле"] = true },
    cooldownOrder = {}, cooldownPriority = {}, effectAssignmentOrder = {},
    cooldowns = {}, overviewCooldowns = {}, viewAllyCooldowns = {}, mobCooldowns = {}, enemyCooldownEntryMode = "auto", viewAllyCooldownEntryMode = "auto", mobCooldownEntryMode = "auto" -- independent profiles
}
-- The encyclopedia was created directly as a field of this local HUD table.
local tabs = {"Layout","Overview","General","Effects","Alerts","Cooldowns","TargetMark","Diminishing","Filters"}
local PROFILE_CAPTION={enemy="ВРАГИ",viewally="СОЮЗНИКИ",mob="МОБЫ"}
local function overviewProfile(mode)
    return mode=="ally" and "viewally" or mode=="mob" and "mob" or "enemy"
end
-- All groups exposed by EnumDiminishingGroup in the client API.
local DR_TYPES={"Stun","Fear","Disable","Silence","Slow","Blind"}
local DR_KEYS={
    Stun=ENUM_DiminishingGroup_Stun,
    Fear=ENUM_DiminishingGroup_Fear,
    Disable=ENUM_DiminishingGroup_Disable,
    Silence=ENUM_DiminishingGroup_Silence,
    Slow=ENUM_DiminishingGroup_Slow,
    Blind=ENUM_DiminishingGroup_Blind
}
local DR_LABELS={[0]="1",[1]="1/2",[2]="1/4",[3]="0"}
local function diminishingLevel(states,kind)
    if type(states)~="table" then return nil end
    local enum=DR_KEYS[kind]
    local value=(enum~=nil and states[enum]) or states["ENUM_DiminishingGroup_"..kind] or states[kind]
    -- The known client API exposes integer stages 0..3, not expiry time.
    if type(value)=="table" then value=value.level or value.state end
    local n=tonumber(value)
    if n~=nil and n>=0 and n<=3 then return math.floor(n) end
    return nil
end

-- Diminishing reset timers are estimates, not exact timestamps: the game
-- API exposes the current DR stage but not the expiration time. When a stage
-- changes while visible, begin the relevant 20/15-second window. When a unit
-- is already DR-affected on first sight, begin an APPROXIMATE countdown and
-- prefix it with '~' so the UI never claims it knows the true remaining time.
local DR_RESET_MS=20000
local DR_IMMUNE_MS=15000
local DR_BLINK_PERIOD_MS=350
local function observeDiminishingLevel(unitId,kind,level,clockMs)
    if unitId==nil or type(level)~="number" then return nil,false end
    local perUnit=HUD.diminishingTrack[unitId]
    if not perUnit then perUnit={};HUD.diminishingTrack[unitId]=perUnit end
    local record=perUnit[kind]
    if not record then
        record={level=level,
            expiresAtMs=(level>0) and (clockMs+(level==3 and DR_IMMUNE_MS or DR_RESET_MS)) or nil,
            approximate=(level>0),lastSeenMs=clockMs}
        perUnit[kind]=record
    elseif level~=record.level then
        record.level=level
        record.expiresAtMs=(level>0) and (clockMs+(level==3 and DR_IMMUNE_MS or DR_RESET_MS)) or nil
        record.approximate=false
    end
    record.lastSeenMs=clockMs
    return record.expiresAtMs,record.approximate==true
end
local function formatDiminishingRemaining(ms,approximate)
    if not ms then return "?" end
    if ms<=0 then return "?" end
    local value
    if ms>=1000 then value=tostring(math.ceil(ms/1000))
    else value=string.format("%.1f",math.ceil(ms/100)/10) end
    return (approximate and "~" or "")..value
end
local function diminishingBlinkVisible(clockMs)
    return (math.floor(clockMs/DR_BLINK_PERIOD_MS)%2)==0
end

local tabText = { Effects="Эффекты", Buffs="Бафы", Debuffs="Дебафы", Alerts="Тревоги", Defenses="Защиты", Shields="Щиты", Cooldowns="Откаты", General="Панель", Share="Обмен", TargetMark="Метка", Overview="Панель", Layout="Макеты", Filters="Фильтры", Diminishing="Диминишинг", Encyclopedia="Список способностей" }
local dataText = { Buffs="trackedBuffs", Debuffs="trackedDebuffs", Alerts="alertBuffs", Defenses="defenses", Shields="shields", Cooldowns="cooldowns" }
local COLORS = {
    window = { r=.075,g=.09,b=.13,a=.96 }, line = { r=.18,g=.23,b=.30,a=.90 },
    row = { r=.10,g=.13,b=.19,a=.94 }, rowAlt={r=.13,g=.17,b=.23,a=.94},
    text={r=1,g=1,b=1,a=1},
    hidden={r=.13,g=.18,b=.24,a=.85}, warn={r=.95,g=.72,b=.20,a=.95}
}
local PALETTES = {
    {"#30BC59","зелёный"}, {"#409BF4","голубой"}, {"#CF4C61","красный"},
    {"#D6A439","золотой"}, {"#945AD5","фиолетовый"}, {"#E17A36","оранжевый"},
    {"#E2E7EB","белый"}, {"#5DC8C0","бирюзовый"}
}
-- BuffAnnounce/Scripts/mainscript.lua (backup): UnitBar Foregrounds.
-- Class colours follow the supplied palette.
-- These colours are the fixed HP palette for both party and overview.
local CLASS_HEX = {
    WARRIOR="#A58A57", PALADIN="#CCFFFF", MAGE="#2F91FF", DRUID="#FF8000",
    PSIONIC="#FF80FF", STALKER="#BCFF40", PRIEST="#FFE330",
    NECROMANCER="#F12B47", BARD="#00FFC8", ENGINEER="#87B7C5",
    WARLOCK="#7D65DB", PET="#B4B4B4"
}
local OVERVIEW_CLASS_HEX = CLASS_HEX
local function color(hex)
    local r,g,b = tostring(hex or ""):match("^#?(%x%x)(%x%x)(%x%x)$")
    if not r then return {r=.4,g=.4,b=.4,a=1} end
    return {r=tonumber(r,16)/255,g=tonumber(g,16)/255,b=tonumber(b,16)/255,a=1}
end
local function blendColor(a,b,t)
    t=math.max(0,math.min(1,tonumber(t) or 0))
    local aa=a or {r=.4,g=.4,b=.4,a=1}
    local bb=b or aa
    return {
        r=aa.r+(bb.r-aa.r)*t,
        g=aa.g+(bb.g-aa.g)*t,
        b=aa.b+(bb.b-aa.b)*t,
        a=(aa.a or 1)+((bb.a or 1)-(aa.a or 1))*t
    }
end
-- BuffAnnounce's UnitBars colourise the foreground independently from
-- backgrounds. Keep a readable tinted HP bar instead of flat neon class fills.
-- A fixed restrained class palette. No additional colour-mode selector.
local function overviewForeground(cls)
    -- Use the original class colour without tint; gradient is applied on top.
    return color(OVERVIEW_CLASS_HEX[cls] or "#818A92")
end
local function overviewEmptyHpColor(darkenPct)
    local k=math.max(0,math.min(100,tonumber(darkenPct) or 25))/100
    -- 0%: light, translucent unfilled region; 100%: near-black region.
    return blendColor({r=.37,g=.39,b=.42,a=.70},
                      {r=.025,g=.029,b=.035,a=.96},k)
end
-- A single 64-row DXT5 alpha ramp is composited over the solid HP fill.
-- Unlike the old 4 solid overlays, the ramp never creates hard stripes.
-- The top is darker and gradually becomes lighter at the bottom,
-- matching the BuffAnnounce-style bar in the user's reference.
local function overviewGradientTint(gradientPct)
    local opacity=math.max(0,math.min(100,tonumber(gradientPct) or 55))/100
    return {r=0,g=0,b=0,a=opacity}
end
local function colorDark(hex)
    local v=color(hex)
    return {r=.065+v.r*.36,g=.065+v.g*.32,b=.080+v.b*.32,a=.94}
end
local function normalizedHex(v)
    v=tostring(v or ""):gsub("%s", ""):upper():gsub("^#", "")
    if #v~=6 or not v:match("^%x+$") then return nil end
    return "#"..v
end
local function nextPalette(hex)
    for i,p in ipairs(PALETTES) do
        if p[1]==hex then return PALETTES[i%#PALETTES+1][1] end
    end
    return PALETTES[1][1]
end
local function colorTitle(hex)
    for _,p in ipairs(PALETTES) do if p[1]==hex then return p[2] end end
    return hex
end

-- Standalone class icon textures licensed MIT (resources from Universe/OLDodin).
local classTexNames={
 WARRIOR="WarriorIcon", PALADIN="PaladinIcon", MAGE="MageIcon",
 DRUID="DruidIcon", PSIONIC="PsionicIcon", STALKER="StalkerIcon",
 PRIEST="PriestIcon", NECROMANCER="NecromancerIcon", BARD="BardIcon",
 ENGINEER="EngineerIcon", WARLOCK="WarlockIcon", UNKNOWN="UnknownIcon"
}
local classTextures={}
-- BuffAnnounce uses a widget directly attached to the selected unit, with
-- autoResizeX=true, a center bind point and an initial position at the avatar.
-- Retain compact per-style dimensions; do NOT scale the surrounding HUD.
-- Match the source BuffAnnounce 3D geometry per style instead of forcing
-- all textures into square metre bounds (the latter separated the arrows).
-- v1.9.13: BuffAnnounce's runtime 3D-marker approach.
-- Fixed 2x2-metre world bounds; animate the widget's VIRTUAL size, not the
-- object-bound geometry. Previous 0 x 4.96 m bounds made arrows diverge.
-- A single marker style applies to all selected unit types.
local MARK_STYLES={
    classic={label="Classic",texture="ClassicTarget",front="ClassicTargetHighlight",
        startVirtual=150,finishVirtual=120,resizeSpeed=500,rotateSpeed=7000,height=-1},
    triple={label="Triple Arrows",texture="TripleArrowsM",front="Empty",
        startVirtual=190,finishVirtual=190,resizeSpeed=0,rotateSpeed=0,height=0},
    pvp={label="PvP Crosshair",texture="TMEnemy",front="Empty",
        startVirtual=190,finishVirtual=170,resizeSpeed=800,rotateSpeed=10000,height=-1},
    focus={label="Голубой прицел",texture="APHFocus",front="Empty",color="#45DFFF",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    amber={label="Янтарный ромб",texture="APHAmber",front="Empty",color="#FFC16A",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    rune={label="Рунное кольцо",texture="APHRune",front="Empty",color="#CE88FF",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    coral={label="Коралловые стрелки",texture="APHCoral",front="Empty",color="#FF746E",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    shield={label="Мятный щит",texture="APHShield",front="Empty",color="#66FFC0",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    ice={label="Ледяные дуги",texture="APHIce",front="Empty",color="#83CCFF",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    fire={label="Огненное кольцо",texture="APHFire",front="Empty",color="#FF6328",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    gold={label="Золотой ромб",texture="APHGold",front="Empty",color="#FFD94B",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    rush={label="Голубые шевроны",texture="APHRush",front="Empty",color="#00E7FF",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    neon={label="Неоновая рамка",texture="APHNeon",front="Empty",color="#FF56DA",startVirtual=180,finishVirtual=166,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidStar={label="Рейд: золотая звезда",texture="APHRaidStar",front="Empty",color="#FFDA55",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidCircle={label="Рейд: оранжевый круг",texture="APHRaidCircle",front="Empty",color="#FF9C44",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidDiamond={label="Рейд: фиолетовый ромб",texture="APHRaidDiamond",front="Empty",color="#D585FF",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidTriangle={label="Рейд: зелёный треугольник",texture="APHRaidTriangle",front="Empty",color="#6BE866",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidMoon={label="Рейд: серебряный месяц",texture="APHRaidMoon",front="Empty",color="#DBE8FF",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidSquare={label="Рейд: синий квадрат",texture="APHRaidSquare",front="Empty",color="#5DBAFF",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidCross={label="Рейд: красный крест",texture="APHRaidCross",front="Empty",color="#FF625A",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1},
    raidSkull={label="Рейд: белый череп",texture="APHRaidSkull",front="Empty",color="#FFF8E8",startVirtual=150,finishVirtual=140,resizeSpeed=700,rotateSpeed=0,height=-1}
}

HUD.markStyleOrder={"classic","triple","pvp","focus","amber","rune","coral","shield","ice","fire","gold","rush","neon","raidStar","raidCircle","raidDiamond","raidTriangle","raidMoon","raidSquare","raidCross","raidSkull"}

local function initializeMarkTextures()
    local ok,provider=pcall(common.GetAddonRelatedTextureGroup,"mark")
    if not ok or not provider then return end
    for _,style in pairs(MARK_STYLES) do
        for _,textureName in ipairs({style.texture,style.front}) do
            if textureName and not HUD.markTextures[textureName] then
                local good,texture=pcall(function() return provider:GetTexture(textureName) end)
                if good and texture then HUD.markTextures[textureName]=texture end
            end
        end
    end
end
local function initializeClassTextures()
    local ok,provider=pcall(common.GetAddonRelatedTextureGroup,"class")
    if not ok or not provider then return end
    for cls,key in pairs(classTexNames) do
        local good,value=pcall(function() return provider:GetTexture(key) end)
        if good then classTextures[cls]=value end
    end
end

local function loadCharacterSettingsAndUI()
local assignmentKeys={
    "cooldowns","overviewCooldowns","viewAllyCooldowns","mobCooldowns",
    "cooldownOrder","cooldownPriority","effectAssignmentOrder","overviewCooldownsSides","mobCooldownsSides","cooldownsSides","trackedBuffs","trackedDebuffs","enemyTrackedBuffs","enemyTrackedDebuffs",
    "effectAudiences","effectCatalog","encyclopediaEntries","overviewEffectSides","buffSides","debuffSides","enemyBuffSides","enemyDebuffSides",
    "buffFlashRules","debuffFlashRules","enemyBuffFlashRules","enemyDebuffFlashRules",
    "screenBuffRules","soundRules","alertBuffs","enemyAlertBuffs","viewAllyAlertBuffs","mobAlertBuffs"
}
-- The client can write names with spaces as table keys, then omit them on reload.
-- Escape assignment keys to a reversible identifier valid in user.cfg.
function HUD.encodeAssignmentKeys(value)
    if type(value)~="table" then return value end
    local result={}
    for key,entry in pairs(value) do
        if type(key)=="string" and (key:find("[^A-Za-z0-9_]") or key:sub(1,5)=="APHK_") then
            key="APHK_"..key:gsub(".",function(byte) return ("%02X"):format(byte:byte()) end)
        end
        result[key]=HUD.encodeAssignmentKeys(entry)
    end
    return result
end
function HUD.decodeAssignmentKeys(value)
    if type(value)~="table" then return value end
    local result={}
    for key,entry in pairs(value) do
        local hex=type(key)=="string" and key:match("^APHK_([0-9A-F]+)$")
        if hex and #hex%2==0 then
            key=hex:gsub("..",function(pair) return string.char(tonumber(pair,16)) end)
        end
        result[key]=HUD.decodeAssignmentKeys(entry)
    end
    return result
end
local function getCfg(stored)
    local c = {}
    for k,v in pairs(DEFAULT) do
        if type(v) == 'table' then
            c[k] = {}
            for n, val in pairs(v) do c[k][n] = val end
            if type(stored[k]) == 'table' then
                -- User-set lists replace defaults; empty lists are intentionally allowed.
                c[k] = stored[k]
            end
        else
            if stored[k] == nil then c[k] = v else c[k] = stored[k] end
        end
    end
    if stored.petBlockedClasses==nil and stored.petBlockEnabled then
        local allowed=type(stored.petAllowedClasses)=="table" and stored.petAllowedClasses or {}
        for _,class in ipairs({"DRUID","NECROMANCER","ENGINEER"}) do
            c.petBlockedClasses[class]=not allowed[class]
        end
    end
    if tonumber(stored.assignmentSchema)==2 then
        for _,key in ipairs(assignmentKeys) do
            c[key]=HUD.decodeAssignmentKeys(c[key])
        end
    end
    return c
end
local settings=getCfg(userMods.GetGlobalConfigSection(common.GetAddonName()) or {})
function HUD.assignmentText(value)
    if type(value)=="string" then return value end
    if value==nil then return nil end
    local ok,text=pcall(userMods.FromWString,value)
    return ok and type(text)=="string" and text or nil
end
do
    local stored=userMods.GetGlobalConfigSection(common.GetAddonName()) or {}
    local section=userMods.GetGlobalConfigSection(common.GetAddonName().."_Assignments")
    HUD.legacyAssignmentsPresent=type(section)=="table"
    HUD.assignmentMigrationNeeded=stored.assignmentData~=nil or stored.assignmentBackup~=nil
        or HUD.legacyAssignmentsPresent or tonumber(stored.assignmentSchema)==1
    local snapshot
    local migrated=false
    if tonumber(stored.assignmentSchema)~=1 and tonumber(stored.assignmentSchema)~=2 then
        local decoded=APH_CodeExchange.Decode(HUD.assignmentText(stored.assignmentData))
        if not decoded and HUD.legacyAssignmentsPresent and tonumber(section.version)==2 then
            decoded=APH_CodeExchange.Decode(HUD.assignmentText(section.data))
        end
        if not decoded then
            decoded=APH_CodeExchange.Decode(HUD.assignmentText(stored.assignmentBackup))
        end
        snapshot=decoded and decoded.data
        migrated=snapshot~=nil
        if not snapshot and HUD.legacyAssignmentsPresent and tonumber(section.version)==1 then
            snapshot=section
        end
    end
    if snapshot then
        for _,key in ipairs(assignmentKeys) do
            if type(snapshot[key])=="table" then settings[key]=snapshot[key] end
        end
    end
    if migrated or tonumber(stored.assignmentSchema)==1 or tonumber(stored.assignmentSchema)==2 then
        settings.targetCooldowns={}
        settings.targetBuffs={}
        settings.targetDebuffs={}
        settings.viewAllyTrackedBuffs={}
        settings.viewAllyTrackedDebuffs={}
        settings.mobTrackedBuffs={}
        settings.mobTrackedDebuffs={}
    end
end
local savedIconSources=userMods.GetGlobalConfigSection(common.GetAddonName().."_IconSources")
if type(savedIconSources)=="table" then
    if savedIconSources.assignmentSchema==2 then
        savedIconSources=HUD.decodeAssignmentKeys(savedIconSources)
    end
    for name,sources in pairs(savedIconSources) do
        if type(sources)=="table" then
            settings.catalogIconSources[name]=settings.catalogIconSources[name] or {}
            for kind,id in pairs(sources) do
                if settings.catalogIconSources[name][kind]==nil then
                    settings.catalogIconSources[name][kind]=id
                end
            end
        end
    end
end
-- Migrate existing profiles without removing the user's spell lists or layout.
if type(settings.overviewModesEnabled)~="table" then settings.overviewModesEnabled={} end
for _,key in ipairs({"enemy","ally","mob","spectator"}) do
    if type(settings.overviewModesEnabled[key])~="boolean" then
        settings.overviewModesEnabled[key]=true
    end
end
for _,key in ipairs({"groupCollapsed","overviewCollapsed","targetersCollapsed"}) do
    if type(settings[key])~="boolean" then settings[key]=false end
end
if type(settings.raidShow1)~="boolean" then settings.raidShow1=true end
if type(settings.raidShow2)~="boolean" then settings.raidShow2=true end
if type(settings.raidOrder)~="table" then settings.raidOrder={} end
if type(settings.layoutPresets)~="table" then settings.layoutPresets={} end
if settings.layoutSelected~="arena" and settings.layoutSelected~="raid" and
   settings.layoutSelected~="chd" and settings.layoutSelected~="custom" then
    settings.layoutSelected="custom"
end
if type(settings.overviewCooldowns)~="table" then settings.overviewCooldowns={} end
for _,key in ipairs({
    "viewAllyTrackedBuffs","viewAllyTrackedDebuffs","mobTrackedBuffs","mobTrackedDebuffs",
    "viewAllyBuffSides","viewAllyDebuffSides","mobBuffSides","mobDebuffSides",
    "viewAllyBuffFlashRules","viewAllyDebuffFlashRules","mobBuffFlashRules","mobDebuffFlashRules",
    "enemyAlertBuffs","viewAllyAlertBuffs","mobAlertBuffs","viewAllyCooldowns","mobCooldowns"
}) do
    if type(settings[key])~="table" then settings[key]={} end
end
local ROSTER_MODES = {"enemy", "ally", "mob", "spectator"}
local ROSTER_MODE_LABELS = {
    enemy = "Противники",
    ally = "Союзники",
    mob = "Мобы",
    spectator = "Спектатор"
}
local ROSTER_MODE_TITLES = {
    enemy = "ВРАЖДЕБНЫЕ",
    ally = "ДРУЖЕСТВЕННЫЕ",
    mob = "МОБЫ",
    spectator = "СПЕКТАТОР"
}
if not ROSTER_MODE_LABELS[settings.rosterMode] then settings.rosterMode="enemy" end
if type(settings.showTargetSelector)~="boolean" then settings.showTargetSelector=true end
-- Migration from the selected-target filter: independent visible-unit overview.
if settings.overviewV199~=true then
    settings.showEnemyRoster=true
    settings.overviewClickTarget=false -- NEVER change target on list click by default.
    settings.overviewPageSize=12
    settings.overviewV199=true
end
if type(settings.overviewShowClass)~="boolean" then settings.overviewShowClass=true end
if type(settings.overviewShowArmor)~="boolean" then settings.overviewShowArmor=true end
settings.partyClassSize=math.max(10,math.min(48,math.floor(tonumber(settings.partyClassSize) or 20)))
    settings.partyShieldHeight=math.max(2,math.min(10,math.floor(tonumber(settings.partyShieldHeight) or DEFAULT.partyShieldHeight)))
    settings.partyArmorSize=math.max(10,math.min(48,math.floor(tonumber(settings.partyArmorSize) or 17)))
    if type(settings.showPartyArmor)~="boolean" then settings.showPartyArmor=true end
settings.overviewClassIconSize=math.max(12,math.min(64,math.floor(tonumber(settings.overviewClassIconSize) or 20)))
settings.overviewArmorIconSize=math.max(12,math.min(64,math.floor(tonumber(settings.overviewArmorIconSize) or 17)))
settings.overviewDiminishingIconSize=math.max(14,math.min(40,math.floor(tonumber(settings.overviewDiminishingIconSize) or 20)))
settings.overviewColorStyle="serious"
settings.overviewDarken=math.max(0,math.min(100,math.floor(tonumber(settings.overviewDarken) or 25)))
settings.overviewGradient=math.max(0,math.min(100,math.floor(tonumber(settings.overviewGradient) or 55)))
if type(settings.overviewArmorBuffName)~="string" or settings.overviewArmorBuffName=="" then
    settings.overviewArmorBuffName="Адаптивная броня;Броня"
end
if type(settings.showHpPercent)~="boolean" then settings.showHpPercent=true end
if type(settings.overviewShowHpPercent)~="boolean" then settings.overviewShowHpPercent=true end
if type(settings.overviewShowPets)~="boolean" then settings.overviewShowPets=true end
if type(settings.overviewShowDiminishing)~="boolean" then settings.overviewShowDiminishing=true end
if type(settings.dragUnlocked)~="boolean" then settings.dragUnlocked=false end
if type(settings.overviewDragUnlocked)~="boolean" then settings.overviewDragUnlocked=false end
if type(settings.overviewClickTarget)~="boolean" then settings.overviewClickTarget=false end
settings.overviewPageSize=math.max(3,math.min(16,math.floor(tonumber(settings.overviewPageSize) or 12)))
settings.overviewWidth=math.max(220,math.min(720,math.floor(tonumber(settings.overviewWidth) or 318)))
settings.overviewRowHeight=math.max(24,math.min(80,math.floor(tonumber(settings.overviewRowHeight) or 36)))
settings.overviewRowGap=math.max(0,math.min(25,math.floor(tonumber(settings.overviewRowGap) or 1)))
-- The game discloses another player's target only when that player is selected.
-- Default to recently observed incoming attacks, which work independently of selection.
if settings.targeterMode~="attacks" and settings.targeterMode~="targets" then
    settings.targeterMode="attacks"
end
settings.colorMode="class" -- permanent BuffAnnounce class palette; migrate old single-colour profiles
settings.hpColor=normalizedHex(settings.hpColor) or DEFAULT.hpColor
settings.shieldColor=normalizedHex(settings.shieldColor) or DEFAULT.shieldColor
settings.frameColor=normalizedHex(settings.frameColor) or DEFAULT.frameColor
settings.alertColor=normalizedHex(settings.alertColor) or DEFAULT.alertColor
if not MARK_STYLES[settings.targetMarkStyle] then settings.targetMarkStyle="classic" end
if settings.targetMarkColorMode~="class" then settings.targetMarkColorMode="custom" end
settings.targetMarkColor=normalizedHex(settings.targetMarkColor) or DEFAULT.targetMarkColor
settings.targetMarkSize=math.max(50,math.min(300,tonumber(settings.targetMarkSize) or 100))
settings.targetMarkOffsetX=math.max(-60,math.min(60,tonumber(settings.targetMarkOffsetX) or 0))
settings.targetMarkOffsetY=math.max(-30,math.min(80,tonumber(settings.targetMarkOffsetY) or 0))
-- BuffAnnounce-style independent preferences by selected target type.
-- "enemy" = hostile PLAYER, "ally" = friendly PLAYER (including avatar),
-- "mob" = any non-player unit. The unit frame is independent of the 3D marker.
local MARK_CATEGORIES={"enemy","ally","mob"}
local MARK_CATEGORY_LABEL={enemy="ВРАГИ",ally="СОЮЗНИКИ",mob="МОБЫ"}
if type(settings.targetMarkProfiles)~="table" then settings.targetMarkProfiles={} end
for _,kind in ipairs(MARK_CATEGORIES) do
    local profile=settings.targetMarkProfiles[kind]
    if type(profile)~="table" then profile={} end
    if type(profile.enabled)~="boolean" then profile.enabled=true end
    if type(profile.showFrame)~="boolean" then profile.showFrame=true end
    if not MARK_STYLES[profile.style] then profile.style=settings.targetMarkStyle end
    profile.colorMode=profile.colorMode=="class" and "class" or (profile.colorMode=="custom" and "custom" or settings.targetMarkColorMode)
    profile.color=normalizedHex(profile.color) or settings.targetMarkColor
    profile.size=math.max(50,math.min(300,tonumber(profile.size) or settings.targetMarkSize))
    profile.offsetX=math.max(-60,math.min(60,tonumber(profile.offsetX) or settings.targetMarkOffsetX))
    profile.offsetY=math.max(-30,math.min(80,tonumber(profile.offsetY) or settings.targetMarkOffsetY))
    if type(profile.pulse)~="boolean" then profile.pulse=settings.targetMarkPulse end
    settings.targetMarkProfiles[kind]=profile
end
if not settings.viewerDefaultsV197 then
    -- In older releases ally/mob target frames were OFF by default.
    -- The new always-on selector is meant to show any selected category.
    for _,kind in ipairs(MARK_CATEGORIES) do
        settings.targetMarkProfiles[kind].showFrame=true
    end
    settings.viewerDefaultsV197=true
end
-- Upgrade once: keep the former enemy profile as the common marker appearance.
-- All classes of targets (friendly players, hostile players, NPCs) now use it.
if not settings.unifiedMarkV1912 then
    local old=settings.targetMarkProfiles.enemy
    settings.targetMarkProfiles.universal={}
    for k,v in pairs(old or {}) do settings.targetMarkProfiles.universal[k]=v end
    settings.targetMarkProfiles.universal.enabled=true
    settings.unifiedMarkV1912=true
end
local function selectedMarkProfile()
    if type(settings.targetMarkProfiles.universal)~="table" then
        local old=settings.targetMarkProfiles.enemy or {}
        local common={}
        for k,v in pairs(old) do common[k]=v end
        common.enabled=true
        settings.targetMarkProfiles.universal=common
    end
    return settings.targetMarkProfiles.universal
end
local renderEnemyRoster -- category-based inspect panel (enemy / friendly / mobs / spectator)
local renderTargetModeSelector -- always-on category selector above selected-target bar
-- Forward declarations: earlier rendering closures must refer to LOCAL functions.
-- Without these, an active target could cause "attempt to call global ... (a nil value)"
-- in the EVENT_SECOND_TIMER handler.
local classifyTargetKind
local inPreviewMode

local function clampNum(v,lo,hi,fallback)
    v=tonumber(v) or fallback
    return math.max(lo, math.min(hi, math.floor(v+0.5)))
end
-- Only migrate values that match v0.3 defaults; preserve manually customized sizes/colours.
-- A new layout deliberately removes the large window chrome, emulating compact Universe frames.
if tonumber(settings.hudStyleVersion or 0) < 4 then
    if settings.frameWidth == 430 then settings.frameWidth = DEFAULT.frameWidth end
    if settings.rowHeight == 72 then settings.rowHeight = DEFAULT.rowHeight end
    if settings.iconSize == 20 then settings.iconSize = DEFAULT.iconSize end
    if settings.hpColor == "#30BC59" then settings.hpColor = DEFAULT.hpColor end
    if settings.frameColor == "#87552B" then settings.frameColor = DEFAULT.frameColor end
    if settings.showClass == true then settings.showClass = false end
    settings.hudStyleVersion = 4
end
settings.frameWidth=clampNum(settings.frameWidth,240,720,DEFAULT.frameWidth)
settings.rowHeight=clampNum(settings.rowHeight,58,120,DEFAULT.rowHeight)
-- Independent distance between adjacent player frames (0 means flush).
settings.rowSpacing=clampNum(settings.rowSpacing,0,60,DEFAULT.rowSpacing)
settings.iconSize=clampNum(settings.iconSize,12,64,DEFAULT.iconSize)
if settings.buffPosition~="left" and settings.buffPosition~="right" then settings.buffPosition="right" end
if tonumber(settings.hudStyleVersion or 0)<5 then
    settings.showClass=true -- explicit v0.5 request: class IMAGE on the left
    if settings.iconSize == 17 then settings.iconSize=20 end
    settings.hudStyleVersion=5
end
-- v0.6: effects are left-aligned by default; cooldowns remain user-selectable.
if tonumber(settings.hudStyleVersion or 0)<6 then
    settings.buffPosition="left"
    settings.hudStyleVersion=6
end
if settings.cooldownRightDefaultApplied~=true then
    settings.cooldownPosition="right"
    settings.cooldownRightDefaultApplied=true
end
if settings.cooldownPosition~="left" and settings.cooldownPosition~="bottom" and settings.cooldownPosition~="right" then
    settings.cooldownPosition="right"
end
if settings.cooldownEntryMode~="auto" and settings.cooldownEntryMode~="manual" then
    settings.cooldownEntryMode="auto"
end
settings.buffIconSize=clampNum(settings.buffIconSize,12,72,DEFAULT.buffIconSize)
settings.buffIconCount=clampNum(settings.buffIconCount,1,10,DEFAULT.buffIconCount)
settings.partyBuffIconGap=clampNum(settings.partyBuffIconGap,0,16,DEFAULT.partyBuffIconGap)
settings.partyCooldownIconGap=clampNum(settings.partyCooldownIconGap,0,16,DEFAULT.partyCooldownIconGap)
settings.overviewBuffIconSize=clampNum(settings.overviewBuffIconSize,12,56,DEFAULT.overviewBuffIconSize)
settings.overviewBuffIconGap=clampNum(settings.overviewBuffIconGap,0,16,DEFAULT.overviewBuffIconGap)
settings.overviewCooldownIconGap=clampNum(settings.overviewCooldownIconGap,0,16,DEFAULT.overviewCooldownIconGap)
settings.overviewCooldownIconSize=clampNum(settings.overviewCooldownIconSize,12,64,DEFAULT.overviewCooldownIconSize)
-- v0.7 migrates the previous left-to-right presentation into RTL once.
if tonumber(settings.hudStyleVersion or 0)<7 then
    settings.buffPosition="right"
    settings.hudStyleVersion=7
end
-- v0.8: preserve user-selected buff side and size; remove automatic defense presets.
-- Defenses formerly lived in a dedicated tab; tracked positive effects now use Buffs.
if tonumber(settings.hudStyleVersion or 0)<8 then
    settings.defenses={}
    settings.shields={}
    settings.hudStyleVersion=8
end
-- v0.9: visual icon size never changes the actual player bar width or height.
if tonumber(settings.hudStyleVersion or 0)<9 then
    settings.hudStyleVersion=9
end
if tonumber(settings.hudStyleVersion or 0)<10 then
    settings.hudStyleVersion=10
end
-- v1.3: migrate the old one-for-all side into individual effect placements.
-- The legacy key is kept only long enough to read v1.2 settings.
if type(settings.buffSides)~="table" then settings.buffSides={} end
if type(settings.debuffSides)~="table" then settings.debuffSides={} end
if tonumber(settings.hudStyleVersion or 0)<11 then
    local previousSide=settings.buffPosition=="left" and "left" or "right"
    for name,enabled in pairs(settings.trackedBuffs or {}) do
        if enabled and settings.buffSides[name]==nil then settings.buffSides[name]=previousSide end
    end
    for name,enabled in pairs(settings.trackedDebuffs or {}) do
        if enabled and settings.debuffSides[name]==nil then settings.debuffSides[name]=previousSide end
    end
    settings.hudStyleVersion=11
end
HUD.effectPositions={
    left={label="Снизу слева",short="Л низ",left=true,next="top-left"},
    ["top-left"]={label="Сверху слева",short="Л верх",left=true,top=true,next="top-right"},
    ["top-right"]={label="Сверху справа",short="П верх",top=true,next="right"},
    right={label="Снизу справа",short="П низ",next="left"},
}
-- Discard stale/invalid placements and give newly tracked effects a default.
for _,entry in ipairs({{"trackedBuffs","buffSides"},{"trackedDebuffs","debuffSides"}}) do
    local tracked,sides=settings[entry[1]],settings[entry[2]]
    for name in pairs(sides) do
        if not tracked[name] then sides[name]=nil end
    end
    for name,enabled in pairs(tracked) do
        if enabled and not HUD.effectPositions[sides[name]] then sides[name]="right" end
    end
end
settings.buffPosition=nil -- no longer a global option
settings.effectAddKind=(settings.effectAddKind=="debuff") and "debuff" or "buff"
if type(settings.buffFlashRules)~="table" then settings.buffFlashRules={} end
if type(settings.debuffFlashRules)~="table" then settings.debuffFlashRules={} end
-- One-phase duration in seconds, 0.1 ... 1.0 with 100 ms granularity.
local function normalizeFlashPeriod(v)
    v=tonumber(v) or DEFAULT.flashPeriod
    return math.max(0.1,math.min(1.0,math.floor(v*10+0.5)/10))
end
settings.flashPeriod=normalizeFlashPeriod(settings.flashPeriod)
for _,key in ipairs({"enemyFlashPeriod","viewAllyFlashPeriod","mobFlashPeriod"}) do
    settings[key]=normalizeFlashPeriod(settings[key])
end
for _,key in ipairs({"enemyCooldownEntryMode","viewAllyCooldownEntryMode","mobCooldownEntryMode"}) do
    if settings[key]~="manual" and settings[key]~="auto" then settings[key]="auto" end
end
for _,key in ipairs({"buffFlashRules","debuffFlashRules","enemyBuffFlashRules","enemyDebuffFlashRules",
    "viewAllyBuffFlashRules","viewAllyDebuffFlashRules","mobBuffFlashRules","mobDebuffFlashRules"}) do
    for name,rule in pairs(settings[key]) do
        if type(rule)~="table" then
            settings[key][name]=nil
        else
            rule.enabled=rule.enabled==true
            rule.frameBlink=rule.frameBlink==true
            rule.color=normalizedHex(rule.color) or (key:find("Debuff") or key=="debuffFlashRules") and "#FF3860" or "#FFD43B"
        end
    end
end
if type(settings.alertBuffs)~="table" then settings.alertBuffs={} end
for _,name in ipairs({"enemy","viewAlly","mob"}) do
    for _,suffix in ipairs({"Controls","Dispellable"}) do
        local key=name.."Alert"..suffix
        if type(settings[key])~="boolean" then settings[key]=true end
    end
    local key=name.."AlertColor"
    settings[key]=normalizedHex(settings[key]) or DEFAULT[key]
end
if type(settings.alertControls)~="boolean" then settings.alertControls=true end
if type(settings.alertDispellable)~="boolean" then settings.alertDispellable=true end
-- Previous v0.5 overrides were numbers. They stay as manually specified seconds.
for name, value in pairs(settings.cooldowns or {}) do
    if value==true then settings.cooldowns[name]="auto" end
end

-- v1.9.44: one shared effects profile for the ENTIRE Overview (enemy,
-- friendly players, mobs). The party profile stays separate. Merge and retire
-- old per-category effects without losing saved names, sides or blink rules.
-- Migration is idempotent: cleared old tables cannot resurrect a deleted buff.
local OVERVIEW_EFFECT_LEGACY_MAP={
    enemyTrackedBuffs={"viewAllyTrackedBuffs","mobTrackedBuffs"},
    enemyTrackedDebuffs={"viewAllyTrackedDebuffs","mobTrackedDebuffs"},
    enemyBuffSides={"viewAllyBuffSides","mobBuffSides"},
    enemyDebuffSides={"viewAllyDebuffSides","mobDebuffSides"},
    enemyBuffFlashRules={"viewAllyBuffFlashRules","mobBuffFlashRules"},
    enemyDebuffFlashRules={"viewAllyDebuffFlashRules","mobDebuffFlashRules"}
}
local function mergeLegacyOverviewEffects()
    HUD.Encyclopedia.Ensure(settings)
    local legacyAudiences={}
    for audience,keys in pairs({
        viewally={"viewAllyTrackedBuffs","viewAllyTrackedDebuffs"},
        mob={"mobTrackedBuffs","mobTrackedDebuffs"}
    }) do
        for _,key in ipairs(keys) do
            for name,enabled in pairs(settings[key]) do
                if enabled==true then
                    legacyAudiences[name]=legacyAudiences[name] or {}
                    legacyAudiences[name][audience]=true
                end
            end
        end
    end
    for name,audiences in pairs(legacyAudiences) do
        local wasShared=settings.enemyTrackedBuffs[name] or settings.enemyTrackedDebuffs[name]
        local wasEnemy=settings.targetBuffs[name] or settings.targetDebuffs[name]
        for audience,flags in pairs(settings.effectAudiences) do
            if flags[name]==nil then
                flags[name]=audiences[audience]==true
                    or (wasEnemy and audience=="enemy")==true
                    or (wasShared and audience~="mob")==true
            end
        end
    end
    for target,oldKeys in pairs(OVERVIEW_EFFECT_LEGACY_MAP) do
        local shared=settings[target]
        if type(shared)~="table" then shared={};settings[target]=shared end
        for _,oldKey in ipairs(oldKeys) do
            local previous=settings[oldKey]
            if type(previous)=="table" then
                if next(previous) then HUD.assignmentMigrationNeeded=true end
                for name,rule in pairs(previous) do
                    -- Enemy (the old primary overview profile) wins on conflicts.
                    if shared[name]==nil then shared[name]=rule end
                end
            end
            settings[oldKey]={}
        end
    end
    settings.overviewEffectsSharedV1944=true
end
mergeLegacyOverviewEffects()

-- Persist the name catalog independently of audience selection. An effect can
-- have both audience checkboxes cleared and still stay editable in the list.
if type(settings.effectCatalog)~="table" then settings.effectCatalog={} end
for _,listKey in ipairs({"trackedBuffs","trackedDebuffs","enemyTrackedBuffs","enemyTrackedDebuffs",
    "viewAllyTrackedBuffs","viewAllyTrackedDebuffs","mobTrackedBuffs","mobTrackedDebuffs"}) do
    for name,enabled in pairs(settings[listKey] or {}) do
        if enabled then settings.effectCatalog[name]=true end
    end
end
-- Friendly and hostile units have independent tracked effects, sides and colours.
-- Legacy trackedBuffs/trackedDebuffs remain the FRIENDLY configuration.
if HUD.Encyclopedia then HUD.Encyclopedia.Ensure(settings) end
local EFFECT_KEYMAP={
    ally={Buffs="trackedBuffs",Debuffs="trackedDebuffs",sideBuff="buffSides",sideDebuff="debuffSides",flashBuff="buffFlashRules",flashDebuff="debuffFlashRules"},
    enemy={Buffs="enemyTrackedBuffs",Debuffs="enemyTrackedDebuffs",sideBuff="enemyBuffSides",sideDebuff="enemyDebuffSides",flashBuff="enemyBuffFlashRules",flashDebuff="enemyDebuffFlashRules"},
    -- Shared Overview effects; ALERTS and COOLDOWNS remain category-specific.
    viewally={Buffs="enemyTrackedBuffs",Debuffs="enemyTrackedDebuffs",sideBuff="enemyBuffSides",sideDebuff="enemyDebuffSides",flashBuff="enemyBuffFlashRules",flashDebuff="enemyDebuffFlashRules"},
    mob={Buffs="enemyTrackedBuffs",Debuffs="enemyTrackedDebuffs",sideBuff="enemyBuffSides",sideDebuff="enemyDebuffSides",flashBuff="enemyBuffFlashRules",flashDebuff="enemyDebuffFlashRules"}
}
local function scopedEffectKey(page,scope)
    local info=EFFECT_KEYMAP[scope or HUD.effectScope] or EFFECT_KEYMAP.ally
    return info[page]
end
local function effectSideKeyForPage(page,scope)
    local info=EFFECT_KEYMAP[scope or HUD.effectScope] or EFFECT_KEYMAP.ally
    return page=="Buffs" and info.sideBuff or page=="Debuffs" and info.sideDebuff or nil
end
function HUD.audienceForMode(mode)
    return mode=="ally" and "viewally" or mode
end
function HUD.configuredEffectSide(name,page,scope,audience)
    local sides=audience and settings.overviewEffectSides[audience]
    local default=settings[effectSideKeyForPage(page,scope)][name]
    local position=sides and sides[name] or default
    return HUD.effectPositions[position] and position or "right"
end
function HUD.setEffectSide(name,page,scope,audience,side)
    if not audience then
        settings[effectSideKeyForPage(page,scope)][name]=side
        return
    end
    if type(settings.overviewEffectSides[audience])~="table" then settings.overviewEffectSides[audience]={} end
    settings.overviewEffectSides[audience][name]=side
end
local function effectSide(effect,scope)
    if not effect or not effect.name then return "right" end
    return HUD.configuredEffectSide(effect.name,effect.kind=="debuff" and "Debuffs" or "Buffs",scope or "ally")
end
local function flashKeyForPage(page,scope)
    local info=EFFECT_KEYMAP[scope or HUD.effectScope] or EFFECT_KEYMAP.ally
    return page=="Buffs" and info.flashBuff or page=="Debuffs" and info.flashDebuff or nil
end
local function overviewCooldownKey(mode)
    return mode=="mob" and "mobCooldowns" or "overviewCooldowns"
end
function HUD.cooldownSide(key,name)
    local side=settings[key.."Sides"][name]
    if key=="cooldowns" then return side or settings.cooldownPosition end
    side=side or settings.overviewCooldownSide
    return side=="left" and "left" or "right"
end
local function profileCooldownKey()
    if HUD.settingsContext~="target" then return "cooldowns" end
    return overviewCooldownKey(HUD.targetProfile)
end
-- Unordered abilities follow the saved ones in alphabetical order.
function HUD.cooldownComesFirst(key,a,b,display)
    if display then
        local priorities=settings.cooldownPriority[key] or {}
        local first=tonumber(priorities[a]) or 0
        local second=tonumber(priorities[b]) or 0
        if first~=second then return first>second end
    end
    local order=settings.cooldownOrder[key]
    local first=order and tonumber(order[a]) or math.huge
    local second=order and tonumber(order[b]) or math.huge
    if first~=second then return first<second end
    return a<b
end
local function profileCooldownModeKey()
    if HUD.settingsContext~="target" then return "cooldownEntryMode" end
    return HUD.targetProfile=="mob" and "mobCooldownEntryMode" or "enemyCooldownEntryMode"
end
local function flashPeriodKey(scope)
    -- Overview icon/frame flashing is shared together with effect rules.
    return scope=="ally" and "flashPeriod" or "enemyFlashPeriod"
end
local function flashPhaseFor(scope)
    local key=flashPeriodKey(scope)
    local period=normalizeFlashPeriod(settings[key])
    local periodTicks=math.max(HUD.fastTimerRunning and 1 or 10,math.floor(period*10+0.5))
    return math.floor(HUD.flashTicks/periodTicks)%2==0
end
local function castCacheKey(scope,id,name)
    return tostring(scope)..":"..tostring(id or name or "")
end
local function profileAlertsKey()
    if HUD.settingsContext~="target" then return "alertBuffs" end
    return ({enemy="enemyAlertBuffs",viewally="viewAllyAlertBuffs",mob="mobAlertBuffs"})[HUD.targetProfile] or "enemyAlertBuffs"
end
local function profileAlertOption(field)
    if HUD.settingsContext~="target" then return "alert"..field end
    local prefix=({enemy="enemy",viewally="viewAlly",mob="mob"})[HUD.targetProfile] or "enemy"
    return prefix.."Alert"..field
end
local function liveAlertOption(scope,field)
    local prefix=({enemy="enemy",viewally="viewAlly",mob="mob"})[scope]
    return prefix and (prefix.."Alert"..field) or ("alert"..field)
end
local function getFlashRule(page,name,create,scope)
    local key=flashKeyForPage(page,scope)
    if not key or not name then return nil end
    local rule=settings[key][name]
    if not rule and create then
        rule={enabled=false,frameBlink=false,color=(page=="Debuffs" and "#FF3860" or "#FFD43B")}
        settings[key][name]=rule
    end
    return rule
end
local function getEffectFlashRule(effect,scope)
    if not effect or not effect.name then return nil end
    local page=effect.kind=="debuff" and "Debuffs" or "Buffs"
    local rule=getFlashRule(page,effect.name,false,scope or "ally")
    return (rule and (rule.enabled or rule.frameBlink)) and rule or nil
end

-- Compare game config tables directly. APH1 limits apply only to text exchange.
function HUD.copyAssignmentValue(value)
    if type(value)=="userdata" then return HUD.assignmentText(value) or value end
    if type(value)~="table" then return value end
    local copy={}
    for key,entry in pairs(value) do copy[key]=HUD.copyAssignmentValue(entry) end
    return copy
end
function HUD.assignmentSnapshot(source)
    local snapshot={}
    for _,key in ipairs(assignmentKeys) do
        snapshot[key]=type(source[key])=="table" and HUD.copyAssignmentValue(source[key]) or {}
    end
    return snapshot
end
function HUD.equalAssignments(first,second)
    if first==second then return true end
    if type(first)~="table" or type(second)~="table" then return false end
    for key,value in pairs(first) do
        if not HUD.equalAssignments(value,second[key]) then return false end
    end
    for key in pairs(second) do
        if first[key]==nil then return false end
    end
    return true
end

function HUD.persistedAssignments(stored)
    local snapshot=HUD.assignmentSnapshot(stored)
    if tonumber(stored.assignmentSchema)==2 then return HUD.decodeAssignmentKeys(snapshot) end
    return snapshot
end

local function saveCfg()
    HUD.cooldownIndex=nil
    local name=common.GetAddonName()
    local stored=userMods.GetGlobalConfigSection(name) or {}
    local current=HUD.assignmentSnapshot(settings)
    local previous
    if tonumber(stored.assignmentSchema)==2 then previous=HUD.persistedAssignments(stored) end
    local changed=not HUD.equalAssignments(current,HUD.savedAssignmentState)
    local writeAssignments=changed or not previous or HUD.assignmentMigrationNeeded
    stored.assignmentSchema=2
    stored.assignmentData=nil
    stored.assignmentBackup=nil
    for k,v in pairs(settings) do
        if HUD.assignmentKeySet[k] then
            if writeAssignments then stored[k]=HUD.encodeAssignmentKeys(v) end
        elseif k~="catalogIconSources" then
            stored[k]=v
        end
    end
    stored.petAllowedClasses=nil
    stored.catalogIconSources=nil
    stored.buffPosition=nil
    stored.showTargetMarkEnemies=nil
    stored.showTargetMarkAllies=nil
    userMods.SetGlobalConfigSection(name, stored)
    if writeAssignments or HUD.legacyAssignmentsPresent then
        local saved=userMods.GetGlobalConfigSection(name) or {}
        local expected=writeAssignments and current or previous
        if tonumber(saved.assignmentSchema)~=2 or not HUD.equalAssignments(HUD.persistedAssignments(saved),expected) then
            error("Не удалось прочитать сохранённые назначения.")
        end
        if writeAssignments then
            HUD.savedAssignmentState=current
            HUD.assignmentMigrationNeeded=false
        end
        if HUD.legacyAssignmentsPresent then
            userMods.SetGlobalConfigSection(name.."_Assignments",nil)
            HUD.legacyAssignmentsPresent=false
        end
    end
    local icons=HUD.encodeAssignmentKeys(settings.catalogIconSources)
    icons.assignmentSchema=2
    local ok,err=pcall(userMods.SetGlobalConfigSection,name.."_IconSources",icons)
    if not ok then HUD.iconSaveError=tostring(err) else HUD.iconSaveError=nil end
    return current
end
-- v2.0 visual layout workbench. Only geometry is stored in a preset;
-- buff lists, alerts, cooldown data, raid order and LibDnD positions are
-- deliberately EXCLUDED, so applying a preset cannot destroy PvP profiles.
do
local LAYOUT_KEYS={
    "frameWidth","rowHeight","rowSpacing","iconSize","buffIconSize","buffIconCount",
    "partyBuffIconGap","partyCooldownIconGap","overviewWidth","overviewRowHeight",
    "overviewRowGap","overviewPageSize","overviewBuffIconSize","overviewBuffIconGap",
    "overviewCooldownIconGap","overviewDiminishingIconSize"
}
local LAYOUT_LIMITS={
    frameWidth={240,720},rowHeight={58,120},rowSpacing={0,60},
    iconSize={12,64},buffIconSize={12,72},buffIconCount={1,10},
    partyBuffIconGap={0,16},partyCooldownIconGap={0,16},
    overviewWidth={220,720},overviewRowHeight={24,80},overviewRowGap={0,25},
    overviewPageSize={3,16},overviewBuffIconSize={12,56},
    overviewBuffIconGap={0,16},overviewCooldownIconGap={0,16},
    overviewDiminishingIconSize={14,40}
}
HUD.layoutNames={custom="СВОЙ",arena="АРЕНА 3х3",raid="РЕЙД 6+6",chd="ЧД"}
local BUILTIN_LAYOUTS={
    arena={frameWidth=308,rowHeight=62,rowSpacing=0,iconSize=21,buffIconSize=21,buffIconCount=4,
        partyBuffIconGap=0,partyCooldownIconGap=0,overviewWidth=316,overviewRowHeight=36,
        overviewRowGap=1,overviewPageSize=6,overviewBuffIconSize=20,overviewBuffIconGap=0,
        overviewCooldownIconGap=0,overviewDiminishingIconSize=22},
    raid={frameWidth=280,rowHeight=58,rowSpacing=0,iconSize=18,buffIconSize=18,buffIconCount=5,
        partyBuffIconGap=0,partyCooldownIconGap=0,overviewWidth=306,overviewRowHeight=33,
        overviewRowGap=0,overviewPageSize=12,overviewBuffIconSize=18,overviewBuffIconGap=0,
        overviewCooldownIconGap=0,overviewDiminishingIconSize=18},
    chd={frameWidth=290,rowHeight=58,rowSpacing=0,iconSize=20,buffIconSize=20,buffIconCount=6,
        partyBuffIconGap=0,partyCooldownIconGap=0,overviewWidth=350,overviewRowHeight=34,
        overviewRowGap=1,overviewPageSize=12,overviewBuffIconSize=20,overviewBuffIconGap=0,
        overviewCooldownIconGap=0,overviewDiminishingIconSize=20}
}
local function captureLayout()
    local result={}
    for _,key in ipairs(LAYOUT_KEYS) do result[key]=settings[key] end
    return result
end
local function applyLayoutValues(values)
    if type(values)~="table" then return false end
    for _,key in ipairs(LAYOUT_KEYS) do
        local limit=LAYOUT_LIMITS[key]
        local n=tonumber(values[key])
        if n and n==n then
            settings[key]=clampNum(math.floor(n),limit[1],limit[2],DEFAULT[key])
        end
    end
    return true
end
function HUD.switchLayout(name)
    if not HUD.layoutNames[name] then return false end
    local previous=settings.layoutSelected
    if previous=="custom" and name~="custom" then
        -- Capture the user's pre-v2.0 visual dimensions before first preset.
        settings.layoutPresets.custom=captureLayout()
    end
    local saved=settings.layoutPresets[name]
    local profile=type(saved)=="table" and saved or BUILTIN_LAYOUTS[name]
    if name=="custom" and not profile then
        profile=settings.layoutPresets.custom or captureLayout()
    end
    applyLayoutValues(profile)
    settings.layoutSelected=name
    return true
end
function HUD.saveLayoutPreset()
    settings.layoutPresets[settings.layoutSelected]=captureLayout()
end
function HUD.resetLayoutPreset()
    local key=settings.layoutSelected
    local builtin=BUILTIN_LAYOUTS[key]
    if not builtin then return false end
    settings.layoutPresets[key]=nil
    applyLayoutValues(builtin)
    return true
end
end -- all preset implementation locals stay scoped and do not exhaust Lua's 200-local limit

-- Only known user options are exported; screen-specific DnD coordinates are excluded.
local SHARE_EFFECT_KEYS={overviewEffectSides=true,targetBuffs=true,targetDebuffs=true,effectCatalog=true,encyclopediaEntries=true,effectAudiences=true,trackedBuffs=true,trackedDebuffs=true,buffSides=true,debuffSides=true,
    buffFlashRules=true,debuffFlashRules=true,enemyTrackedBuffs=true,enemyTrackedDebuffs=true,enemyBuffSides=true,enemyDebuffSides=true,enemyBuffFlashRules=true,enemyDebuffFlashRules=true,viewAllyTrackedBuffs=true,viewAllyTrackedDebuffs=true,mobTrackedBuffs=true,mobTrackedDebuffs=true,viewAllyBuffSides=true,viewAllyDebuffSides=true,mobBuffSides=true,mobDebuffSides=true,viewAllyBuffFlashRules=true,viewAllyDebuffFlashRules=true,mobBuffFlashRules=true,mobDebuffFlashRules=true,alertBuffs=true,enemyAlertBuffs=true,viewAllyAlertBuffs=true,mobAlertBuffs=true,alertControls=true,
    alertDispellable=true,alertColor=true,enemyAlertColor=true,viewAllyAlertColor=true,mobAlertColor=true,
    enemyAlertControls=true,viewAllyAlertControls=true,mobAlertControls=true,
    enemyAlertDispellable=true,viewAllyAlertDispellable=true,mobAlertDispellable=true,flashPeriod=true,enemyFlashPeriod=true,viewAllyFlashPeriod=true,mobFlashPeriod=true,
    overviewBuffIconSize=true,overviewBuffIconGap=true,partyBuffIconGap=true}
local SHARE_COOLDOWN_KEYS={overviewCooldownSide=true,overviewCooldownsSides=true,mobCooldownsSides=true,cooldownsSides=true,overviewCooldownIconSize=true,targetCooldowns=true,targetCooldownEntryMode=true,cooldowns=true,overviewCooldowns=true,viewAllyCooldowns=true,mobCooldowns=true,showCooldowns=true,cooldownPosition=true,cooldownEntryMode=true,enemyCooldownEntryMode=true,viewAllyCooldownEntryMode=true,mobCooldownEntryMode=true,
    overviewCooldownIconGap=true,partyCooldownIconGap=true}
local SHARE_GENERAL_KEYS={targetWidth=true,targetHeight=true,targetGap=true,targetColumns=true,
    targetLimit=true,targetOpacity=true,targetShowClass=true,targetShowSelected=true,targetOnly=true,targetExclude=true,drKinds=true,drShowTimers=true,drBlink=true,overviewModesEnabled=true,showGroup=true,groupCollapsed=true,overviewCollapsed=true,targetersCollapsed=true,raidShow1=true,raidShow2=true,showTargeters=true,targeterMode=true,frameWidth=true,rowHeight=true,rowSpacing=true,
    iconSize=true,buffIconSize=true,buffIconCount=true,partyBuffIconGap=true,partyCooldownIconGap=true,
    overviewBuffIconSize=true,overviewBuffIconGap=true,overviewCooldownIconGap=true,overviewCooldownIconSize=true,showClass=true,showHpPercent=true,
    colorMode=true,hpColor=true,shieldColor=true,frameColor=true,
    showTargetMark=true,targetMarkProfiles=true,showEnemyRoster=true,showTargetSelector=true,rosterMode=true,targetShowBuffs=true,targetShowDebuffs=true,overviewShowPets=true,overviewClickTarget=true,overviewPageSize=true,overviewWidth=true,overviewRowHeight=true,overviewRowGap=true,overviewShowClass=true,overviewShowAspect=true,overviewClassBuffMode=true,overviewClassBuffName=true,overviewShowHpPercent=true,overviewShowArmor=true,overviewArmorBuffName=true,overviewClassIconSize=true,overviewArmorIconSize=true,overviewDiminishingIconSize=true,overviewShowDiminishing=true,overviewColorStyle=true,overviewDarken=true,overviewGradient=true,showPartyArmor=true,partyClassSize=true,partyClassBuffMode=true,partyClassBuffName=true,partyArmorSize=true,partyShieldHeight=true,overviewV199=true,
    targetMarkStyle=true,targetMarkColorMode=true,targetMarkColor=true,
    targetMarkSize=true,targetMarkOffsetX=true,targetMarkOffsetY=true,targetMarkPulse=true}
local SHARE_LIST_KEYS={overviewCooldownsSides=true,mobCooldownsSides=true,cooldownsSides=true,targetBuffs=true,targetDebuffs=true,targetCooldowns=true,effectCatalog=true,encyclopediaEntries=true,effectAudiences=true,trackedBuffs=true,trackedDebuffs=true,alertBuffs=true,enemyAlertBuffs=true,viewAllyAlertBuffs=true,mobAlertBuffs=true,cooldowns=true,overviewCooldowns=true,viewAllyCooldowns=true,mobCooldowns=true,
    buffSides=true,debuffSides=true,buffFlashRules=true,debuffFlashRules=true,enemyTrackedBuffs=true,enemyTrackedDebuffs=true,enemyBuffSides=true,enemyDebuffSides=true,enemyBuffFlashRules=true,enemyDebuffFlashRules=true,viewAllyTrackedBuffs=true,viewAllyTrackedDebuffs=true,mobTrackedBuffs=true,mobTrackedDebuffs=true,viewAllyBuffSides=true,viewAllyDebuffSides=true,mobBuffSides=true,mobDebuffSides=true,viewAllyBuffFlashRules=true,viewAllyDebuffFlashRules=true,mobBuffFlashRules=true,mobDebuffFlashRules=true}
local SHARE_FIELDS={}
for k in pairs(SHARE_EFFECT_KEYS) do SHARE_FIELDS[k]=true end
for k in pairs(SHARE_COOLDOWN_KEYS) do SHARE_FIELDS[k]=true end
for k in pairs(SHARE_GENERAL_KEYS) do SHARE_FIELDS[k]=true end
local function shareAllowed(scope,key)
    return (scope=="all" and SHARE_FIELDS[key]) or
        (scope=="effects" and SHARE_EFFECT_KEYS[key]) or
        (scope=="cooldowns" and SHARE_COOLDOWN_KEYS[key])
end
local function shareLabel(scope)
    return ({all="ВСЁ",effects="БАФЫ / ДЕБАФЫ",cooldowns="ОТКАТЫ"})[scope] or "?"
end
local function copyTree(value)
    if type(value)~="table" then return value end
    local result={}
    for k,v in pairs(value) do result[k]=copyTree(v) end
    return result
end
local function exportSnapshot(scope)
    local result={}
    for key in pairs(SHARE_FIELDS) do
        if shareAllowed(scope,key) then result[key]=copyTree(settings[key]) end
    end
    return result
end
local function validShareValue(key,v)
    local original=DEFAULT[key]
    if type(original)~="table" then
        if type(v)~=type(original) then return false end
        if key=="rosterMode" then return ROSTER_MODE_LABELS[v]~=nil end
        if type(v)=="number" then return v>=0 and v<100000 end
        if key=="partyClassBuffName" or key=="overviewClassBuffName" then return v=="" or HUD.Encyclopedia.PlainName(v)~=nil end
        if type(v)=="string" then return #v<=40 end
        return true
    end
    if type(v)~="table" then return false end
    if key=="effectAudiences" or key=="overviewEffectSides" then
        local known={enemy=true,viewally=true,mob=true,spectator=true}
        for audience,entries in pairs(v) do
            if not known[audience] or type(entries)~="table" then return false end
            local size=0
            for effect,visible in pairs(entries) do
                size=size+1
                if size>600 or type(effect)~="string" or #effect==0 or
                   #effect>240 then return false end
                if key=="overviewEffectSides" then
                    if not HUD.effectPositions[visible] then return false end
                elseif type(visible)~="boolean" then return false end
            end
        end
        return true
    end
    if key=="targetMarkProfiles" then
        for _,kind in ipairs(MARK_CATEGORIES) do
            local profile=v[kind]
            if type(profile)~="table" then return false end
            for _,field in ipairs({"enabled","showFrame","style","colorMode","color","size","offsetX","offsetY","pulse"}) do
                if profile[field]==nil then return false end
            end
        end
    end
    local count=0
    for name,entry in pairs(v) do
        count=count+1
        if count>600 or type(name)~="string" or #name==0 or #name>240 then return false end
        if key=="targetMarkProfiles" then
            if name~="enemy" and name~="ally" and name~="mob" and name~="universal" then return false end
            if type(entry)~="table" then return false end
            for field,value in pairs(entry) do
                if field=="enabled" or field=="showFrame" or field=="pulse" then
                    if type(value)~="boolean" then return false end
                elseif field=="style" then
                    if not MARK_STYLES[value] then return false end
                elseif field=="colorMode" then
                    if value~="custom" and value~="class" then return false end
                elseif field=="color" then
                    if not normalizedHex(value) then return false end
                elseif field=="size" then
                    if type(value)~="number" or value<50 or value>300 then return false end
                elseif field=="offsetX" then
                    if type(value)~="number" or value < -60 or value>60 then return false end
                elseif field=="offsetY" then
                    if type(value)~="number" or value < -30 or value>80 then return false end
                else return false end
            end
        elseif key=="encyclopediaEntries" then
            if type(entry)~="table" then return false end
            if entry.kind~="buff" and entry.kind~="debuff" and
                entry.kind~="spell" and entry.kind~="unknown" then return false end
            if entry.favorite~=nil and type(entry.favorite)~="boolean" then return false end
            for field,value in pairs(entry) do
                if field=="label" or field=="iconName" then
                    if type(value)~="string" or #value>120 then return false end
                elseif field=="addedOrder" then
                    if type(value)~="number" or value<1 or value%1~=0 then return false end
                elseif field~="kind" and field~="favorite" then return false end
            end
        elseif key=="cooldowns" or key:match("Cooldowns$") then
            if not (entry=="auto" or (type(entry)=="number" and entry>0 and entry<100000)) then return false end
        elseif key:match("Sides$") then
            if key:match("CooldownsSides$") or key=="cooldownsSides" then
                if entry~="left" and entry~="right" then return false end
            elseif not HUD.effectPositions[entry] then
                return false
            end
        elseif key:match("FlashRules$") then
            if type(entry)~="table" or type(entry.enabled)~="boolean" or not normalizedHex(entry.color) then return false end
            if entry.frameBlink~=nil and type(entry.frameBlink)~="boolean" then return false end
            for k in pairs(entry) do if k~="enabled" and k~="color" and k~="frameBlink" then return false end end
        elseif type(entry)~="boolean" then
            return false
        end
    end
    return true
end
local function verifyShareData(packet)
    if type(packet)~="table" or type(packet.data)~="table" then return nil,"Не найдены данные" end
    local count=0
    for key,v in pairs(packet.data) do
        if not SHARE_FIELDS[key] or not shareAllowed(packet.scope,key) then
            return nil,"Неизвестное поле: "..tostring(key)
        end
        if not validShareValue(key,v) then return nil,"Недопустимое поле: "..tostring(key) end
        count=count+1
    end
    if count==0 then return nil,"Профиль пуст" end
    return true
end
local function profileCount(data)
    local a,b,c=0,0,0
    for _ in pairs(data.trackedBuffs or {}) do a=a+1 end
    for _ in pairs(data.trackedDebuffs or {}) do b=b+1 end
    for _ in pairs(data.cooldowns or {}) do c=c+1 end
    return "Бафы: "..a.."; дебафы: "..b.."; КД: "..c
end
local function applySharedData(packet,mode)
    if mode=="replace" then
        for key,v in pairs(packet.data) do settings[key]=copyTree(v) end
    else
        -- Merge inserts missing named effects/CDs but preserves local colours and sizes.
        for key,v in pairs(packet.data) do
            if key=="effectAudiences" or key=="overviewEffectSides" then
                if type(settings[key])~="table" then settings[key]={} end
                for audience,effects in pairs(v) do
                    if type(settings[key][audience])~="table" then settings[key][audience]={} end
                    for name,value in pairs(effects) do
                        if settings[key][audience][name]==nil then settings[key][audience][name]=value end
                    end
                end
            elseif SHARE_LIST_KEYS[key] then
                if type(settings[key])~="table" then settings[key]={} end
                for name,rule in pairs(v) do
                    if settings[key][name]==nil then settings[key][name]=copyTree(rule) end
                end
            end
        end
    end
    -- Reconcile legacy per-category effect lists from older APH1 codes.
    mergeLegacyOverviewEffects()
    HUD.Encyclopedia.Ensure(settings)
    HUD.migrateTargetAssignments()
    -- Old APH1 profiles do not contain effectCatalog. Rebuild it from all
    -- four legacy effect tables so imported effects remain editable.
    if type(settings.effectCatalog)~="table" then settings.effectCatalog={} end
    if mode=="replace" and packet.data.effectCatalog==nil and
       (packet.scope=="all" or packet.scope=="effects") then
        settings.effectCatalog={}
    end
    for _,key in ipairs({"trackedBuffs","trackedDebuffs","enemyTrackedBuffs","enemyTrackedDebuffs",
        "viewAllyTrackedBuffs","viewAllyTrackedDebuffs","mobTrackedBuffs","mobTrackedDebuffs"}) do
        for name,on in pairs(settings[key] or {}) do
            if on then settings.effectCatalog[name]=true end
        end
    end
    settings.frameWidth=clampNum(settings.frameWidth,240,720,DEFAULT.frameWidth)
    settings.rowHeight=clampNum(settings.rowHeight,58,120,DEFAULT.rowHeight)
    settings.rowSpacing=clampNum(settings.rowSpacing,0,60,DEFAULT.rowSpacing)
    settings.iconSize=clampNum(settings.iconSize,12,64,DEFAULT.iconSize)
    settings.buffIconSize=clampNum(settings.buffIconSize,12,72,DEFAULT.buffIconSize)
    settings.buffIconCount=clampNum(settings.buffIconCount,1,10,DEFAULT.buffIconCount)
    settings.flashPeriod=normalizeFlashPeriod(settings.flashPeriod)
    for _,key in ipairs({"enemyFlashPeriod","viewAllyFlashPeriod","mobFlashPeriod"}) do
        settings[key]=normalizeFlashPeriod(settings[key])
    end
    for _,key in ipairs({"enemyCooldownEntryMode","viewAllyCooldownEntryMode","mobCooldownEntryMode"}) do
        if settings[key]~="auto" and settings[key]~="manual" then settings[key]="auto" end
    end
    if type(settings.overviewShowPets)~="boolean" then settings.overviewShowPets=true end
    if type(settings.overviewShowDiminishing)~="boolean" then settings.overviewShowDiminishing=true end
    settings.overviewWidth=clampNum(settings.overviewWidth,220,720,318)
    settings.overviewRowHeight=clampNum(settings.overviewRowHeight,24,80,36)
    settings.overviewRowGap=clampNum(settings.overviewRowGap,0,25,1)
    settings.overviewClassIconSize=clampNum(settings.overviewClassIconSize,12,64,20)
    settings.overviewArmorIconSize=clampNum(settings.overviewArmorIconSize,12,64,17)
    settings.overviewDiminishingIconSize=clampNum(settings.overviewDiminishingIconSize,14,40,20)
    settings.overviewBuffIconSize=clampNum(settings.overviewBuffIconSize,12,56,DEFAULT.overviewBuffIconSize)
    settings.overviewBuffIconGap=clampNum(settings.overviewBuffIconGap,0,16,DEFAULT.overviewBuffIconGap)
    settings.overviewCooldownIconGap=clampNum(settings.overviewCooldownIconGap,0,16,DEFAULT.overviewCooldownIconGap)
    settings.overviewCooldownIconSize=clampNum(settings.overviewCooldownIconSize,12,64,DEFAULT.overviewCooldownIconSize)
    settings.overviewDarken=clampNum(settings.overviewDarken,0,100,25)
    settings.overviewGradient=clampNum(settings.overviewGradient,0,100,55)
    settings.overviewColorStyle="serious"
    settings.partyClassSize=math.max(10,math.min(48,math.floor(tonumber(settings.partyClassSize) or 20)))
    settings.partyShieldHeight=math.max(2,math.min(10,math.floor(tonumber(settings.partyShieldHeight) or DEFAULT.partyShieldHeight)))
    settings.partyArmorSize=math.max(10,math.min(48,math.floor(tonumber(settings.partyArmorSize) or 17)))
    if type(settings.showPartyArmor)~="boolean" then settings.showPartyArmor=true end
    if type(settings.raidShow1)~="boolean" then settings.raidShow1=true end
    if type(settings.raidShow2)~="boolean" then settings.raidShow2=true end
    if type(settings.overviewCooldowns)~="table" then settings.overviewCooldowns={} end
    if not ROSTER_MODE_LABELS[settings.rosterMode] then settings.rosterMode="enemy" end
    for _,key in ipairs({"hpColor","shieldColor","frameColor","alertColor"}) do
        settings[key]=normalizedHex(settings[key]) or DEFAULT[key]
    end
    settings.colorMode="class" -- imported APH1 profiles must use the fixed class palette
    if settings.cooldownPosition~="left" and settings.cooldownPosition~="bottom" and settings.cooldownPosition~="right" then
        settings.cooldownPosition=DEFAULT.cooldownPosition
    end
    if settings.cooldownEntryMode~="auto" and settings.cooldownEntryMode~="manual" then settings.cooldownEntryMode="auto" end
    for _,kind in ipairs(MARK_CATEGORIES) do
        local profile=settings.targetMarkProfiles[kind]
        if type(profile)~="table" then
            settings.targetMarkProfiles[kind]={enabled=true,showFrame=(kind=="enemy"),style="classic",colorMode="custom",color="#FFE533",size=100,offsetX=0,offsetY=0,pulse=false}
        end
    end
    if type(settings.targetMarkProfiles.universal)~="table" then
        settings.targetMarkProfiles.universal=copyTree(settings.targetMarkProfiles.enemy)
        settings.targetMarkProfiles.universal.enabled=true
    end
    for _,key in ipairs({"buffSides","debuffSides","enemyBuffSides","enemyDebuffSides"}) do
        if type(settings[key])~="table" then settings[key]={} end
        local tracked=settings[(key=="buffSides" and "trackedBuffs") or (key=="enemyBuffSides" and "enemyTrackedBuffs") or (key=="enemyDebuffSides" and "enemyTrackedDebuffs") or "trackedDebuffs"]
        for name in pairs(settings[key]) do if not tracked[name] then settings[key][name]=nil end end
        for name in pairs(tracked) do if settings[key][name]==nil then settings[key][name]="right" end end
    end
    saveCfg()
end
HUD.shareExportScope="all"
HUD.shareImportMode="merge"
HUD.shareValidated=nil
HUD.shareValidatedText=nil
HUD.shareStatus="Сначала сформируй код или вставь код для импорта."
local function currentShareCode()
    local w=HUD.widgets.shareImportBox
    if not w then return "" end
    local ok, raw=pcall(function() return w:GetText() end)
    if not ok then return "" end
    local valid, ascii=pcall(userMods.FromWString,raw)
    if not valid then return "" end
    return tostring(ascii or ""):gsub("%s","")
end
local function checkSharedCode()
    HUD.shareValidated=nil
    HUD.shareValidatedText=nil
    local code=currentShareCode()
    if code=="" then return nil,"Вставь код APH1" end
    local packet,err=APH_CodeExchange.Decode(code)
    if not packet then return nil,err end
    local ok,reason=verifyShareData(packet)
    if not ok then return nil,reason end
    HUD.shareValidated=packet
    HUD.shareValidatedText=code
    return packet
end

local function safeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, ...)
    if ok then return value end
    return nil
end
local function str(v)
    if v == nil then return "" end
    local ok, txt = pcall(userMods.FromWString, v)
    if ok and txt then return tostring(txt) end
    return tostring(v)
end
local function ws(t)
    if type(t) == "string" then return userMods.ToWString(t) end
    return t
end
local function clean(t)
    t = str(t)
    return (t:gsub("^%s+", ""):gsub("%s+$", ""))
end
local function short(t, limit)
    t=str(t)
    if #t > limit * 2 then return string.sub(t,1,limit * 2).."..." end
    return t
end
-- Keep state only for addon-owned controls. Native inventory cells, movable
-- windows and editable text must always be read from the client.
HUD.widgetState={}
if type(rawget(_G,"setmetatable"))=="function" then
    setmetatable(HUD.widgetState,{__mode="k"})
end
function HUD.widgetCache(w)
    local state=HUD.widgetState[w]
    if not state then
        state={}
        HUD.widgetState[w]=state
    end
    return state
end
function HUD.show(w,on)
    local state=HUD.widgetCache(w)
    on=not not on
    if state.visible~=on then
        w:Show(on)
        state.visible=on
    end
end
function HUD.tint(w,c)
    local state=HUD.widgetCache(w)
    if state.r==c.r and state.g==c.g and state.b==c.b and state.a==c.a then return end
    w:SetBackgroundColor(c)
    state.r,state.g,state.b,state.a=c.r,c.g,c.b,c.a
end
function HUD.texture(w,tex)
    if not tex then return false end
    local state=HUD.widgetCache(w)
    if state.texture==tex then return true end
    if not pcall(w.SetBackgroundTexture,w,tex) then return false end
    state.texture=tex
    return true
end
local function setTxt(w,t)
    if w and w:IsValid() then
        local v=tostring(t or "")
        local state=HUD.widgetCache(w)
        if state.text~=v then
            w:SetVal("value",ws(v))
            state.text=v
        end
    end
end
local function setBtn(w,t)
    if w and w:IsValid() then
        local state=HUD.widgetCache(w)
        if state.label~=t then
            w:SetVal("button_label",ws(t))
            state.label=t
        end
    end
end
function HUD.variant(w,value)
    local state=HUD.widgetCache(w)
    local v=value and 1 or 0
    if state.variant~=v then
        w:SetVariant(v)
        state.variant=v
    end
end
function HUD.toggleLabel(w,caption,enabled)
    HUD.variant(w,enabled)
    setBtn(w,caption..(enabled and ": вкл" or ": выкл"))
end
local function pos(w,x,y,width,height)
    local p = w:GetPlacementPlain()
    if p.alignX==WIDGET_ALIGN_LOW and p.alignY==WIDGET_ALIGN_LOW and
        p.posX==(x or 0) and p.posY==(y or 0) and p.highPosX==(x or 0) and p.highPosY==(y or 0)
        and (not width or width==p.sizeX) and (not height or height==p.sizeY) then return end
    p.alignX = WIDGET_ALIGN_LOW; p.alignY = WIDGET_ALIGN_LOW
    p.posX = x or 0; p.highPosX = x or 0
    p.posY = y or 0; p.highPosY = y or 0
    if width then p.sizeX = width end
    if height then p.sizeY = height end
    w:SetPlacementPlain(p)
end
local function make(parent, tpl, name, x,y,w,h)
    HUD.descriptions=HUD.descriptions or {}
    local desc=HUD.descriptions[tpl]
    if not desc then
        local base=mainForm:GetChildChecked(tpl,true)
        if not base then return nil end
        desc=base:GetWidgetDesc()
        HUD.descriptions[tpl]=desc
    end
    local child=parent:CreateChildByDesc(desc)
    child:SetName(name)
    pos(child,x,y,w,h)
    child:Show(true)
    return child
end
local function panel(parent,name,x,y,w,h,color,template)
    local p=make(parent,template or "PnlSolidNC",name,x,y,w,h)
    if p and color then p:SetBackgroundColor(color) end
    return p
end
-- Invulnerability is a HEALTH state, not a diminishing-return stage or a
-- name-dependent buff. The client exposes it even if no buff is visible.
HUD.INVULN_EDGE={r=.76,g=.93,b=1,a=.95}
HUD.INVULN_GLASS={r=.79,g=.94,b=1,a=.15}
-- The invulnerability layer is purely cosmetic. In some client versions
-- widgets may fail to return placement or become invalid during a click/
-- resize/reload. Such a failure must NEVER break buttons or party updates.
local function cosmeticMove(widget,x,y,w,h)
    if not widget then return end
    pcall(pos,widget,x,y,w,h)
end
local function cosmeticShow(widget,visible)
    if not widget then return end
    pcall(HUD.show,widget,visible==true)
end
function HUD.createInvulnerabilityOutline(parent,prefix,tint)
    local result={}
    for _,side in ipairs({"Top","Bottom","Left","Right"}) do
        local ok,widget=pcall(panel,parent,prefix..side,0,0,2,2,tint or HUD.INVULN_EDGE)
        if ok and widget then
            pcall(function() widget:SetTransparentInput(true) end)
            cosmeticShow(widget,false)
            result[side]=widget
        end
    end
    return result
end
function HUD.layoutInvulnerabilityOutline(parts,x,y,w,h,show)
    if type(parts)~="table" then return end
    x=tonumber(x) or 0; y=tonumber(y) or 0
    w=math.max(0,tonumber(w) or 0); h=math.max(0,tonumber(h) or 0)
    local state=HUD.widgetCache(parts)
    if state.x==x and state.y==y and state.w==w and state.h==h and state.on==show then return end
    state.x,state.y,state.w,state.h,state.on=x,y,w,h,show
    local stroke=2
    cosmeticMove(parts.Top,x,y,w,stroke)
    cosmeticMove(parts.Bottom,x,y+math.max(0,h-stroke),w,stroke)
    cosmeticMove(parts.Left,x,y,stroke,h)
    cosmeticMove(parts.Right,x+math.max(0,w-stroke),y,stroke,h)
    for _,edge in pairs(parts) do cosmeticShow(edge,show) end
end
function HUD.setInvulnerabilityGlass(glass,w,h,show)
    if not glass then return end
    local state=HUD.widgetCache(glass)
    if state.w~=w or state.h~=h then
        cosmeticMove(glass,0,0,math.max(0,tonumber(w) or 0),math.max(0,tonumber(h) or 0))
        state.w,state.h=w,h
    end
    cosmeticShow(glass,show)
end
local function label(parent,name,text,x,y,w,h)
    local t=make(parent,"TM_TxtL",name,x,y,w,h or 20)
    setTxt(t,text)
    return t
end
local function button(parent,name,text,x,y,w,h)
    local style="BtnBrown"
    if name:match("^hud_SideNav_") then style="HoshiNav"
    elseif name:find("Delete",1,true) or name:find("Remove",1,true) or name=="hud_EncyForget" or name:match("^hud_SBDel%d+$") then
        style="BtnBlood"
    end
    local b=make(parent,style,name,x,y,w,h)
    if name=="hud_BuildApply" or name=="hud_StatApply" or name=="hud_SoundSave"
        or name=="hud_EncySave" or name=="hud_NoticeSave" or name=="hud_SaveAssignments" then b:SetVariant(1) end
    setBtn(b,text)
    return b
end
local function numberShort(n)
    if type(n)~="number" then return "?" end
    if n >= 1000000 then return string.format("%.1fM",n/1000000) end
    if n >= 1000 then return string.format("%.0fk",n/1000) end
    return tostring(math.floor(n))
end

local function roster()
    local out={}
    local r = safeCall(raid.IsExist)
    local g = safeCall(group.IsExist)
    HUD.isRaid=r==true
    if r then
        local groups = safeCall(raid.GetMembers) or {}
        for groupIndex=1,2 do
            local members=groups[groupIndex] or {}
            for slot=1,6 do
                local m=members[slot]
                if m and m.name then
                    -- Keep the raid subgroup even if one side has <6 players.
                    local copy={id=m.id,name=m.name,className=m.className,raidGroupIndex=groupIndex}
                    out[#out+1]=copy
                end
            end
        end
    elseif g then
        local members = safeCall(group.GetMembers) or {}
        for _,m in ipairs(members) do
            if m and m.name then table.insert(out,m) end
        end
    end
    if #out==0 then
        local id=safeCall(avatar.GetId)
        if id then
            table.insert(out,{ id=id, name=safeCall(object.GetName,id) or "Вы",
                className=safeCall(avatar.GetClass) or "UNKNOWN" })
        end
    end
    return out
end
-- The game supplies the subgroup and row order. Drag overrides are local
-- to the current raid session so old slots cannot move a new roster.
local function arrangeRaidMembers(members)
    if HUD.isRaid~=true then
        HUD.raidSessionOrder=nil
        return members
    end
    local slots,unassigned={},{}
    local order=HUD.raidSessionOrder or {}
    for _,m in ipairs(members) do
        local slot=tonumber(order[m.name])
        if slot and slot==math.floor(slot) and slot>=1 and slot<=12 and not slots[slot] then
            slots[slot]=m
        else
            unassigned[#unassigned+1]=m
        end
    end
    local function firstFree(low,high)
        for slot=low,high do if slots[slot]==nil then return slot end end
    end
    for _,m in ipairs(unassigned) do
        local start=m.raidGroupIndex==2 and 7 or 1
        local slot=firstFree(start,start+5) or firstFree(1,12)
        if slot then slots[slot]=m end
    end
    local result={}
    for slot=1,12 do
        local m=slots[slot]
        if m then
            m.hudSlot=slot
            m.raidDisplayGroup=(slot>6 and 2 or 1)
            result[#result+1]=m
        end
    end
    return result
end
-- Raid events may arrive before the character's unit is loaded, or after it left.
-- A protected unit.* call on a non-unit still increments the client's error counter.
function HUD.loadedUnit(id)
    return id and safeCall(object.IsExist,id) and safeCall(object.IsUnit,id)
end
-- One subscription per unit/event even when the same player is shown in
-- several modules. Hiding a page must not unsubscribe the raid or notices.
HUD.buffEvents={"EVENT_OBJECT_BUFF_REMOVED","EVENT_OBJECT_BUFF_CHANGED"}
HUD.addedEvents={"EVENT_OBJECT_BUFF_ADDED"}
HUD.healthEvents={"EVENT_OBJECT_HEALTH_CHANGED"}
HUD.healthSubscribed={}
HUD.addedSubscribed={}
-- A frame, or a full fallback tick, needs at most one world-list read.
function HUD.visibleUnits()
    if HUD.worldList then return HUD.worldList end
    local units=safeCall(avatar.GetUnitList) or {}
    if HUD.inWorldBatch then HUD.worldList=units end
    return units
end
function HUD.syncPersonalEvents()
    if not common.EnablePersonalEvent or not common.DisablePersonalEvent then return end
    local health,buffs={},{}
    if settings.showGroup and not settings.groupCollapsed then
        for id in pairs(HUD.byId) do health[id]=true end
    end
    for id in pairs(HUD.overviewById or {}) do health[id]=true end
    for id in pairs(health) do buffs[id]=true end
    for id in pairs(HUD.noticeUnits or {}) do buffs[id]=true end
    for id in pairs(HUD.screenUnits or {}) do buffs[id]=true end
    local function sync(active,wanted,events)
        for id in pairs(active) do
            if not wanted[id] then
                for _,event in ipairs(events) do safeCall(common.DisablePersonalEvent,event,id) end
                active[id]=nil
            end
        end
        for id in pairs(wanted) do
            if not active[id] then
                for _,event in ipairs(events) do safeCall(common.EnablePersonalEvent,event,id) end
                active[id]=true
            end
        end
    end
    sync(HUD.healthSubscribed,health,HUD.healthEvents)
    sync(HUD.personalSubscribed,buffs,HUD.buffEvents)
    -- A sound rule needs only the application event, even with both rosters off.
    if HUD.soundParty then
        for id in pairs(HUD.byId) do buffs[id]=true end
    end
    for id in pairs(HUD.soundUnits or {}) do buffs[id]=true end
    sync(HUD.addedSubscribed,buffs,HUD.addedEvents)
end

local function syncRoster()
    local fresh = roster()
    local new, known={},{ }
    for i=1,math.min(#fresh,HUD.MAX_MEMBERS) do
        local m=fresh[i]
        if m and (m.id or HUD.isRaid) then
            local name=clean(m.name)
            local liveId=HUD.loadedUnit(m.id) and m.id or nil
            local classInfo=liveId and safeCall(unit.GetClass,liveId)
            local cls = str((classInfo and classInfo.className) or m.className or "UNKNOWN")
            local member={id=liveId,name=name,className=cls,raidGroupIndex=m.raidGroupIndex or 1}
            new[#new+1]=member
            if liveId then known[liveId]=member end
        end
    end
    HUD.roster=arrangeRaidMembers(new); HUD.byId=known
    HUD.syncPersonalEvents()
end
-- Store database resource IDs in the shared client config. Instance buff IDs
-- and live texture handles are only valid for the current session.
HUD.observedIconSources={}
HUD.restoredCatalogIcons={}
function HUD.rememberIconSource(name,kind,id)
    if not id or not name or not settings.encyclopediaEntries[name] then return end
    local seen=HUD.observedIconSources[name]
    if not seen then seen={}; HUD.observedIconSources[name]=seen end
    if seen[kind] then return end
    seen[kind]=id
    local sources=settings.catalogIconSources[name] or {}
    settings.catalogIconSources[name]=sources
    if sources[kind]~=id then
        sources[kind]=id
        HUD.catalogSavePending=true
    end
    HUD.restoredCatalogIcons[name]=nil
end
function HUD.screenPlainName(value)
    local raw=clean(value)
    if safeCall(common.IsValuedText,value) then
        local ok,visible=pcall(function() return value:ToWString() end)
        if ok and visible then raw=clean(visible) end
    elseif raw:find("<",1,true) then
        local ok,visible=pcall(function() return common.CreateValuedText({format=ws(raw)}):ToWString() end)
        if ok and visible and clean(visible)~="" then raw=clean(visible)
        else raw=raw:gsub("<[^>]+>","") end
    end
    return HUD.Encyclopedia.PlainName(raw)
end
-- A snapshot is shared between raid, overview and screen rules within
-- a single update. Refresh once a second even on clients missing events.
HUD.buffSnapshots={}
HUD.buffVisited={}
-- Buff events invalidate only the affected unit. The second timer supplies a
-- full fallback refresh. Keep absolute time so a reused snapshot never adds time.
function HUD.buffTime(effect)
    if effect then
        if effect.expires then return math.max(0,effect.expires-HUD.clockMs) end
        return effect.remainingMs
    end
end
local function getEffects(id,precise)
    if not id or not safeCall(object.IsExist,id) then return {} end
    local snapshot=HUD.fastTimerRunning and HUD.buffSnapshots[id]
    precise=precise==true
    if snapshot and snapshot[precise] then return snapshot[precise] end
    local found={}
    HUD.buffVisited[id]=HUD.tick
    local order=HUD.buffOrder[id] or {}
    HUD.buffOrder[id]=order
    local cache=HUD.buffTimerCache[id] or {}
    HUD.buffTimerCache[id]=cache
    local seen, seenIds={},{}
    local function push(buffId,b)
        if not (b and b.name) then return end
        local name=precise and HUD.screenPlainName(b.name) or HUD.Encyclopedia and HUD.Encyclopedia.PlainName(clean(b.name)) or clean(b.name)
        if not name or name=="" then return end
        if not order[name] then
            HUD.buffSequence=HUD.buffSequence+1
            order[name]=HUD.buffSequence
        end
        seen[name]=true
        if b.texture then
            HUD.effectTextureCache[name]=b.texture
            HUD.rememberIconSource(name,"buff",b.buffId or b.resourceId)
        end
        if buffId then seenIds[buffId]=true end
        -- Universe uses remainingMs/durationMs plus GetBuffDynamicInfo for live remaining time.
        -- Bulk GetBuffsInfo already includes live time and stacks on modern clients.
        local rawMs=tonumber(b.remainingMs)
        local durationMs=tonumber(b.durationMs)
        local dynamic
        if not rawMs and durationMs~=0 and buffId then
            dynamic=safeCall(object.GetBuffDynamicInfo,buffId)
            if dynamic then
                rawMs=tonumber(dynamic.remainingMs)
                durationMs=tonumber(dynamic.durationMs) or durationMs
            end
        end
        local remainingMs
        if rawMs and rawMs>0 and (not durationMs or durationMs>0) then
            local previous=cache[buffId]
            local delta=previous and math.max(0,HUD.clockMs-(previous.atMs or 0)) or 0
            if previous and math.abs(rawMs-previous.rawMs)<=25 then
                -- Some clients return an unchanged snapshot; interpolate its expiry
                -- using the 100ms UI clock instead of waiting for the next second.
                remainingMs=math.max(0,previous.remainingMs-delta)
            else
                remainingMs=rawMs
            end
            cache[buffId]={rawMs=rawMs,remainingMs=remainingMs,atMs=HUD.clockMs}
        else
            -- Permanent effects can have both time fields set to zero.
            if durationMs~=0 and rawMs then remainingMs=math.max(0,rawMs) end
            cache[buffId]=nil
        end
        found[name]={name=name,positive=b.isPositive,texture=b.texture,
            stacks=(dynamic and dynamic.stackCount) or b.stackCount or 1,buffId=buffId,producer=b.producer,
            groups=type(b.groups)=="table" and b.groups or {},
            remainingMs=remainingMs,expires=remainingMs and HUD.clockMs+remainingMs,durationMs=durationMs,order=order[name]}
    end
    local infos=snapshot and snapshot.infos or safeCall(object.GetBuffsInfo,id,true,true)
    if type(infos)=="table" then
        for buffId,b in pairs(infos) do push(buffId,b) end
    else
        for _,buffId in pairs(safeCall(object.GetBuffs,id) or {}) do
            push(buffId,safeCall(object.GetBuffInfo,buffId))
        end
    end
    -- Exact screen names may differ from the display names used by the raid.
    -- Keep both indices and reuse the same client read for both parsing modes.
    local other=snapshot and snapshot[not precise]
    for name in pairs(order) do
        if not seen[name] and not (other and other[name]) then order[name]=nil end
    end
    for buffId in pairs(cache) do if not seenIds[buffId] then cache[buffId]=nil end end
    if HUD.fastTimerRunning then
        snapshot=snapshot or {}
        snapshot[precise]=found
        snapshot.infos=not other and settings.screenEnabled and settings.screenPreciseNames and infos or nil
        HUD.buffSnapshots[id]=snapshot
    end
    return found
end
local function findArmorEffect(effects)
    if type(effects)~="table" then return nil end
    -- Multiple exact buff names may be separated by semicolons.
    for token in (tostring(settings.overviewArmorBuffName or "")..";"):gmatch("([^;]+);") do
        local name=token:match("^%s*(.-)%s*$")
        if name~="" and effects[name] then return effects[name] end
    end
    return nil
end
-- Universe checks these specific buff groups for dispellable effects and controls.
local function hasAlertEffect(effects,scope)
    local key=({enemy="enemyAlertBuffs",viewally="viewAllyAlertBuffs",mob="mobAlertBuffs"})[scope] or "alertBuffs"
    for name,b in pairs(effects or {}) do
        if settings[key][name] then return true end
        local g=b.groups or {}
        if not b.positive then
            if settings[liveAlertOption(scope,"Controls")] and (g.controls or g.stuns or g.Disarms or
                g.fears or g.sleep or g.sleeps) then return true end
            if settings[liveAlertOption(scope,"Dispellable")] and (g.magics or g.stackablemagics) then
                return true
            end
        end
    end
    return false
end
-- Buff/debuff timer: keep the original whole seconds/minutes display.
-- During the *last* second show tenths: 1s -> 0.9 -> 0.8 -> ... 0.1.
-- The clock ticks every 100 ms; this is not true millisecond accuracy.
local function formatEffectTime(ms,iconSize)
    ms=tonumber(ms)
    if not ms or ms<=0 then return nil end
    if ms<1000 then
        local tenths=math.max(1,math.floor(ms/100))
        return string.format("0.%d",tenths)
    end
    local seconds=math.ceil(ms/1000)
    if seconds>=3600 then return tostring(math.ceil(seconds/3600)).."ч" end
    if seconds>=60 then return tostring(math.ceil(seconds/60)).."м" end
    return tostring(seconds).."с"
end
-- v1.9.9: the dropdown belongs to the INDEPENDENT visible-unit roster,
-- never to the selected target bar. No target selection occurs here.
renderTargetModeSelector=function()
    local frame=HUD.enemyRosterFrame
    local popup=HUD.targetModeMenu
    if not frame then return end
    local visible=(settings.showEnemyRoster==true)
    if not visible then
        if popup then HUD.show(popup,false) end
        return
    end
    local mode=settings.rosterMode or "enemy"
    if HUD.overviewModeButton then
        HUD.variant(HUD.overviewModeButton,HUD.targetModeMenuOpen)
    end
    if popup then
        if not HUD.targetModeMenuOpen then HUD.show(popup,false);return end
        local half=math.floor((settings.overviewWidth-24)/2)
        pos(HUD.targetBuffFilter,4,137,half,31)
        pos(HUD.targetDebuffFilter,8+half,137,half,31)
        HUD.variant(HUD.targetBuffFilter,settings.targetShowBuffs~=false)
        setBtn(HUD.targetBuffFilter,"Бафы")
        HUD.variant(HUD.targetDebuffFilter,settings.targetShowDebuffs~=false)
        setBtn(HUD.targetDebuffFilter,"Дебафы")
        local ok,rect=pcall(function() return frame:GetPlacementPlain() end)
        if ok and rect then
            local x=tonumber(rect.posX) or 0
            local y=tonumber(rect.posY) or 0
            pos(popup,x+4,y+28,settings.overviewWidth-14,174)
        end
        HUD.show(popup,HUD.targetModeMenuOpen==true)
        for _,kind in ipairs(ROSTER_MODES) do
            local btn=HUD.targetModeButtons and HUD.targetModeButtons[kind]
            if btn then
                HUD.variant(btn,mode==kind)
                setBtn(btn,ROSTER_MODE_LABELS[kind])
                pos(btn,4,3+(({enemy=1,ally=2,mob=3,spectator=4})[kind]-1)*33,settings.overviewWidth-22,31)
                HUD.show(btn,true)
            end
        end
    end
end

-- v1.9.10: The redundant selected-target panel has been removed entirely.
-- Do not draw a separate frame for the currently selected target. The 3D world
-- marker still follows avatar.GetTarget(), and the visible-unit OVERVIEW
-- remains a separate, category-filtered list with no automatic target change.

-- v1.9.48: Four DR icons float LEFT OF THE ENTIRE overview frame,
-- not inside its HP bars. Both the overview and these icons are children of
-- mainForm. Reposition when the overview moves by LibDnD (also on fast ticks).
-- Only a stage > 0 is active; absent, unknown and stage 0 never reserve space.
local DR_ICON_GAP=3
HUD.DR_TOP_GAP=2
HUD.DR_TIMER_HEIGHT=12
function HUD.overviewRowStep()
    local height=settings.overviewRowHeight
    if settings.overviewShowDiminishing and settings.rosterMode~="mob" then
        height=height+HUD.DR_TOP_GAP+settings.overviewDiminishingIconSize+1+HUD.DR_TIMER_HEIGHT
    end
    return math.max(height,settings.overviewCooldownIconSize)+settings.overviewRowGap
end
local function hideOverviewDR()
    for _,row in ipairs(HUD.enemyRosterRows or {}) do
        for _,slot in ipairs(row.diminishing or {}) do
            slot.drActive=false
            HUD.show(slot.icon,false)
            HUD.show(slot.txt,false)
            HUD.show(slot.time,false)
        end
    end
end
local function positionOverviewDR()
    local frame=HUD.enemyRosterFrame
    if not frame or settings.showEnemyRoster~=true or settings.overviewCollapsed==true
        or settings.overviewShowDiminishing~=true or settings.rosterMode=="mob" then
        hideOverviewDR()
        return
    end
    local placement=frame:GetPlacementPlain()
    local fx=tonumber(placement.posX) or 0
    local fy=tonumber(placement.posY) or 0
    local iconSize=settings.overviewDiminishingIconSize or 20
    local rowH=settings.overviewRowHeight
    local step=HUD.overviewRowStep()
    -- Reserve enough horizontal room for two-digit timers even at 14px.
    -- Do not paint a background behind the countdown.
    local cellW=math.max(26,iconSize)
    local stageH=math.max(9,math.min(11,math.floor(iconSize*.50)))
    for i,row in ipairs(HUD.enemyRosterRows or {}) do
        local active={}
        if row.drVisible then
            for _,slot in ipairs(row.diminishing or {}) do
                if slot.drActive then active[#active+1]=slot end
            end
        end
        local count=#active
        local stripWidth=count*cellW+math.max(0,count-1)*DR_ICON_GAP
        local left=fx+math.max(4,math.floor((settings.overviewWidth-stripWidth)/2))
        local y=fy+30+(i-1)*step+rowH+HUD.DR_TOP_GAP
        for k,slot in ipairs(active) do
            local cellX=left+(k-1)*(cellW+DR_ICON_GAP)
            local x=cellX+math.floor((cellW-iconSize)/2)
            pos(slot.icon,x,y,iconSize,iconSize)
            pos(slot.time,cellX,y+iconSize+1,cellW,HUD.DR_TIMER_HEIGHT)
            pos(slot.txt,x,y+iconSize-stageH,iconSize,stageH)
            local blinkVisible=not settings.drBlink or slot.drLevel~=3 or diminishingBlinkVisible(HUD.clockMs)
            HUD.show(slot.icon,blinkVisible)
            HUD.show(slot.txt,blinkVisible)
            HUD.show(slot.time,settings.drShowTimers and slot.lastTimeText~="")
        end
    end
end

-- v1.9.9: Overview is based on the entire list of visible units, never on
-- avatar.GetTarget(). Changing filters cannot replace or select the target.
HUD.targetAspects={
    {name="Аспект Нападения",alternate="Аспект нападения",label="АН"},
    {name="Аспект Защиты",alternate="Аспект защиты",label="АЗ"},
    {name="Аспект Исцеления",alternate="Аспект исцеления",label="АИ"},
    {name="Аспект Поддержки",alternate="Аспект поддержки",label="АП"},
    {name="Аспект Подавления",alternate="Аспект подавления",label="АПд"},
}
function HUD.targetAspect(effects)
    for _,aspect in ipairs(HUD.targetAspects) do
        local effect=effects[aspect.name] or effects[aspect.alternate]
        if effect and effect.positive then
            return aspect,effect.texture
        end
    end
end
function HUD.layoutOverviewHeader(width)
    pos(HUD.enemyRosterHeader,3,2,width-6,26)
    pos(HUD.enemyRosterTitle,7,3,math.max(40,width-136),21)
    pos(HUD.overviewModeButton,width-121,1,24,24)
    pos(HUD.overviewLock,width-93,1,24,24)
    pos(HUD.overviewSettings,width-65,1,24,24)
    pos(HUD.overviewCollapse,width-37,1,24,24)
end
-- Health notifications only change a few bars. Never rescan the world here.
function HUD.paintOverviewVitals(row,e,mode,rowH,classIndent,barW)
    local info=e.id and safeCall(object.GetHealthInfo,e.id)
    -- Avoid inventing immunity in Preview. Only the live health flag
    -- can turn the glass frame on. Mobs keep their normal red bar.
    row.invulnerable=not e.preview and mode~="mob" and
        type(info)=="table" and info.isInvulnerable==true
    HUD.layoutInvulnerabilityOutline(row.invulnerabilityOutline,
        classIndent,0,barW,rowH,row.invulnerable)
    local hp=e.preview and e.hp or (type(info)=="table" and tonumber(info.valuePercents))
    local shield=e.preview and e.shield or (type(info)=="table" and tonumber(info.additionalPercents))
    local knownHp=type(hp)=="number"
    hp=knownHp and math.max(0,math.min(100,hp)) or 0
    shield=type(shield)=="number" and math.max(0,math.min(100,shield)) or 0
    -- A shield uses only the thin top strip. Without shield the
    -- coloured HP bar occupies the full height, edge to edge.
    local hpOffset=(shield>0) and 5 or 0
    local hpHeight=rowH-hpOffset
    pos(row.hpBg,classIndent,hpOffset,barW,hpHeight)
    HUD.setInvulnerabilityGlass(row.invulnerabilityGlass,barW,hpHeight,row.invulnerable)
    pos(row.name,classIndent+6,hpOffset,math.max(30,barW-65),math.min(28,hpHeight))
    pos(row.hpText,classIndent+barW-62,hpOffset,58,math.min(26,hpHeight))
    setTxt(row.name,e.name~="" and e.name or "Цель")
    setTxt(row.hpText,knownHp and (tostring(math.floor(hp+.5)).."%") or "—")
    HUD.show(row.hpText,settings.overviewShowHpPercent==true)
    local fillW=math.floor(barW*hp/100)
    pos(row.hpFill,0,0,fillW,hpHeight)
    -- The texture's alpha varies continuously across all 64 rows.
    -- It is stretched to the actual HP height and clipped to fillW.
    pos(row.hpGradient,0,0,fillW,hpHeight)
    pos(row.shieldFill,0,0,math.floor(barW*shield/100),5)
    HUD.show(row.shieldBg,shield>0)
    HUD.show(row.shieldText,false)
end

function HUD.ensureOverviewSlots(row,i,buffs,cooldowns,withDR)
    for k=#row.effects+1,buffs do
        local slot={}
        slot.icon=make(row.bg,"TM_Icon","hud_OverviewBuff"..i.."_"..k,198,9,22,22)
        slot.icon:SetBackgroundColor({r=1,g=1,b=1,a=1})
        slot.flash=panel(row.bg,"hud_OverviewBuffFlash"..i.."_"..k,198,9,22,22,COLORS.hidden)
        slot.flash:SetPriority(2)
        slot.flash:SetTransparentInput(true)
        slot.timer=make(row.bg,"TM_DRTime","hud_OverviewBuffTime"..i.."_"..k,198,25,22,14)
        slot.stack=make(row.bg,"TM_DRText","hud_OverviewBuffStack"..i.."_"..k,198,9,22,12)
        slot.icon:SetTransparentInput(true)
        slot.timer:SetTransparentInput(true)
        slot.stack:SetTransparentInput(true)
        HUD.show(slot.icon,false);HUD.show(slot.flash,false)
        HUD.show(slot.timer,false);HUD.show(slot.stack,false)
        row.effects[k]=slot
    end
    for k=#row.cds+1,cooldowns do
        local ico=make(row.bg,"TM_Icon","hud_OverviewCDIcon"..i.."_"..k,0,0,20,20)
        local txt=make(row.bg,"TM_TxtC","hud_OverviewCDTime"..i.."_"..k,0,0,20,20)
        ico:SetTransparentInput(true);txt:SetTransparentInput(true)
        HUD.show(ico,false);HUD.show(txt,false)
        row.cds[k]={icon=ico,txt=txt}
    end
    if withDR and #row.diminishing==0 then
        for k,kind in ipairs(DR_TYPES) do
            -- Siblings of the overview window, positioned by layoutMiniBars.
            local template="APHDR"..kind
            local ico=make(mainForm,template,"hud_OverviewDR"..kind..i,0,0,14,14)
            local txt=make(mainForm,"TM_DRText","hud_OverviewDRValue"..kind..i,0,0,16,10)
            local time=make(mainForm,"TM_DRTime","hud_OverviewDRTime"..kind..i,0,0,16,10)
            ico:SetTransparentInput(true);txt:SetTransparentInput(true);time:SetTransparentInput(true)
            HUD.show(ico,false);HUD.show(txt,false);HUD.show(time,false)
            row.diminishing[k]={icon=ico,txt=txt,time=time,expiresAtMs=nil,lastTimeText="",drActive=false}
        end
    end
end
function HUD.paintOverviewRow(row,i,e,mode,audience,W,rowH,step,selectedTarget)
    local visible=e~=nil
    if not visible and row.drVisible==false then return end
    row.drVisible=visible
    row.entry=nil
    local contentW=W-9
    -- Mob frames are intentionally icon-free. Keep only name/HP/shield.
    local aspectOn=settings.overviewShowAspect==true and mode~="mob"
    local classOn=not aspectOn and settings.overviewShowClass~=false and mode~="mob"
    local identityOn=classOn or aspectOn
    local armorOn=settings.overviewShowArmor and mode~="mob"
    local classIconSize=math.min(rowH,settings.overviewClassIconSize or 20)
    local armorIconSize=math.min(rowH,settings.overviewArmorIconSize or 17)
    local railWidth=math.max(identityOn and classIconSize or 0,armorOn and armorIconSize or 0)
    local beside=identityOn and armorOn and classIconSize+armorIconSize+1>rowH
    if beside then railWidth=classIconSize+armorIconSize+2 end
    local classIndent=(identityOn or armorOn) and math.max(30,railWidth+6) or 4
    local barW=math.max(28,contentW-classIndent)
    pos(row.bg,4,30+(i-1)*step,contentW,rowH)
    -- Keep armor and class readable even in compact rows.
    local railX=math.floor((classIndent-classIconSize)/2)
    local armorX=math.floor((classIndent-armorIconSize)/2)
    local classY=math.max(0,rowH-classIconSize)
    local armorY=0
    if beside then
        railX,armorX=4+armorIconSize,2
        classY,armorY=math.floor((rowH-classIconSize)/2),math.floor((rowH-armorIconSize)/2)
    end
    pos(row.class,railX,classY,classIconSize,classIconSize)
    pos(row.aspectLabel,0,math.max(0,rowH-16),classIndent,16)
    pos(row.armorFallback,armorX,armorY,armorIconSize,armorIconSize)
    pos(row.armorIcon,armorX,armorY,armorIconSize,armorIconSize)
    pos(row.shieldBg,classIndent,0,barW,5)
    pos(row.click,0,0,contentW,rowH)
    local outline=row.targetOutline
    if outline then
        local highlight=visible and e.id~=nil and e.id==selectedTarget
        row.selected=highlight
        pos(outline.Top,0,0,contentW,2)
        pos(outline.Bottom,0,math.max(0,rowH-2),contentW,2)
        pos(outline.Left,0,0,2,rowH)
        pos(outline.Right,math.max(0,contentW-2),0,2,rowH)
        for _,edge in pairs(outline) do HUD.show(edge,highlight) end
    end
    if not visible then
        row.frameFlashColor=nil
        row.invulnerable=false
        HUD.layoutInvulnerabilityOutline(row.invulnerabilityOutline,0,0,0,0,false)
        if row.invulnerabilityGlass then cosmeticShow(row.invulnerabilityGlass,false) end
        HUD.show(row.armorIcon,false)
        HUD.show(row.armorFallback,false)
        for _,slot in ipairs(row.cds or {}) do HUD.show(slot.icon,false);HUD.show(slot.txt,false) end
        for _,slot in ipairs(row.diminishing or {}) do
            slot.drActive=false;slot.drLevel=nil;slot.expiresAtMs=nil;slot.lastTimeText=""
            HUD.show(slot.icon,false);HUD.show(slot.txt,false);HUD.show(slot.time,false)
        end
    end
    HUD.show(row.bg,visible)
    HUD.show(row.click,visible and settings.overviewClickTarget==true)
    if visible then
        HUD.enemyRosterIDs[i]=e.id
        row.entry=e
        row.indent=classIndent
        row.hpWidth=barW
        row.overviewIndex=i
        if e.id then HUD.overviewById[e.id]=row end
        HUD.paintOverviewVitals(row,e,mode,rowH,classIndent,barW)
        row.flashScope=overviewProfile(mode)
        local cls=tostring(e.className or "UNKNOWN"):upper()
        row.baseColor={r=0,g=0,b=0,a=0}
        -- All NPC mobs get the same muted-red HP, regardless of class.
        row.baseHpColor=e.isPet and color(CLASS_HEX.PET) or (mode=="mob" and color("#D8424B") or overviewForeground(cls))
        local gradientTint=overviewGradientTint(settings.overviewGradient)
        row.frameFlashColor=nil
        HUD.tint(row.bg,row.baseColor)
        -- Only the empty HP region is darkened; the filled HP uses the
        -- BuffAnnounce-like class colour and a separate gradient control.
        HUD.tint(row.hpBg,overviewEmptyHpColor(settings.overviewDarken))
        HUD.tint(row.hpFill,row.baseHpColor)
        HUD.tint(row.hpGradient,gradientTint)
        local buffList={}
        local observedEffects=nil
        local armorBuff=nil
        local armorActive=false
        if e.preview then
            -- Sample active armor on alternating preview units.
            armorActive=(i%2==1)
        end
        if e.preview then
            -- Preview displays the configured effect scope as well, so the
            -- full-frame flash setting can be tested before entering PvP.
            local previewScope=overviewProfile(mode)
            local previewNames={}
            for _,definition in ipairs({{"Buffs","buff"},{"Debuffs","debuff"}}) do
                for name,enabled in pairs(settings[scopedEffectKey(definition[1],previewScope)] or {}) do
                    if enabled and HUD.Encyclopedia.EffectBinding(settings,name,
                        audience,definition[2])
                        and not previewNames[name] then
                        previewNames[name]=true
                        buffList[#buffList+1]={name=name,kind=definition[2]}
                    end
                end
            end
            table.sort(buffList,function(a,b) return a.name<b.name end)
        end
        if e.id then
            local good,effects=pcall(getEffects,e.id)
            if good and type(effects)=="table" then
                observedEffects=effects
                local scope=overviewProfile(mode)
                -- Separate from normal buff filtering: an armor indicator
                -- must work even when the buff is not on the tracked list.
                armorBuff=findArmorEffect(effects)
                armorActive=(armorBuff~=nil)
                for name,b in pairs(effects) do
                    local positive=(b.positive==true)
                    local page=positive and "Buffs" or "Debuffs"
                    local listKey=scopedEffectKey(page,scope)
                    if settings[listKey][name] and HUD.Encyclopedia.EffectBinding(settings,name,
                        audience,positive and "buff" or "debuff") then
                        buffList[#buffList+1]={name=name,kind=positive and "buff" or "debuff",texture=b.texture,
                            order=b.order,remainingMs=HUD.buffTime(b),stacks=b.stacks or b.stackCount or 1}
                    end
                end
                table.sort(buffList,function(a,b) return (a.order or 0)<(b.order or 0) end)
            end
        end
        local aspect,texture
        if aspectOn then
            if e.preview then
                aspect=HUD.targetAspects[i]
            elseif observedEffects then
                aspect,texture=HUD.targetAspect(observedEffects)
            end
        elseif classOn then
            texture=classTextures[cls] or classTextures.UNKNOWN
            if settings.overviewClassBuffMode and observedEffects then
                local buff=observedEffects[settings.overviewClassBuffName]
                if buff and buff.positive then
                    texture=buff.texture or HUD.effectTextureCache[buff.name] or texture
                end
            end
        end
        local iconLoaded=HUD.texture(row.class,texture)
        HUD.show(row.class,iconLoaded==true)
        HUD.show(row.aspectLabel,aspect~=nil and iconLoaded~=true)
        if aspect and iconLoaded~=true then setTxt(row.aspectLabel,aspect.label) end
        -- The reserved armor slot is visible independently of class
        -- and independent of effect visibility settings.
        if settings.overviewShowArmor and mode~="mob" then
            local armorTexture=armorBuff and (armorBuff.texture or HUD.effectTextureCache[armorBuff.name])
            local loaded=HUD.texture(row.armorIcon,armorTexture)
            HUD.show(row.armorIcon,loaded==true)
            HUD.show(row.armorFallback,loaded~=true)
            HUD.tint(row.armorFallback,armorActive
                and {r=1,g=1,b=1,a=1} or {r=.50,g=.53,b=.58,a=.30})
        else
            HUD.show(row.armorIcon,false)
            HUD.show(row.armorFallback,false)
        end
        for idx=#buffList,1,-1 do
            local positive=buffList[idx].kind=="buff"
            if (positive and settings.targetShowBuffs==false) or
                (not positive and settings.targetShowDebuffs==false) then
                table.remove(buffList,idx)
            end
        end
        if observedEffects then
            local scope=overviewProfile(mode)
            if hasAlertEffect(observedEffects,scope) then
                row.frameFlashColor=settings[liveAlertOption(scope,"Color")]
            end
        end
        for _,b in ipairs(buffList) do
            local scope=overviewProfile(mode)
            local rule=getEffectFlashRule(b,scope)
            if rule and rule.frameBlink then row.frameFlashColor=rule.color;break end
        end
        if row.frameFlashColor and flashPhaseFor(overviewProfile(mode)) then
            HUD.tint(row.bg,color(row.frameFlashColor))
            HUD.tint(row.hpFill,color(row.frameFlashColor))
        end
        local showDR=(mode~="mob") and settings.overviewShowDiminishing==true
        local states=showDR and e.id and safeCall(object.GetDiminishingState,e.id) or nil
        if showDR and (states or e.preview) and #row.diminishing==0 then HUD.ensureOverviewSlots(row,i,0,0,true) end
        for k,slot in ipairs(row.diminishing or {}) do
            local level=states and diminishingLevel(states,DR_TYPES[k]) or nil
            -- Preview uses available stages for all four icon groups.
            -- No simulated countdown is displayed.
            if e.preview then level=((k-1)%3)+1 end
            if level~=nil and not e.preview and e.id then
                slot.expiresAtMs,slot.approximate=observeDiminishingLevel(
                    e.id,DR_TYPES[k],level,HUD.clockMs)
            else
                slot.expiresAtMs=nil
                slot.approximate=false
            end
            local active=showDR and settings.drKinds[DR_TYPES[k]]~=false and level~=nil and level>0
            slot.drActive=active
            slot.drLevel=active and level or nil
            -- Preview must not show made-up countdown values.
            local display=(active and not e.preview) and formatDiminishingRemaining(
                slot.expiresAtMs and (slot.expiresAtMs-HUD.clockMs),slot.approximate) or ""
            slot.lastTimeText=display
            setTxt(slot.time,display)
            if active then
                HUD.tint(slot.icon,{r=1,g=1,b=1,a=1})
                setTxt(slot.txt,DR_LABELS[level])
            else
                HUD.show(slot.icon,false);HUD.show(slot.txt,false);HUD.show(slot.time,false)
            end
        end
        local activeCds={}
        local rosterScope=overviewProfile(mode)
        if mode=="spectator" and e.id then
            rosterScope=e.hostile and "enemy" or "viewally"
        end
        local cdKey=overviewCooldownKey(mode)
        local cdList=settings[cdKey]
        for spell,cd in pairs(HUD.casts[castCacheKey(cdKey,e.id,e.name)] or {}) do
            if cdList[spell] and cd.remaining and cd.remaining>0 then
                activeCds[#activeCds+1]={spell=spell,icon=cd.icon,time=cd.remaining,order=cd.order or 0}
            end
        end
        if e.preview then
            local names={}
            for spell,rule in pairs(cdList) do if rule then names[#names+1]=spell end end
            table.sort(names,function(a,b) return HUD.cooldownComesFirst(cdKey,a,b,true) end)
            for j=1,math.min(2,#names) do
                activeCds[#activeCds+1]={spell=names[j],icon=classTextures[cls],time=18+j*12,order=j}
            end
        end
        table.sort(activeCds,function(a,b) return HUD.cooldownComesFirst(cdKey,a.spell,b.spell,true) end)
        -- Effect size is independent of party buffs and of cooldowns.
        -- Clamp to the actual row height so enlarging doesn't overlap the next unit.
        local iconSize=math.min(settings.overviewBuffIconSize,math.max(12,rowH-3))
        local cdSize=settings.overviewCooldownIconSize
        local buffGap=settings.overviewBuffIconGap
        local cdGap=settings.overviewCooldownIconGap
        local cdStep=cdSize+cdGap
        local buffStep=iconSize+buffGap
        local rightEdge=classIndent+barW-2
        local cdCount=math.min(#activeCds,4)
        local freeWidth=math.max(0,barW-9)
        local fitBuffs=math.max(0,math.floor((freeWidth+buffGap)/buffStep))
        local maxVisible=math.min(#buffList,6,settings.buffIconCount or 6,fitBuffs)
        if #row.cds<cdCount or #row.effects<maxVisible then HUD.ensureOverviewSlots(row,i,maxVisible,cdCount,false) end
        local leftLimit=classIndent+4
        local leftCds=0
        for k=1,cdCount do
            if HUD.cooldownSide(cdKey,activeCds[k].spell)=="left" then leftCds=leftCds+1 end
        end
        local placedLeft,placedRight=0,0
        for k,slot in ipairs(row.cds or {}) do
            local cd=k<=cdCount and activeCds[k] or nil
            if cd then
                local iconX=0
                if cd and HUD.cooldownSide(cdKey,cd.spell)=="left" then
                    iconX=-6-cdSize-(leftCds-1-placedLeft)*cdStep
                    placedLeft=placedLeft+1
                elseif cd then
                    iconX=contentW+6+placedRight*cdStep
                    placedRight=placedRight+1
                end
                local iconY=math.max(0,math.floor((rowH-cdSize)/2))
                pos(slot.icon,iconX,iconY,cdSize,cdSize)
                pos(slot.txt,iconX,iconY,cdSize,cdSize)
                local art=cd and cd.icon
                local okArt=HUD.texture(slot.icon,art)
                HUD.show(slot.icon,okArt==true)
                HUD.show(slot.txt,cd~=nil)
                setTxt(slot.txt,tostring(math.ceil(cd.time)).."с")
            elseif slot.active~=false then
                HUD.show(slot.icon,false);HUD.show(slot.txt,false)
            end
            slot.active=cd~=nil
        end
        local positions={}
        local hasTop,hasBottom=false,false
        for k=1,math.min(maxVisible,#buffList) do
            local b=buffList[k]
            local side=HUD.configuredEffectSide(b.name,b.kind=="debuff" and "Debuffs" or "Buffs",rosterScope,audience)
            positions[k]=side
            if HUD.effectPositions[side].top then hasTop=true else hasBottom=true end
        end
        if hasTop and hasBottom then
            iconSize=math.min(iconSize,math.floor((rowH-5)/2))
            buffStep=iconSize+buffGap
        end
        local placed={}
        for k,slot in ipairs(row.effects) do
            local b=k<=maxVisible and buffList[k] or nil
            if b then
                local artwork= (b.texture or HUD.effectTextureCache[b.name])
                local loaded=HUD.texture(slot.icon,artwork)
                local showIcon=(loaded==true)
                local iconX=leftLimit
                local side=positions[k] or "right"
                local position=HUD.effectPositions[side]
                do
                    local offset=(placed[side] or 0)*buffStep
                    if position.left then
                        iconX=leftLimit+offset
                    else
                        iconX=rightEdge-iconSize-offset+2
                    end
                    placed[side]=(placed[side] or 0)+1
                end
                local iconY=position.top and 2 or rowH-iconSize-2
                if iconX<leftLimit then showIcon=false end
                local timerHeight=math.min(14,iconSize)
                local timerY=iconY+iconSize-timerHeight
                pos(slot.icon,iconX,iconY,iconSize,iconSize)
                pos(slot.flash,iconX,iconY,iconSize,iconSize)
                pos(slot.timer,iconX,timerY,iconSize,timerHeight)
                pos(slot.stack,iconX,iconY,iconSize,math.min(12,iconSize))
                HUD.show(slot.icon,showIcon)
                local rule=showIcon and getEffectFlashRule(b,row.flashScope)
                slot.flashEnabled=rule and rule.enabled==true
                if slot.flashEnabled then
                    local tint=color(rule.color)
                    tint.a=.68
                    HUD.tint(slot.flash,tint)
                end
                HUD.show(slot.flash,slot.flashEnabled==true and flashPhaseFor(row.flashScope))
                local time=b and b.remainingMs and formatEffectTime(b.remainingMs,iconSize) or ""
                local stacks=(b and (b.stacks or b.stackCount or 1)) or 1
                slot.expiresAtMs=(showIcon and b and b.remainingMs and b.remainingMs>0) and (HUD.clockMs+b.remainingMs) or nil
                slot.lastTimerText=time
                setTxt(slot.timer,time)
                setTxt(slot.stack,(showIcon and stacks and stacks>1) and tostring(stacks) or "")
                HUD.show(slot.timer,showIcon and time~="")
                HUD.show(slot.stack,showIcon and stacks and stacks>1)
            elseif slot.active~=false then
                HUD.show(slot.icon,false);HUD.show(slot.flash,false)
                HUD.show(slot.timer,false);HUD.show(slot.stack,false)
                slot.expiresAtMs=nil
                slot.flashEnabled=false
            end
            slot.active=b~=nil
        end
    end
end

function HUD.refreshOverviewUnit(id,onlyVital)
    local row=HUD.overviewById and HUD.overviewById[id]
    if not row or not row.entry or row.entry.id~=id or not HUD.loadedUnit(id) then return end
    local mode=settings.rosterMode or "enemy"
    if onlyVital then
        HUD.paintOverviewVitals(row,row.entry,mode,settings.overviewRowHeight,row.indent,row.hpWidth)
    else
        HUD.paintOverviewRow(row,row.overviewIndex,row.entry,mode,mode=="mob" and "mob" or "viewally",
            settings.overviewWidth,settings.overviewRowHeight,HUD.overviewRowStep(),safeCall(avatar.GetTarget))
        return true
    end
end

renderEnemyRoster=function()
    local frame=HUD.enemyRosterFrame
    if not frame then return end
    HUD.overviewById={}
    HUD.enemyRosterIDs={}
    local shown=settings.showEnemyRoster==true
    HUD.show(frame,shown)
    if not shown then
        HUD.syncPersonalEvents()
        hideOverviewDR()
        HUD.targetModeMenuOpen=false
        if HUD.targetModeMenu then HUD.show(HUD.targetModeMenu,false) end
        return
    end
    local mode=settings.rosterMode or "enemy"
    local audience=mode=="mob" and "mob" or "viewally"
    local preview=inPreviewMode()
    local entries={}
    if preview then
        local classes={"WARRIOR","MAGE","PRIEST","STALKER","BARD","ENGINEER"}
        -- Preview is an example, not a 12-player synthetic raid.
        -- Keep live overview page size / real visible units unchanged.
        for i=1,4 do
            local prefix=(mode=="mob" and "Моб " or mode=="ally" and "Союзник "
                or mode=="spectator" and "Игрок " or "Противник ")
            entries[i]={name=prefix..i,className=mode=="mob" and "UNKNOWN" or classes[(i-1)%#classes+1],
                hostile=(mode=="enemy" or mode=="mob"),hp=math.max(15,100-i*6),shield=i%3==0 and 28 or 0,preview=true}
        end
    else
        local seen={}
        local ownId=safeCall(avatar.GetId)
        local visibleUnits=HUD.visibleUnits()
        if type(visibleUnits)=="table" then
            for _,id in pairs(visibleUnits) do
                if id and not seen[id] and HUD.loadedUnit(id) then
                    seen[id]=true
                    local isPlayer=safeCall(unit.IsPlayer,id)==true
                    local isPet=not isPlayer and safeCall(unit.IsPet,id)==true
                    local hostile=safeCall(object.IsEnemy,id)==true
                    local include=(mode=="enemy" and isPlayer and hostile)
                        or (mode=="ally" and isPlayer and not hostile and id~=ownId)
                        or (mode=="mob" and not isPlayer)
                        or (mode=="spectator" and isPlayer)
                    -- Pets can be hidden independently of mobs/players.
                    -- Do not change target or raid membership when hiding them.
                    if isPet and settings.overviewShowPets==false then include=false end
                    local name=include and clean(safeCall(object.GetName,id))
                    if name and not settings.targetExclude[name] and
                            (next(settings.targetOnly)==nil or settings.targetOnly[name]) then
                        local classInfo=safeCall(unit.GetClass,id)
                        local cls=type(classInfo)=="table" and classInfo.className or classInfo
                        entries[#entries+1]={id=id,name=name,hostile=hostile,
                            className=tostring(str(cls or "UNKNOWN")):upper(),isPet=isPet}
                    end
                end
            end
        end
        -- Stable alphabetical order; no reordering when the avatar changes target.
        table.sort(entries,function(a,b)
            if (a.name or "")~=(b.name or "") then return (a.name or "")<(b.name or "") end
            return tostring(a.id)<tostring(b.id)
        end)
    end
    local size=settings.overviewPageSize or 12
    local totalPages=math.max(1,math.ceil(#entries/size))
    HUD.overviewPage=math.min(math.max(HUD.overviewPage or 1,1),totalPages)
    local startIndex=(HUD.overviewPage-1)*size+1
    local visibleCount=math.min(size,math.max(0,#entries-startIndex+1))
    if HUD.overviewCollapse then HUD.variant(HUD.overviewCollapse,settings.overviewCollapsed) end
    if settings.overviewCollapsed then
        HUD.syncPersonalEvents()
        hideOverviewDR()
        local W=settings.overviewWidth
        local rect=frame:GetPlacementPlain()
        if rect.sizeX~=W or rect.sizeY~=31 then
            rect.sizeX=W;rect.sizeY=31;frame:SetPlacementPlain(rect)
        end
        HUD.layoutOverviewHeader(W)
        setTxt(HUD.enemyRosterTitle,ROSTER_MODE_LABELS[mode].." "..tostring(#entries))
        for _,row in ipairs(HUD.enemyRosterRows or {}) do HUD.show(row.bg,false);row.entry=nil end
        HUD.show(HUD.enemyRosterEmpty,false)
        if HUD.overviewPrev then HUD.show(HUD.overviewPrev,false) end
        if HUD.overviewNext then HUD.show(HUD.overviewNext,false) end
        if HUD.overviewPageText then HUD.show(HUD.overviewPageText,false) end
        if renderTargetModeSelector then renderTargetModeSelector() end
        return
    end
    local W=settings.overviewWidth
    local rowH=settings.overviewRowHeight
    local step=HUD.overviewRowStep()
    local height=31+visibleCount*step+(totalPages>1 and 25 or 0)
    local ok,rect=pcall(function() return frame:GetPlacementPlain() end)
    if ok and rect and (rect.sizeY~=height or rect.sizeX~=W) then
        rect.sizeX=W;rect.sizeY=height
        frame:SetPlacementPlain(rect)
    end
    HUD.layoutOverviewHeader(W)
    pos(HUD.enemyRosterEmpty,8,34,W-16,1)
    setTxt(HUD.enemyRosterTitle,ROSTER_MODE_LABELS[mode].." "..tostring(#entries))
    if HUD.overviewPageText then
        setTxt(HUD.overviewPageText,tostring(HUD.overviewPage).."/"..tostring(totalPages))
        HUD.show(HUD.overviewPageText,totalPages>1)
    end
    if HUD.overviewPrev then
        pos(HUD.overviewPrev,4,height-25,37,23)
        HUD.show(HUD.overviewPrev,totalPages>1)
    end
    if HUD.overviewNext then
        pos(HUD.overviewNext,W-51,height-25,45,23)
        HUD.show(HUD.overviewNext,totalPages>1)
    end
    if HUD.overviewPageText then pos(HUD.overviewPageText,math.floor((W-65)/2),height-25,65,23) end
    HUD.show(HUD.enemyRosterEmpty,false)
    local selectedTarget=safeCall(avatar.GetTarget)
    for i,row in ipairs(HUD.enemyRosterRows) do
        local e=i<=size and entries[startIndex+i-1] or nil
        HUD.paintOverviewRow(row,i,e,mode,audience,W,rowH,step,selectedTarget)
    end
    HUD.syncPersonalEvents()
    positionOverviewDR()
    if renderTargetModeSelector then renderTargetModeSelector() end
end

local function matching(effects,listed,positive)
    local out={}
    for n,enabled in pairs(listed or {}) do
        local b=effects[n]
        if enabled and b and (positive==nil or b.positive==positive) then
            out[#out+1]=n
        end
    end
    table.sort(out)
    return out
end
local function compact(list,maxItems)
    maxItems=maxItems or 2
    local out={}
    for i=1,math.min(#list,maxItems) do out[#out+1]=short(list[i],18) end
    if #list>maxItems then out[#out+1]="+"..(#list-maxItems) end
    return table.concat(out," | ")
end
local CLASS_NAMES = {
    WARRIOR="Воин", PALADIN="Храмовник", MAGE="Волшебник", DRUID="Язычник",
    PSIONIC="Мистик", STALKER="Разведчик", PRIEST="Жрец",
    NECROMANCER="Некромант", BARD="Бард", ENGINEER="Инженер", WARLOCK="Демонолог"
}
local PREVIEW = {
    {name="Вы", className="WARRIOR", hpPct=92, shieldPct=68, cd={42,18,7}},
    {name="Союзник 2", className="PRIEST", hpPct=100, shieldPct=34, cd={12,28}},
    {name="Союзник 3", className="MAGE", hpPct=61, shieldPct=80, cd={56,21,8}},
    {name="Союзник 4", className="STALKER", hpPct=76, shieldPct=0, cd={15,43}},
    {name="Союзник 5", className="PALADIN", hpPct=48, shieldPct=26, cd={42,19,8}},
    {name="Союзник 6", className="ENGINEER", hpPct=83, shieldPct=12, cd={30,9}},
    {name="Союзник 7", className="NECROMANCER", hpPct=78, shieldPct=12, cd={27}},
    {name="Союзник 8", className="BARD", hpPct=56, shieldPct=0, cd={31}},
    {name="Союзник 9", className="WARLOCK", hpPct=95, shieldPct=15, cd={18}},
    {name="Союзник 10", className="DRUID", hpPct=73, shieldPct=0, cd={22}},
    {name="Союзник 11", className="PSIONIC", hpPct=62, shieldPct=25, cd={24}},
    {name="Союзник 12", className="WARRIOR", hpPct=88, shieldPct=0, cd={12}}
}
-- The user can switch between a preview roster and live party in the settings header.
-- Outside settings, the party HUD always returns to live mode.
inPreviewMode=function()
    return HUD.settingsFrame and HUD.settingsFrame:IsVisibleEx() and HUD.viewMode~="party"
end

-- Enemy-target panel (visible player enemies whose target is confirmed by the client).
-- Historical client APIs do not always expose OTHER players' targets: this is a
-- lower bound and cannot claim to know all opponents aiming at the avatar.
HUD.drLabels={Stun="Оглушение и отталкивание",Fear="Страх",Disable="Длительный контроль (сон, заморозка и др.)",Silence="Немота и обезоруживание",Slow="Замедление",Blind="Ослепление и дезориентация"}
function HUD.migrateTargetAssignments()
    for _,key in ipairs({"targetBuffs","targetDebuffs","targetCooldowns","drKinds","targetOnly","targetExclude"}) do
        if type(settings[key])~="table" then settings[key]={} end
    end
    for _,keys in ipairs({{"targetBuffs","enemyTrackedBuffs"},{"targetDebuffs","enemyTrackedDebuffs"}}) do
        local previous,tracked=settings[keys[1]],settings[keys[2]]
        if next(previous) then HUD.assignmentMigrationNeeded=true end
        for name,enabled in pairs(previous) do
            if enabled and not tracked[name] then
                tracked[name]=true
                for _,audience in ipairs({"viewally","mob","spectator","enemy"}) do
                    local flags=settings.effectAudiences[audience]
                    if flags[name]==nil then flags[name]=audience=="enemy" end
                end
            end
        end
        settings[keys[1]]={}
    end
    for name,rule in pairs(settings.targetCooldowns) do
        if settings.overviewCooldowns[name]==nil then settings.overviewCooldowns[name]=rule end
    end
    for name,rule in pairs(settings.viewAllyCooldowns) do
        if settings.overviewCooldowns[name]==nil then settings.overviewCooldowns[name]=rule end
    end
    for _,key in ipairs({"cooldownOrder","cooldownPriority"}) do
        local profiles=settings[key]
        local legacy=profiles.viewAllyCooldowns
        if type(legacy)=="table" then
            local players=profiles.overviewCooldowns or {}
            for name,value in pairs(legacy) do
                if players[name]==nil then players[name]=value end
            end
            profiles.overviewCooldowns=players
            profiles.viewAllyCooldowns=nil
        end
    end
    settings.viewAllyCooldowns={}
    settings.targetCooldowns={}
    -- Keep both storage keys for compatibility with existing exports and
    -- use the same assignment and display options for either polarity.
    for _,scope in ipairs({"ally","enemy"}) do
        local buffs=settings[scopedEffectKey("Buffs",scope)]
        local debuffs=settings[scopedEffectKey("Debuffs",scope)]
        local assigned={}
        for name,on in pairs(buffs) do if on then assigned[name]="Buffs" end end
        for name,on in pairs(debuffs) do
            if on and not assigned[name] then assigned[name]="Debuffs" end
        end
        for name,original in pairs(assigned) do
            buffs[name],debuffs[name]=true,true
            for _,resolve in ipairs({effectSideKeyForPage,flashKeyForPage}) do
                local positive=settings[resolve("Buffs",scope)]
                local negative=settings[resolve("Debuffs",scope)]
                local preferred=original=="Buffs" and positive or negative
                local value=preferred[name] or positive[name] or negative[name]
                positive[name],negative[name]=value,value
            end
        end
    end
end
HUD.migrateTargetAssignments()

-- Selected-target marker: world-attached, not a fixed 2D overlay.
-- Uses the same public 3D attachment API as the supplied BuffAnnounce/Navodchik sources.
-- Failures are isolated so the rest of the party HUD stays functional.
classifyTargetKind=function(id)
    if not HUD.loadedUnit(id) then return nil end
    -- IsPlayer may return nil for unloaded entities; don't guess an enemy-player list.
    local player=(id==safeCall(avatar.GetId)) or (safeCall(unit.IsPlayer,id)==true)
    if not player then return "mob" end
    return safeCall(object.IsEnemy,id)==true and "enemy" or "ally"
end
local function markProfileFor(id)
    return selectedMarkProfile()
end

local function markColor(targetId)
    local prof=markProfileFor(targetId) or selectedMarkProfile()
    if prof.colorMode=="class" and HUD.loadedUnit(targetId) then
        local classInfo=safeCall(unit.GetClass,targetId)
        local cls=type(classInfo)=="table" and classInfo.className or classInfo
        cls=tostring(str(cls)):upper()
        return color(CLASS_HEX[cls] or prof.color)
    end
    return color(prof.color)
end
local function removeTargetMark()
    if HUD.markWidget then
        -- BuffAnnounce stops both effects before detaching the 3D widget.
        pcall(function() HUD.markWidget:FinishRotationEffect() end)
        pcall(function() HUD.markWidget:FinishResizeEffect() end)
        if HUD.markTargetId then
            pcall(object.DetachWidget3D,HUD.markTargetId,HUD.markWidget)
        end
        if HUD.markControl3D then
            pcall(function() HUD.markControl3D:RemoveWidget3D(HUD.markWidget) end)
        end
        pcall(function() HUD.markWidget:DestroyWidget() end)
    end
    HUD.markWidget=nil
    HUD.markIcon=nil
    HUD.markTargetId=nil
    HUD.markConfigSignature=nil
end
local function getMarkControl()
    if HUD.markControl3D then return HUD.markControl3D end
    local ok,c=pcall(function()
        return stateMainForm:GetChildChecked("MainAddonMainForm",false):GetChildChecked("MainScreenControl3D",false)
    end)
    if ok and c then HUD.markControl3D=c;return c end
    HUD.markError="3D-контрол игры недоступен"
    return nil
end
-- A 3D attach can fail without raising a Lua error when a remote player
-- has no loaded visual yet. The client reports that through EVENT_CANNOT_ATTACH_WIDGET_3D.
-- Seed AddWidget3D from the LOCAL avatar position (as Navodchik/BuffAnnounce
-- do), then bind the widget to the selected target's live visual object.
local manualClassStyle={label="Класс цели",color="#FFFFFF",classIcon=true}
function HUD.manualMarkStyle(key)
    return key=="class" and manualClassStyle or MARK_STYLES[key]
end
function HUD.manualClassTexture(id)
    if not HUD.loadedUnit(id) then return end
    local class=safeCall(unit.GetClass,id)
    local key=str(type(class)=="table" and class.className or class):upper()
    return classTextures[key]
end
HUD.raidMarkKeys={"raidStar","raidCircle","raidDiamond","raidTriangle","raidMoon","raidSquare","raidCross","raidSkull","shield","fire","ice","focus","class"}
HUD.manualMarks={}
function HUD.removeManualMark(id)
    local widget=HUD.manualMarks[id]
    if not widget then return end
    HUD.manualMarks[id]=nil
    if HUD.manualMarkAttachTick then HUD.manualMarkAttachTick[id]=nil end
    safeCall(object.DetachWidget3D,id,widget)
    safeCall(function() HUD.markControl3D:RemoveWidget3D(widget) end)
    safeCall(function() widget:DestroyWidget() end)
end
function HUD.updateManualMarks()
    for id in pairs(HUD.manualMarks) do
        if not settings.manualMarksEnabled or not safeCall(object.IsExist,id) then
            HUD.removeManualMark(id)
        end
    end
    if not settings.manualMarksEnabled or not next(settings.manualMarkNames) then return end
    local units=HUD.visibleUnits()
    local matches={}
    for _,id in pairs(units) do
        local name=str(safeCall(object.GetName,id))
        if settings.manualMarkNames[name] then
            if matches[name]==nil then matches[name]=id else matches[name]=false end
        end
    end
    for name,id in pairs(matches) do
        if id and not HUD.manualMarks[id] and HUD.tick>=((HUD.manualMarkRetry or {})[id] or 0) then
            local style=HUD.manualMarkStyle(settings.manualMarkNames[name])
            if style then HUD.attachManualMark(id,style) end
        end
    end
end
function HUD.manualMarkFeedback(message)
    setTxt(HUD.manualMarkStatus,message)
    safeCall(function() common.LogInfo(common.GetAddonName(),"Manual marks: "..message) end)
end
function HUD.placeManualMark(key)
    if not settings.manualMarksEnabled then return end
    local id=safeCall(avatar.GetTarget)
    if not id or not safeCall(object.IsExist,id) then
        HUD.manualMarkFeedback("Сначала выбери цель.")
        return
    end
    if key=="class" and not HUD.manualClassTexture(id) then
        HUD.manualMarkFeedback("У выбранной цели нет иконки класса.")
        return
    end
    local name=str(safeCall(object.GetName,id))
    if name~="" then
        settings.manualMarkNames[name]=key
        saveCfg()
    end
    HUD.removeManualMark(id)
    if key then
        local attached,reason=HUD.attachManualMark(id,HUD.manualMarkStyle(key))
        if attached then HUD.manualMarkFeedback("Метка поставлена: "..name)
        else HUD.manualMarkFeedback("Не удалось поставить метку: "..reason) end
    else
        HUD.manualMarkFeedback("Метка снята: "..name)
    end
end
function HUD.attachManualMark(id,style)
    local control=getMarkControl()
    local ownId=safeCall(avatar.GetId)
    local point=(ownId and safeCall(object.GetPos,ownId)) or safeCall(object.GetPos,id)
    local texture=style.classIcon and HUD.manualClassTexture(id) or HUD.markTextures[style.texture]
    if not control then return false,"3D-контрол недоступен." end
    if not point then return false,"координаты недоступны." end
    if not texture then return false,"текстура не загружена." end
    local ok,err=pcall(function()
        local template=mainForm:GetChildChecked("APHWorldMark",true)
        local widget=mainForm:CreateWidgetByDesc(template:GetWidgetDesc())
        HUD.manualMarks[id]=widget
        HUD.manualMarkSerial=(HUD.manualMarkSerial or 0)+1
        widget:SetName("hud_ManualWorldMark"..HUD.manualMarkSerial)
        local placement=widget:GetPlacementPlain()
        placement.posX=0
        placement.posY=0
        placement.sizeX=settings.manualMarkWidth
        placement.sizeY=settings.manualMarkHeight
        widget:SetPlacementPlain(placement)
        widget:SetTransparentInput(true)
        widget:SetBackgroundTexture(texture)
        widget:SetBackgroundColor(color(style.color))
        if HUD.markTextures.Empty then
            safeCall(function() widget:SetForegroundTexture(HUD.markTextures.Empty) end)
        end
        local bind=WIDGET_3D_BIND_POINT_HIGH
        assert(control:AddWidget3D(widget,{sizeX=2,sizeY=2},point,true,false,
            1000,bind,1,1)~=false,"AddWidget3D")
        HUD.manualMarkAttachTick=HUD.manualMarkAttachTick or {}
        HUD.manualMarkAttachTick[id]=HUD.tick
        assert(object.AttachWidget3D(id,control,widget,settings.manualMarkOffset/10)~=false,"AttachWidget3D")
        widget:Show(true)
    end)
    if not ok then
        HUD.removeManualMark(id)
        return false,tostring(err)
    end
    return true
end
local function refreshTargetMark()
    if not settings.showTargetMark then
        removeTargetMark()
        HUD.markInfo="Метка выключена в настройках"
        return
    end
    local id=safeCall(avatar.GetTarget)
    if not id then
        removeTargetMark()
        HUD.markInfo="Цель не выбрана"
        return
    end
    if not safeCall(object.IsExist,id) then
        removeTargetMark()
        HUD.markInfo="Цель отсутствует в загруженных объектах (object.IsExist=false)"
        return
    end
    if not safeCall(object.IsUnit,id) then
        removeTargetMark()
        HUD.markInfo="Выбранный объект не определён как игровое существо"
        return
    end
    if HUD.markRetryTarget~=id then
        HUD.markRetryTarget=id
        HUD.markRetryTick=0
        HUD.markAttachFailures=0
        HUD.markInfo=nil
        HUD.markError=nil
    end
    local category=classifyTargetKind(id)
    local isPlayer=category=="enemy" or category=="ally"
    local prof=markProfileFor(id)
    if not prof then removeTargetMark();return end
    local enemy=safeCall(object.IsEnemy,id)==true
    local style=MARK_STYLES[prof.style] or MARK_STYLES.classic
    local texture=HUD.markTextures[style.texture]
    if not texture then
        HUD.markError="Не загружена текстура метки: "..style.texture
        removeTargetMark();return
    end
    local signature=table.concat({prof.style,prof.colorMode,
        prof.color,tostring(prof.size),tostring(prof.offsetX),
        tostring(prof.offsetY),tostring(prof.pulse)},"|")
    if HUD.markWidget and HUD.markTargetId==id and signature==HUD.markConfigSignature then return end
    if HUD.markRetryTick>HUD.tick then return end
    removeTargetMark()
    local ctl=getMarkControl()
    if not ctl then return end
    local point=safeCall(object.GetPos,id)
    if not point then
        local ownId=safeCall(avatar.GetId)
        point=ownId and safeCall(object.GetPos,ownId)
    end
    if not point then
        HUD.markError="Нет стартовой 3D-позиции (себя и цели)"
        return
    end
    local ok,err=pcall(function()
        local template=mainForm:GetChildChecked("APHWorldMark",true)
        if not template then error("Нет шаблона APHWorldMark") end
        local container=mainForm:CreateWidgetByDesc(template:GetWidgetDesc())
        if not container then error("Не удалось создать 3D-виджет") end
        HUD.markWidget=container
        container:SetName("hud_WorldTargetMarker")
        local scale=prof.size/100
        local startSize=math.floor(style.startVirtual*scale+.5)
        local finishSize=math.floor(style.finishVirtual*scale+.5)
        -- Use the same root widget, foreground texture, blend and virtual-size
        -- effects as BuffAnnounce's eventAvatarTargetChanged().
        local placement=container:GetPlacementPlain()
        placement.posX=prof.offsetX
        placement.posY=0
        placement.sizeX=startSize
        placement.sizeY=startSize
        container:SetPlacementPlain(placement)
        container:SetTransparentInput(true)
        HUD.markIcon=container
        container:SetBackgroundTexture(texture)
        local tint=markColor(id)
        container:SetBackgroundColor(tint)
        local front=style.front and HUD.markTextures[style.front]
        if front then
            pcall(function() container:SetForegroundTexture(front) end)
            pcall(function() container:SetForegroundColor(tint) end)
            if style.front=="ClassicTargetHighlight" and BLEND_EFFECT_HIGHLIGHT then
                pcall(function() container:SetForegroundBlendEffect(BLEND_EFFECT_HIGHLIGHT) end)
            elseif BLEND_EFFECT_ALPHABLND then
                pcall(function() container:SetForegroundBlendEffect(BLEND_EFFECT_ALPHABLND) end)
            end
        end
        if prof.pulse and style.resizeSpeed>0 then
            local finish=container:GetPlacementPlain()
            finish.sizeX=finishSize
            finish.sizeY=finishSize
            pcall(function()
                container:PlayResizeEffectSequence({
                    {placement,finish,style.resizeSpeed,EA_SYMMETRIC_FLASH},cycled=true
                })
            end)
        end
        if prof.pulse and style.rotateSpeed>0 then
            pcall(function()
                container:PlayRotationEffectSequence({
                    {0,-2*math.pi,style.rotateSpeed,EA_MONOTONOUS_INCREASE},cycled=true
                })
            end)
        end
        -- The world dimensions must remain 2x2m; only the virtual widget
        -- scale changes. This fixes the massive, widely separated arrows.
        local added=ctl:AddWidget3D(container,{sizeX=2,sizeY=2},point,true,false,
            1000,WIDGET_3D_BIND_POINT_CENTER,1,1)
        if added==false then error("AddWidget3D отклонил метку") end
        HUD.markTargetId=id
        HUD.markLastAttemptTick=HUD.tick
        local attached=object.AttachWidget3D(id,ctl,container,
            (style.height or 0)+(prof.offsetY/10))
        if attached==false then error("AttachWidget3D отклонил метку") end
        container:Show(true)
        HUD.markConfigSignature=signature
        local targetName=str(safeCall(object.GetName,id))
        HUD.markInfo=(isPlayer and "Игрок" or "Существо")..
            (enemy and " / враг" or " / союзник")..
            (targetName~="" and (" / "..targetName) or "")..
            ": 3D-привязка запрошена"
        HUD.markError=nil
    end)
    if not ok then
        HUD.markError="Ошибка 3D: "..tostring(err)
        removeTargetMark()
        HUD.markRetryTick=HUD.tick+2
    end
end
-- This event reports only an OBJECT ID, not which addon's widget failed.
-- Consider it only immediately after our attach attempt for that same target.
local function onTargetMarkAttachFailed(e)
    local id=e and e.objectId
    local attempt=id and HUD.manualMarkAttachTick and HUD.manualMarkAttachTick[id]
    if attempt and HUD.tick-attempt<=2 then
        HUD.removeManualMark(id)
        HUD.manualMarkRetry=HUD.manualMarkRetry or {}
        HUD.manualMarkRetry[id]=HUD.tick+5
        HUD.manualMarkFeedback("Игра не смогла прикрепить метку к цели.")
    end
    if not id or id~=HUD.markTargetId or not HUD.markWidget then return end
    if HUD.tick-HUD.markLastAttemptTick>2 then return end
    HUD.markAttachFailures=HUD.markAttachFailures+1
    HUD.markError="Клиент отклонил 3D-метку на цели; попытка "..tostring(HUD.markAttachFailures)
    HUD.markInfo=nil
    removeTargetMark()
    HUD.markRetryTick=HUD.tick+(HUD.markAttachFailures<=3 and 1 or 5)
    if HUD.widgets.markStatus then
        setTxt(HUD.widgets.markStatus,"Статус: "..HUD.markError)
    end
end
local function onTargetMarkChanged()
    HUD.markRetryTick=0
    HUD.markAttachFailures=0
    HUD.markRetryTarget=nil
    refreshTargetMark()
end
local function pulseTargetMark()
    if not HUD.markIcon then return end
    local prof=markProfileFor(HUD.markTargetId)
    if not prof or not prof.pulse then return end
    local c=markColor(HUD.markTargetId)
    HUD.markPulseTick=(HUD.markPulseTick+1)%10
    c.a=.8+.2*math.cos(HUD.markPulseTick*math.pi/5)
    pcall(function()
        HUD.markIcon:SetBackgroundColor(c)
        HUD.markIcon:SetForegroundColor(c)
    end)
end

local function clampPct(v)
    if type(v)~="number" then return nil end
    return math.max(0,math.min(100,v))
end
local function displayPct(v)
    return v and (tostring(math.floor(v+0.5)).."%") or "—"
end
-- v0.9: the health/shield bar is strictly fixed by the two frame size
-- controls. Large buff and cooldown icons are an independent overlay.
local function effectiveFrameWidth()
    return settings.frameWidth
end
-- In two visible raid groups, cooldowns are tracked but do not consume
-- any screen space. Showing one group restores the normal party layout.
local function partyCooldownsVisible()
    return settings.showCooldowns
end
local function compactRaidVisible()
    -- Keep the denser icon layout for full two-column raids.
    return HUD.compactRaidActive==true
end
local function partyBuffSize()
    -- Reduce icon size only while both raid subgroups are on-screen.
    if compactRaidVisible() then return math.min(settings.buffIconSize,18) end
    return settings.buffIconSize
end
local function rowMetrics()
    local compact=compactRaidVisible()
    -- Leave room for both text lines and honor the configured row height.
    local frameH=math.max(43,settings.rowHeight-18)
    local shieldH=settings.partyShieldHeight
    local hpY=2
    local hpH=math.max(compact and 18 or 20,frameH-4)
    local cdY=frameH+3
    local leftWidth,rightWidth=0,0
    local usedHeight=frameH
    if partyCooldownsVisible() then
        local left,right,bottom=0,0,false
        for spell in pairs(settings.cooldowns) do
            local side=HUD.cooldownSide("cooldowns",spell)
            if side=="left" then left=left+1
            elseif side=="right" then right=right+1
            else bottom=true end
        end
        local function gutter(count,padding)
            count=math.min(count,HUD.MAX_CAST_ICONS)
            if count==0 then return 0 end
            return padding+count*settings.iconSize+(count-1)*settings.partyCooldownIconGap
        end
        leftWidth=gutter(left,8)
        if HUD.doubleGroupActive then rightWidth=gutter(right,6) end
        usedHeight=bottom and frameH+3+settings.iconSize or math.max(frameH,settings.iconSize)
    end
    local stride=usedHeight+settings.rowSpacing
    return stride,shieldH,hpH,hpY,cdY,leftWidth,frameH,rightWidth
end
local RAID_COLUMN_GAP=6
local function partyColumnWidth()
    local _,_,_,_,_,leftWidth,_,rightWidth=rowMetrics()
    return effectiveFrameWidth()+leftWidth+rightWidth+4
end
local function partyColumnsVisible(raidMode)
    -- A single game party uses one column. Two columns require two populated
    -- and visible raid subgroups (or the explicit 6+6 preview).
    return HUD.doubleGroupActive==true and 2 or 1
end
local function layoutRow(row)
    local W=effectiveFrameWidth()
    local H,shieldH,hpH,hpY,cdY,sideW,frameH=rowMetrics()
    local columnOffset=(row.displayColumn or 0)*(partyColumnWidth()+RAID_COLUMN_GAP)
    local classSize=settings.showClass and math.min(settings.partyClassSize,frameH-4) or 0
    local armorSize=settings.showPartyArmor and math.min(settings.partyArmorSize,frameH-4) or 0
    local beside=classSize+armorSize+5>frameH
    local rail=beside and classSize+armorSize+2 or math.max(classSize,armorSize)
    local classW=rail>0 and rail+6 or 0
    local barX=classW+3
    local barW=W-barX-4
    local cdSize=settings.iconSize -- never auto-shrink with bar width
    row.barX,row.barW,row.hpY,row.hpH=barX,barW,hpY,hpH
    row.shieldH,row.cdY,row.cdSize=shieldH,cdY,cdSize
    local rootX=sideW+2
    local rowY=26+((row.displayIndex or row.idx)-1)*H
    -- Always restore the row after DnD, but do not lay out every child every second.
    pos(row.root,rootX+columnOffset,rowY,W,frameH)
    if row.currentFrameH==frameH and row.layoutWidth==W and row.layoutClass==classSize and
        row.layoutArmor==armorSize and row.layoutCount==settings.buffIconCount and
        row.layoutShield==shieldH and row.layoutIcon==cdSize and row.layoutHp==hpH and
        row.layoutX==rootX+columnOffset and row.layoutY==rowY and row.layoutCdY==cdY then return end
    row.layoutWidth,row.layoutClass,row.layoutArmor=W,classSize,armorSize
    row.layoutCount,row.layoutShield,row.layoutIcon,row.layoutHp=settings.buffIconCount,shieldH,cdSize,hpH
    row.layoutX,row.layoutY,row.layoutCdY=rootX+columnOffset,rowY,cdY
    row.currentFrameH=frameH
    HUD.layoutInvulnerabilityOutline(row.selectedOutline,0,0,W,frameH,row.selected)
    HUD.layoutInvulnerabilityOutline(row.invulnerabilityOutline,3,3,W-6,frameH-6,row.invulnerable)
    pos(row.inside,2,2,W-4,frameH-4)
    pos(row.accent,0,0,2,frameH)
    pos(row.classBg,3,2,math.max(1,classW-4),math.max(15,frameH-4))
    local ax=4+math.floor((rail-armorSize)/2)
    local cx=4+math.floor((rail-classSize)/2)
    if beside then ax=4;cx=6+armorSize end
    pos(row.class,cx,math.max(2,frameH-classSize-2),math.max(1,classSize),math.max(1,classSize))
    for _,icon in ipairs({row.partyArmorFallback,row.partyArmorIcon}) do
        pos(icon,ax,2,math.max(1,armorSize),math.max(1,armorSize))
    end
    HUD.show(row.classBg,settings.showClass or settings.showPartyArmor)
    HUD.show(row.class,settings.showClass)
    if not settings.showPartyArmor then
        HUD.show(row.partyArmorIcon,false)
        HUD.show(row.partyArmorFallback,false)
    end
    pos(row.shieldBg,barX,hpY,barW,shieldH)
    pos(row.shieldTxt,barX+math.floor(barW/2)+3,hpY,math.floor(barW/2)-3,16)
    pos(row.hpBg,barX,hpY,barW,hpH)
    HUD.setInvulnerabilityGlass(row.invulnerabilityGlass,barW,hpH,row.invulnerable)
    -- The name and HP percentage stay put; selected buffs may cover them.
    pos(row.name,barX+6,hpY+16,math.max(1,barW-12),hpH-16)
    pos(row.hpTxt,barX,hpY,math.floor(barW/2),16)
    row.buffSlots=math.min(settings.buffIconCount,HUD.MAX_BUFF_ICONS)
    -- Geometry of buff icons is assigned during updateRow, because each
    -- selected effect may now be anchored to a different edge.
    for k,v in ipairs(row.buffIcons) do
        if k>row.buffSlots then
            HUD.show(v.back,false);HUD.show(v.icon,false);HUD.show(v.timeBg,false);HUD.show(v.txt,false);HUD.show(v.stack,false)
            HUD.show(v.flashTint,false);HUD.show(v.flashTop,false);HUD.show(v.flashBottom,false)
            HUD.show(v.flashLeft,false);HUD.show(v.flashRight,false)
        end
    end
    row.cooldownX,row.cooldownY,row.cooldownWidth=rootX+columnOffset,rowY,W
    if row.target then pos(row.target,0,0,W,frameH) end
end
-- Place one icon independently of all other icons. Both edges fill inward:
-- LEFT side fills left->right, RIGHT side fills right->left. Size never
-- changes the parent HP/shield bars, and selected effects may cover names.
local function placeEffectIcon(row,v,index,side,countOnSide,buffSize)
    local span=math.max(8,row.barW-buffSize-8)
    local buffStep=buffSize+settings.partyBuffIconGap
    if countOnSide>1 then
        buffStep=math.max(8,math.min(buffStep,math.floor(span/(countOnSide-1))))
    end
    local x
    local position=HUD.effectPositions[side]
    if position.left then
        x=row.barX+4+(index-1)*buffStep
    else
        x=row.barX+row.barW-4-buffSize-(index-1)*buffStep
    end
    local y=position.top and row.hpY+1 or math.max(1,row.hpY+row.hpH-buffSize-1)
    pos(v.back,x,y,buffSize,buffSize)
    pos(v.icon,x,y,buffSize,buffSize)
    local timerH=math.max(12,math.min(18,math.floor(buffSize*.43)))
    pos(v.flashTint,x,y,buffSize,buffSize)
    local stroke=math.max(2,math.min(4,math.floor(buffSize/16)))
    pos(v.flashTop,x,y,buffSize,stroke)
    pos(v.flashBottom,x,y+buffSize-stroke,buffSize,stroke)
    pos(v.flashLeft,x,y,stroke,buffSize)
    pos(v.flashRight,x+buffSize-stroke,y,stroke,buffSize)
    pos(v.timeBg,x,y+buffSize-timerH,buffSize,timerH)
    pos(v.txt,x,y+buffSize-timerH,buffSize,timerH)
    pos(v.stack,x+math.max(0,buffSize-18),y,math.min(18,buffSize),12)
end
local function layoutMiniBars()
    -- The DR indicators are siblings of the roster frame; follow its drag position.
    positionOverviewDR()
    -- Nothing to synchronize for the party: toolbar and rows share a parent.
    -- The overview remains an independent panel with its own controls.
    if HUD.enemyRosterHeader and HUD.overviewLock then
        HUD.layoutOverviewHeader(settings.overviewWidth)
    end
end

local function reflowAll()
    if not HUD.groupFrame then return end
    local raidMode=inPreviewMode() or HUD.isRaid==true
    local cols=partyColumnsVisible(raidMode)
    local colW=partyColumnWidth()
    local windowW=colW*cols+RAID_COLUMN_GAP*(cols-1)
    local _,_,_,_,_,sideW=rowMetrics()
    local p=HUD.groupFrame:GetPlacementPlain()
    if p.sizeX~=windowW then
        p.sizeX=windowW
        HUD.groupFrame:SetPlacementPlain(p)
    end
    if HUD.groupDrag then
        -- One drag surface spans all visible raid columns.
        local topW=math.max(150,windowW-sideW-4)
        pos(HUD.groupDrag,sideW+2,1,topW,22)
        if HUD.groupDragText then
            pos(HUD.groupDragText,84,1,math.max(30,topW-175),20)
        end
        if HUD.raidButton1 then pos(HUD.raidButton1,6,1,30,21) end
        if HUD.raidButton2 then pos(HUD.raidButton2,40,1,30,21) end
        if HUD.groupCollapse then pos(HUD.groupCollapse,math.max(3,topW-92),1,27,21) end
        if HUD.groupMiniSettings then pos(HUD.groupMiniSettings,math.max(3,topW-62),1,27,21) end
        if HUD.groupMiniLock then pos(HUD.groupMiniLock,math.max(32,topW-33),1,27,21) end
    end
    if HUD.emptyHint then pos(HUD.emptyHint,5,10,math.max(50,windowW-10),24) end
    for _,row in ipairs(HUD.rows) do layoutRow(row) end
    layoutMiniBars()
end

HUD.raidBorder={r=.13,g=.22,b=.27,a=1}
HUD.raidInside={r=.042,g=.065,b=.085,a=1}
HUD.shieldTint={r=.12,g=.87,b=.96,a=1}
-- Pool only slots that a row actually displays. Native controls are retained
-- at the row's high-water mark, bounded by the same limits as the renderer.
function HUD.ensurePartySlots(r,buffs,cooldowns)
    local i=r.idx
    for k=#r.buffIcons+1,buffs do
        local back=panel(r.root,"hud_BuffBack"..i.."_"..k,200+(k-1)*20,20,18,18,COLORS.warn)
        local icon=make(r.root,"TM_Icon","hud_BuffIcon"..i.."_"..k,200+(k-1)*20,20,18,18)
        local flashTint=panel(r.root,"hud_BuffFlashTint"..i.."_"..k,200+(k-1)*20,20,18,18,
            {r=1,g=.8,b=.2,a=.24})
        local flashTop=panel(r.root,"hud_BuffFlashTop"..i.."_"..k,200+(k-1)*20,20,18,2,COLORS.warn)
        local flashBottom=panel(r.root,"hud_BuffFlashBottom"..i.."_"..k,200+(k-1)*20,36,18,2,COLORS.warn)
        local flashLeft=panel(r.root,"hud_BuffFlashLeft"..i.."_"..k,200+(k-1)*20,20,2,18,COLORS.warn)
        local flashRight=panel(r.root,"hud_BuffFlashRight"..i.."_"..k,216+(k-1)*20,20,2,18,COLORS.warn)
        local timeBg=panel(r.root,"hud_BuffTimeBg"..i.."_"..k,200+(k-1)*20,26,18,12,
            {r=.01,g=.015,b=.02,a=.85})
        local txt=make(r.root,"TM_TxtC","hud_BuffText"..i.."_"..k,200+(k-1)*20,26,18,12)
        local stack=make(r.root,"TM_DRText","hud_BuffStack"..i.."_"..k,200+(k-1)*20,20,18,12)
        r.buffIcons[k]={back=back,icon=icon,txt=txt,stack=stack,timeBg=timeBg,
            flashTint=flashTint,flashTop=flashTop,flashBottom=flashBottom,
            flashLeft=flashLeft,flashRight=flashRight}
        for _,w in pairs(r.buffIcons[k]) do w:SetTransparentInput(true);HUD.show(w,false) end
    end
    for k=#r.cds+1,cooldowns do
        -- CD icons are siblings of member frames, so they can sit LEFT of the frame.
        local back=panel(HUD.groupFrame,"hud_CDBack"..i.."_"..k,41+(k-1)*23,47,20,20,
            {r=.94,g=.46,b=.12,a=1})
        local icon=make(HUD.groupFrame,"TM_Icon","hud_CDIco"..i.."_"..k,41+(k-1)*23,47,20,20)
        local txt=make(HUD.groupFrame,"TM_TxtC","hud_CDtime"..i.."_"..k,41+(k-1)*23,47,20,20)
        for _,w in ipairs({back,icon,txt}) do w:SetTransparentInput(true);HUD.show(w,false) end
        r.cds[k]={back=back,icon=icon,txt=txt}
    end
end
local function updateRow(row,m,onlyVital)
    if not m then
        if row.empty then return end
        row.empty=true
        row.alertActive=false
        row.selected=false
        HUD.layoutInvulnerabilityOutline(row.selectedOutline,0,0,0,0,false)
        row.frameFlashColor=nil
        row.invulnerable=false
        HUD.layoutInvulnerabilityOutline(row.invulnerabilityOutline,0,0,0,0,false)
        if row.invulnerabilityGlass then cosmeticShow(row.invulnerabilityGlass,false) end
        HUD.show(row.root,false)
        for _,slot in ipairs(row.buffIcons or {}) do slot.flashEnabled=false end
        for _,v in ipairs(row.cds) do
            HUD.show(v.back,false);HUD.show(v.icon,false);HUD.show(v.txt,false)
        end
        return
    end
    row.empty=false
    HUD.show(row.root,true)
    local preview=m.preview==true
    local cls=tostring(m.className or "UNKNOWN"):upper()
    local classColor=CLASS_HEX[cls] or CLASS_HEX.WARRIOR
    local frameColor=settings.colorMode=="class" and classColor or settings.frameColor
    local effects={}
    if not preview and not onlyVital then
        effects=getEffects(m.id)
        row.alertActive=hasAlertEffect(effects)
    elseif preview then
        row.alertActive=false
    end
    local alert=row.alertActive==true
    local finalFrameColor=alert and settings.alertColor or frameColor
    if not onlyVital then
        HUD.tint(row.root,HUD.raidBorder)
        HUD.tint(row.inside,HUD.raidInside)
        HUD.tint(row.accent,color(finalFrameColor))
        -- Light empty-bar contrast makes BLACK HP on control clearly visible.
        HUD.tint(row.hpBg,alert and {r=.60,g=.62,b=.66,a=.95} or COLORS.hidden)
        HUD.tint(row.classBg,colorDark(classColor))
        if not onlyVital and settings.showClass then
            local texture=classTextures[cls] or classTextures.UNKNOWN
            if settings.partyClassBuffMode and not preview then
                local buff=effects[settings.partyClassBuffName]
                if buff and buff.positive then
                    texture=buff.texture or HUD.effectTextureCache[buff.name] or texture
                end
            end
            if texture~=row.lastClassTexture then
                if texture then
                    local loaded=pcall(function() row.class:SetBackgroundTexture(texture) end)
                    if loaded then row.lastClassTexture=texture end
                else
                    row.lastClassTexture=nil
                end
            end
            HUD.show(row.class,row.lastClassTexture~=nil)
        end
        if not settings.showPartyArmor then
            HUD.show(row.partyArmorIcon,false)
            HUD.show(row.partyArmorFallback,false)
        elseif not onlyVital then
            local armorBuff=not preview and findArmorEffect(effects) or nil
            local armorActive=(armorBuff~=nil)
            local texture=armorBuff and (armorBuff.texture or HUD.effectTextureCache[armorBuff.name])
            local hasTexture=HUD.texture(row.partyArmorIcon,texture)
            HUD.show(row.partyArmorIcon,hasTexture==true)
            HUD.show(row.partyArmorFallback,hasTexture~=true)
            HUD.tint(row.partyArmorFallback,armorActive
                and {r=1,g=1,b=1,a=1} or {r=.45,g=.49,b=.55,a=.27})
        end
        setTxt(row.name,short(m.name,17))
    end
    local pct,shieldPct
    row.invulnerable=false
    if preview then
        pct=clampPct(m.hpPct)
        shieldPct=clampPct(m.shieldPct)
    elseif m.id then
        local health=safeCall(object.GetHealthInfo,m.id)
        if type(health)=="table" then
            row.invulnerable=health.isInvulnerable==true
            pct=clampPct(tonumber(health.valuePercents))
            if not pct and tonumber(health.limit) and tonumber(health.limit)>0 then
                pct=clampPct(100*(tonumber(health.value) or 0)/tonumber(health.limit))
            end
            shieldPct=clampPct(tonumber(health.additionalPercents))
        end
    end
    local frameWidth=effectiveFrameWidth()
    local frameHeight=row.currentFrameH or select(7,rowMetrics())
    row.selected=not preview and m.id~=nil and m.id==safeCall(avatar.GetTarget)
    HUD.layoutInvulnerabilityOutline(row.selectedOutline,0,0,frameWidth,frameHeight,row.selected)
    HUD.layoutInvulnerabilityOutline(row.invulnerabilityOutline,3,3,
        frameWidth-6,frameHeight-6,row.invulnerable)
    HUD.setInvulnerabilityGlass(row.invulnerabilityGlass,row.barW,row.hpH,row.invulnerable)
    pos(row.hpFill,0,0,math.floor(row.barW*(pct or 0)/100),row.hpH)
    pos(row.shieldFill,0,0,math.floor(row.barW*(shieldPct or 0)/100),row.shieldH)
    if not onlyVital then
        HUD.tint(row.hpFill,color(alert and settings.alertColor or (settings.colorMode=="class" and classColor or settings.hpColor)))
        HUD.tint(row.shieldFill,HUD.shieldTint)
    end
    setTxt(row.hpTxt,displayPct(pct))
    HUD.show(row.hpTxt,settings.showHpPercent==true)
    HUD.show(row.shieldTxt,false)
    if onlyVital then return end
    -- Only selected effects appear, INSIDE the HP bar, right before HP percentage.
    local effectList, spells = {}, {}
    if preview then
        -- The test roster previews geometry, HP and shields only.
        -- Do NOT synthesize fake 2m/51s effects or fictitious cooldowns:
        -- in the real game, only effects exposed by the live API may appear.
    else
        local function append(names,kind,mark)
            for _,name in ipairs(names) do
                -- Deduplicate effects selected in more than one category.
                local existing=false
                for _,v in ipairs(effectList) do if v.name==name then existing=true;break end end
                if not existing then
                    effectList[#effectList+1]={name=name,kind=kind,mark=mark,
                        texture=effects[name] and effects[name].texture,
                        remainingMs=HUD.buffTime(effects[name]),
                        stacks=effects[name] and (tonumber(effects[name].stacks) or 1) or 1}
                end
            end
        end
        append(matching(effects,settings.trackedBuffs,true),"buff","+")
        append(matching(effects,settings.trackedDebuffs,false),"debuff","-")
        -- Stable left-to-right order: earlier applied effect appears first.
        table.sort(effectList,function(a,b)
            local ao=effects[a.name] and effects[a.name].order or 0
            local bo=effects[b.name] and effects[b.name].order or 0
            if ao==bo then return a.name<b.name end
            return ao<bo
        end)
        local cds=m.id and HUD.casts[castCacheKey("party",m.id,m.name)] or {}
        for spell,c in pairs(cds) do
            if settings.cooldowns[spell] and c.remaining and c.remaining>0 then
                spells[#spells+1]={spell=spell,remaining=c.remaining,icon=c.icon,order=c.order or 0}
            end
        end
        table.sort(spells,function(a,b) return HUD.cooldownComesFirst("cooldowns",a.spell,b.spell,true) end)
    end
    row.frameFlashColor=nil
    for _,effect in ipairs(effectList) do
        local rule=getEffectFlashRule(effect,"ally")
        if rule and rule.frameBlink then row.frameFlashColor=rule.color;break end
    end
    -- Cache original visual colours for a fast 100ms flash without redrawing HP.
    row.baseFrameColor=finalFrameColor
    row.baseInsideColor=alert and settings.alertColor or (settings.colorMode=="class" and classColor or "#B86A41")
    row.baseHpColor=alert and settings.alertColor or (settings.colorMode=="class" and classColor or settings.hpColor)
    -- The two effect containers share the HP bar. Never shrink the icon
    -- step to 8px when too many effects are selected: clipping the excess
    -- is preferable to unreadable overlapping artwork/stacks/timers.
    local buffPx=partyBuffSize()
    local buffGap=settings.partyBuffIconGap
    local capacity=math.max(0,math.floor((row.barW-8+buffGap)/(buffPx+buffGap)))
    local visibleBuffSlots=math.min(row.buffSlots,#effectList,capacity)
    local visibleCooldowns=partyCooldownsVisible() and math.min(#spells,HUD.MAX_CAST_ICONS) or 0
    if #row.buffIcons<visibleBuffSlots or #row.cds<visibleCooldowns then
        HUD.ensurePartySlots(row,visibleBuffSlots,visibleCooldowns)
    end
    local sideTotals={}
    local sides={}
    local hasTop,hasBottom=false,false
    for i=1,visibleBuffSlots do
        local side=effectSide(effectList[i])
        sides[i]=side
        sideTotals[side]=(sideTotals[side] or 0)+1
        if HUD.effectPositions[side].top then hasTop=true else hasBottom=true end
    end
    if hasTop and hasBottom then
        buffPx=math.min(buffPx,math.floor((row.hpH-3)/2))
    end
    local placed={}
    for i,v in ipairs(row.buffIcons) do
        local e=i<=visibleBuffSlots and effectList[i] or nil
        if e then
            local side=sides[i]
            placed[side]=(placed[side] or 0)+1
            placeEffectIcon(row,v,placed[side],side,sideTotals[side],buffPx)
            -- Real spell artwork stays full-size, without the opaque dark tile.
            local tex=e.texture -- actual game texture; no class-icon stand-ins
            if tex then
                HUD.tint(v.icon,{r=1,g=1,b=1,a=1})
                if not HUD.texture(v.icon,tex) then tex=nil end
            end
            v.expiresAtMs=e.remainingMs and (HUD.clockMs+math.max(0,e.remainingMs)) or nil
            v.hasArtwork=(tex~=nil)
            local remaining=formatEffectTime(e.remainingMs,partyBuffSize())
            v.lastTimerText=remaining or (tex and "" or "?")
            setTxt(v.txt,v.lastTimerText)
            if not tex then
                HUD.tint(v.back,{r=.94,g=.68,b=.20,a=.62})
            end
            HUD.show(v.back,tex==nil)
            HUD.show(v.icon,tex~=nil)
            HUD.show(v.timeBg,false) -- outlined white timer directly on artwork
            HUD.show(v.txt,remaining~=nil or tex==nil)
            local stacks=tonumber(e.stacks) or 1
            setTxt(v.stack,stacks>1 and tostring(math.floor(stacks)) or "")
            HUD.show(v.stack,stacks>1)
        else
            v.expiresAtMs=nil;v.lastTimerText=nil;v.hasArtwork=false
            HUD.show(v.back,false);HUD.show(v.icon,false);HUD.show(v.timeBg,false);HUD.show(v.txt,false);HUD.show(v.stack,false)
        end
        local rule=e and getEffectFlashRule(e)
        v.flashEnabled=(rule~=nil and rule.enabled==true)
        local active=v.flashEnabled and flashPhaseFor("ally")
        if active then
            local fc=color(rule.color)
            local soft={r=fc.r,g=fc.g,b=fc.b,a=.24}
            HUD.tint(v.flashTint,soft)
            for _,border in ipairs({v.flashTop,v.flashBottom,v.flashLeft,v.flashRight}) do
                HUD.tint(border,fc)
            end
        end
        HUD.show(v.flashTint,active)
        HUD.show(v.flashTop,active);HUD.show(v.flashBottom,active)
        HUD.show(v.flashLeft,active);HUD.show(v.flashRight,active)
    end
    if row.frameFlashColor and flashPhaseFor("ally") then
        HUD.tint(row.root,color(row.frameFlashColor))
        HUD.tint(row.inside,colorDark(row.frameFlashColor))
        HUD.tint(row.accent,color(row.frameFlashColor))
        HUD.tint(row.hpFill,color(row.frameFlashColor))
    end
    local leftCount,bottomCount=0,0
    for i=1,visibleCooldowns do
        local side=HUD.cooldownSide("cooldowns",spells[i].spell)
        if side=="left" then leftCount=leftCount+1
        elseif side=="bottom" then bottomCount=bottomCount+1 end
    end
    local placedLeft,placedRight,placedBottom=0,0,0
    local size=row.cdSize
    local step=size+settings.partyCooldownIconGap
    local bottomStep=math.min(step,math.floor(math.max(8,row.barW-size-6)/math.max(1,bottomCount-1)))
    for i,v in ipairs(row.cds) do
        local c=i<=visibleCooldowns and spells[i] or nil
        if c then
            local side=HUD.cooldownSide("cooldowns",c.spell)
            local x,y
            y=row.cooldownY+math.max(0,math.floor((row.currentFrameH-size)/2))
            if side=="left" then
                x=row.cooldownX-8-size-(leftCount-1-placedLeft)*step
                placedLeft=placedLeft+1
            elseif side=="right" then
                x=row.cooldownX+row.cooldownWidth+6+placedRight*step
                placedRight=placedRight+1
            else
                x=row.cooldownX+row.barX+row.barW-4-size-(bottomCount-1-placedBottom)*bottomStep
                y=row.cooldownY+row.cdY
                placedBottom=placedBottom+1
            end
            pos(v.back,x,y,size,size)
            pos(v.icon,x+1,y+1,math.max(8,size-2),math.max(8,size-2))
            pos(v.txt,x,y,size,size)
            -- Game spell texture + bright untinted icon; warm fallback if the game has no icon.
            local loaded=HUD.texture(v.icon,c.icon)
            HUD.tint(v.icon,{r=1,g=1,b=1,a=1})
            HUD.tint(v.back,loaded and {r=.18,g=.17,b=.22,a=1}
                or {r=.92,g=.50,b=.15,a=1})
            setTxt(v.txt,tostring(math.ceil(c.remaining)).."с")
            HUD.show(v.back,true);HUD.show(v.icon,loaded);HUD.show(v.txt,true)
        else
            HUD.show(v.back,false);HUD.show(v.icon,false);HUD.show(v.txt,false)
        end
    end
end

-- Update only the small duration labels every 100ms, not the whole roster.
-- Deadlines are refreshed when a buff event or the regular snapshot arrives.
local function refreshEffectTimers()
    for _,row in ipairs(HUD.enemyRosterRows or {}) do
        for _,slot in ipairs(row.diminishing or {}) do
            if slot.expiresAtMs and slot.time then
                local remaining=slot.expiresAtMs-HUD.clockMs
                local text=formatDiminishingRemaining(remaining,slot.approximate)
                if text~=slot.lastTimeText then
                    slot.lastTimeText=text
                    setTxt(slot.time,text)
                    HUD.show(slot.time,settings.drShowTimers and slot.drActive==true and settings.overviewShowDiminishing==true and text~="")
                end
            end
            -- Flash ONLY fully immune DR (stage 3); stage 1/2 remain steady.
            -- Timer stays visible even while the icon itself is blinking.
            if slot.drActive and slot.drLevel==3 and settings.overviewShowDiminishing==true then
                local showIcon=not settings.drBlink or diminishingBlinkVisible(HUD.clockMs)
                HUD.show(slot.icon,showIcon)
                HUD.show(slot.txt,showIcon)
            end
        end
        for _,slot in ipairs(row.effects or {}) do
            if slot.expiresAtMs then
                local ms=math.max(0,slot.expiresAtMs-HUD.clockMs)
                local shown=formatEffectTime(ms) or ""
                if shown~=slot.lastTimerText then
                    slot.lastTimerText=shown
                    setTxt(slot.timer,shown)
                    HUD.show(slot.timer,shown~="")
                end
            end
        end
    end
    for _,row in ipairs(HUD.rows) do
        for _,slot in ipairs(row.buffIcons or {}) do
            if slot.expiresAtMs then
                local ms=math.max(0,slot.expiresAtMs-HUD.clockMs)
                local shown=formatEffectTime(ms,partyBuffSize()) or ""
                if shown~=slot.lastTimerText then
                    setTxt(slot.txt,shown)
                    slot.lastTimerText=shown
                    HUD.show(slot.txt,shown~="" or not slot.hasArtwork)
                end
            end
        end
    end
end

-- Flash-only repaint: no expensive group update on every 100 ms tick.
local function refreshFlashVisibility()
    for _,row in ipairs(HUD.rows) do
        if settings.showGroup and row.currentlyVisible and row.frameFlashColor then
            local flash=flashPhaseFor("ally")
            local hex=flash and row.frameFlashColor or row.baseFrameColor
            HUD.tint(row.root,flash and color(row.frameFlashColor) or HUD.raidBorder)
            HUD.tint(row.inside,flash and colorDark(row.frameFlashColor) or HUD.raidInside)
            if hex then HUD.tint(row.accent,color(hex)) end
            if row.baseHpColor then HUD.tint(row.hpFill,color(flash and row.frameFlashColor or row.baseHpColor)) end
        end
        for _,slot in ipairs(row.buffIcons or {}) do
            if row.currentlyVisible and slot.flashEnabled then
                local active=flashPhaseFor("ally")
                HUD.show(slot.flashTint,active)
                HUD.show(slot.flashTop,active);HUD.show(slot.flashBottom,active)
                HUD.show(slot.flashLeft,active);HUD.show(slot.flashRight,active)
            end
        end
    end
    for _,row in ipairs(HUD.enemyRosterRows or {}) do
        if row.drVisible and row.bg:IsVisibleEx() then
            local overviewPhase=flashPhaseFor(row.flashScope or "enemy")
            if row.frameFlashColor then
                HUD.tint(row.bg,overviewPhase and color(row.frameFlashColor) or row.baseColor)
                HUD.tint(row.hpFill,overviewPhase and color(row.frameFlashColor) or row.baseHpColor or color(settings.hpColor))
            end
            for _,slot in ipairs(row.effects) do
                if slot.flashEnabled then HUD.show(slot.flash,overviewPhase) end
            end
        end
    end
end

-- Merge combat notifications before touching game widgets.
local function refreshPartyUnit(id,onlyVital)
    local member=HUD.byId[id]
    if not member then return end
    for index,m in ipairs(HUD.roster) do
        local row=HUD.rows[index]
        if m.id==id and row and row.currentlyVisible then updateRow(row,member,onlyVital) end
    end
end

local dirtyParty={}
HUD.dirtyOverview={}
local function queueCombatRefresh(id,onlyVital,party,overview)
    party=party and settings.showGroup and not settings.groupCollapsed
    overview=overview and HUD.overviewById and HUD.overviewById[id]
    if HUD.fastTimerRunning then
        -- A buff change wins over health-only work in the same frame.
        if party then dirtyParty[id]=onlyVital and dirtyParty[id]~=false end
        if overview then HUD.dirtyOverview[id]=onlyVital and HUD.dirtyOverview[id]~=false end
        return
    end
    if party then refreshPartyUnit(id,onlyVital) end
    if overview and not inPreviewMode() and HUD.refreshOverviewUnit(id,onlyVital) then positionOverviewDR() end
end

local function flushCombatRefresh()
    local preview=inPreviewMode()
    local reposition=false
    for id,onlyVital in pairs(HUD.dirtyOverview) do
        HUD.dirtyOverview[id]=nil
        if not preview and HUD.refreshOverviewUnit(id,onlyVital) then reposition=true end
    end
    if reposition then positionOverviewDR() end
    for id,onlyVital in pairs(dirtyParty) do
        dirtyParty[id]=nil
        if not preview and settings.showGroup and not settings.groupCollapsed then refreshPartyUnit(id,onlyVital) end
    end
end

local function onFlashTimerStep(p)
    -- Only respond to the animation sequence started by our own invisible timer.
    if not HUD.flashTimer or type(p)~="table" or p.wtOwner~=HUD.flashTimer then return end
    if p.effectType and ET_FADE and p.effectType~=ET_FADE then return end
    HUD.flashTicks=HUD.flashTicks+1
    HUD.clockMs=HUD.clockMs+100
    HUD.fastTimerRunning=true
    HUD.timerProgress=true
    if HUD.worldDirty then HUD.refreshWorld() end
    if HUD.itemsDirty and settings.itemOverlayEnabled then HUD.refreshItemOverlays() end
    if #HUD.noticeQueue>0 then HUD.expireNotices() end
    if settings.screenEnabled then
        if HUD.screenDirty then HUD.drawScreenBuffs()
        else
            for _,frame in pairs(HUD.screenFrames) do
                for j=1,frame.activeCount or 0 do HUD.animateScreenSlot(frame.slots[j]) end
            end
        end
    end
    -- The toolbar is parented to the HUD; no position syncing on drag.
    refreshEffectTimers()
    pulseTargetMark()
    flushCombatRefresh()
    -- Different panels can blink at different user-selected periods.
    local phasesChanged=false
    HUD.flashPhases=HUD.flashPhases or {}
    for _,scope in ipairs({"ally","enemy","viewally","mob"}) do
        local phase=flashPhaseFor(scope)
        if HUD.flashPhases[scope]~=phase then
            HUD.flashPhases[scope]=phase
            phasesChanged=true
        end
    end
    HUD.blinkPhase=HUD.flashPhases.ally
    if phasesChanged then refreshFlashVisibility() end
end

local function startFlashTimer()
    if not HUD.flashTimer then return end
    local ok=pcall(function()
        HUD.flashTimer:PlayFadeEffectSequence({
            {1,1,100,EA_MONOTONOUS_INCREASE},
            cycled=true,
            sendStepEvent=true,
            eventLabel="AllodsPartyHUD_Flash100ms"
        })
    end)
    HUD.fastTimerRunning=ok
end

local function drawRoster()
    if not HUD.groupFrame then return end
    -- Do not fight LibDnD's temporary dragged row coordinates on a timer tick.
    if not HUD.raidReordering and DnD and DnD.Dragging and
       DnD.Widgets and DnD.Widgets[DnD.Dragging] and
       DnD.Widgets[DnD.Dragging].isPartyMember then return end
    HUD.rosterStage="read group"
    local preview=inPreviewMode()
    if not preview then syncRoster() end
    if not settings.showGroup then return end
    local raidMode=preview or HUD.isRaid==true
    HUD.rosterStage="raid buttons"
    local show1=settings.raidShow1~=false
    local show2=settings.raidShow2~=false
    -- Button visibility and text are refreshed after reading the real
    -- roster: a normal two-person party now uses the buttons too.

    local previewSplit=6
    local count=preview and (previewSplit*2) or #HUD.roster
    -- A normal party is ONE group regardless of its size (1..6).
    -- Never split party members into alternating columns. A second column
    -- exists only when the game reports members in a second raid subgroup.
    -- Use the real raidGroupIndex rather than saved display slots: custom
    -- raid order from a previous 6+6 must not turn a single party into 3+3.
    local hasSecondSubgroup=false
    if not preview and HUD.isRaid==true then
        for _,m in ipairs(HUD.roster) do
            if m.raidGroupIndex==2 then
                hasSecondSubgroup=true
                break
            end
        end
    end
    local columnMode=preview or (HUD.isRaid==true and hasSecondSubgroup)
    if HUD.raidButton1 and HUD.raidButton2 then
        HUD.show(HUD.raidButton1,columnMode)
        HUD.show(HUD.raidButton2,columnMode)
        if columnMode then
            HUD.variant(HUD.raidButton1,show1)
            HUD.variant(HUD.raidButton2,show2)
        end
    end
    local function displayGroup(i,m)
        if preview then return i>previewSplit and 2 or 1 end
        -- Ordinary parties and raids with only one populated subgroup
        -- always use the first column. Manual raid slots are retained for
        -- when a real second subgroup becomes available again.
        if not columnMode then return 1 end
        return m and (m.raidDisplayGroup or m.raidGroupIndex) or 1
    end
    local p1,p2=0,0
    for i=1,count do
        local m=preview and PREVIEW[i] or HUD.roster[i]
        if m then
            if displayGroup(i,m)==2 then p2=p2+1 else p1=p1+1 end
        end
    end
    -- Two visible columns always suppress cooldowns, as requested.
    HUD.doubleGroupActive=columnMode and show1 and show2 and p1>0 and p2>0
    if HUD.groupCollapse then HUD.variant(HUD.groupCollapse,settings.groupCollapsed) end
    if settings.groupCollapsed then
        for _,row in ipairs(HUD.rows) do
            row.currentlyVisible=false
            updateRow(row,nil) -- outside cooldowns are direct children of the frame
            if row.dragGrip then DnD.Enable(row.dragGrip,false) end
        end
        if HUD.emptyHint then HUD.emptyHint:Show(false) end
        setTxt(HUD.groupDragText,columnMode and (tostring(p1).." + "..tostring(p2)) or tostring(count))
        local place=HUD.groupFrame:GetPlacementPlain()
        HUD.doubleGroupActive=false
        HUD.compactRaidActive=false
        local collapsedW=partyColumnWidth()
        if place.sizeY~=28 or place.sizeX~=collapsedW then
            place.sizeY=28;place.sizeX=collapsedW
            HUD.groupFrame:SetPlacementPlain(place)
            reflowAll()
        end
        HUD.rosterStage=nil
        return
    end
    -- Large dual raids use smaller effect icons.
    HUD.compactRaidActive=HUD.doubleGroupActive and (preview or count>6)
    local shown1,shown2=0,0
    for i,row in ipairs(HUD.rows) do
        HUD.rosterStage="member "..tostring(i)
        local m=preview and PREVIEW[i] or HUD.roster[i]
        local half=displayGroup(i,m)
        if m and preview then m.preview=true end
        local display=m~=nil and (not columnMode or (half==1 and show1) or (half==2 and show2))
        row.currentlyVisible=display and true or false
        if row.dragGrip then
            local enableGrip=display and not preview and HUD.isRaid==true and settings.dragUnlocked==true
            DnD.Enable(row.dragGrip,enableGrip)
        end
        if display then
            -- The two raid subgroups each start at Y=0 (directly under header).
            -- Hiding one doesn't leave an empty area, it leaves one compact column.
            if half==2 and columnMode then
                shown2=shown2+1
                row.displayIndex=shown2
            else
                shown1=shown1+1
                row.displayIndex=shown1
            end
            row.displayColumn=(HUD.doubleGroupActive and half==2) and 1 or 0
            layoutRow(row)
            updateRow(row,m)
        else
            row.displayColumn=0
            updateRow(row,nil)
        end
    end
    if HUD.groupDragText then
        setTxt(HUD.groupDragText,columnMode and (tostring(p1).." + "..tostring(p2)) or tostring(count))
    end
    if HUD.emptyHint then HUD.emptyHint:Show(not preview and count==0) end
    local H=rowMetrics()
    local highest=columnMode and math.max(shown1,shown2) or shown1
    local total=math.max(28,28+H*highest-(highest>0 and settings.rowSpacing or 0))
    local columns=partyColumnsVisible(columnMode)
    local windowW=partyColumnWidth()*columns+RAID_COLUMN_GAP*(columns-1)
    HUD.rosterStage="window sizing"
    local p=HUD.groupFrame:GetPlacementPlain()
    local widthChanged=p.sizeX~=windowW
    if widthChanged or p.sizeY~=total then
        p.sizeX=windowW
        p.sizeY=total
        HUD.groupFrame:SetPlacementPlain(p)
    end
    -- Only reflow the toolbar if the column count/width actually changed.
    -- Most timer ticks only update HP/effects and shouldn't reposition 12 rows again.
    if widthChanged then reflowAll() end
    HUD.rosterStage=nil
end

-- Never start a CD for an unselected spell. Cooldowns for party members
-- are observational estimates; the game does not expose their action-bar timers.
local function hasCooldownRules()
    return (settings.showGroup and settings.showCooldowns and next(settings.cooldowns))
        or (settings.showEnemyRoster and (next(settings.overviewCooldowns) or next(settings.mobCooldowns)))
end

-- Damage and healing events repeat the same spell many times per second.
-- Index the saved assignments once, before doing any unit lookups.
function HUD.cooldownLookup(name)
    local lookup=HUD.cooldownIndex
    if not lookup then
        lookup={exact={},normalized={}}
        HUD.cooldownIndex=lookup
        for _,rules in ipairs({settings.cooldowns,settings.overviewCooldowns,settings.mobCooldowns}) do
            local index={}
            lookup[rules]=index
            for key,rule in pairs(rules) do
                local norm=HUD.Encyclopedia.NormalizeName(key)
                if norm and rule then
                    lookup.exact[key]=norm
                    lookup.normalized[norm]=true
                    index[norm]=key
                end
            end
        end
    end
    local norm=lookup.exact[name] or HUD.Encyclopedia.NormalizeName(name)
    if norm and lookup.normalized[norm] then return lookup,norm end
end
local function trackSelected(caster, selectedName, spellId, overrideIcon)
    if not caster or not selectedName then return end
    local lookup,normalized=HUD.cooldownLookup(selectedName)
    if not lookup then return end
    local member=HUD.byId[caster]
    local scope
    if member then
        scope="viewally"
    elseif not HUD.loadedUnit(caster) then
        return
    elseif safeCall(object.IsPlayer or unit.IsPlayer,caster)==true then
        scope=safeCall(object.IsEnemy,caster)==true and "enemy" or "viewally"
    else
        scope="mob"
    end
    local function findRule(rules)
        local key=rules[selectedName] and selectedName or lookup[rules] and lookup[rules][normalized]
        if key then return key,rules[key] end
    end
    local overviewKey=overviewCooldownKey(scope)
    local targetSpell,targetRule,partySpell,partyRule
    if settings.showEnemyRoster then targetSpell,targetRule=findRule(settings[overviewKey]) end
    if member and settings.showGroup and settings.showCooldowns then partySpell,partyRule=findRule(settings.cooldowns) end
    if not (targetRule or partyRule) then return end
    local name=(member and member.name) or clean(safeCall(object.GetName,caster))
    local icon=overrideIcon
    if not icon and spellLib and spellLib.GetIcon and spellId then
        icon=safeCall(spellLib.GetIcon,spellId)
    end
    local function record(cacheKey,spellName,rule)
        if not rule then return false end
        local existing=HUD.casts[cacheKey] and HUD.casts[cacheKey][spellName]
        if existing and (existing.remaining or 0)>2 then return false end
        local seconds=tonumber(rule)
        if rule=="auto" or rule==true then
            seconds=nil
            if spellLib and spellLib.GetCurrentValues and spellId then
                local values=safeCall(spellLib.GetCurrentValues,spellId)
                if type(values)=="table" then
                    local milliseconds=tonumber(values.predictedCooldown)
                    if milliseconds and milliseconds>0 then seconds=milliseconds/1000 end
                end
            end
        end
        -- If automatic duration is unavailable, do NOT invent a timer.
        if not seconds or seconds<=0 or seconds>3600 then return end
        HUD.casts[cacheKey]=HUD.casts[cacheKey] or {}
        HUD.castSequence=HUD.castSequence+1
        HUD.casts[cacheKey][spellName]={remaining=math.ceil(seconds),icon=icon,order=HUD.castSequence}
        return true
    end
    if name and name~="" then
        local targetRecorded=record(castCacheKey(overviewKey,caster,name),targetSpell,targetRule)
        local partyRecorded=member and record(castCacheKey("party",caster,name),partySpell,partyRule)
        local overviewVisible=settings.showEnemyRoster and not settings.overviewCollapsed
        queueCombatRefresh(caster,false,partyRecorded,targetRecorded and overviewVisible)
    end
end
local function watchSpell(caster,spellId)
    if not caster or not spellId or not spellLib or not hasCooldownRules() then return end
    local cache=HUD.spellWatch
    if not cache or cache.index~=HUD.cooldownIndex or cache.count>=512 then
        cache={index=HUD.cooldownIndex,count=0,names={}}
        HUD.spellWatch=cache
    end
    local name=cache.names[spellId]
    if name==nil then
        local info=safeCall(spellLib.GetDescription,spellId)
        if not info or not info.name then return end
        name=clean(info.name)
        if not HUD.cooldownLookup(name) then name=false end
        cache.index=HUD.cooldownIndex
        cache.count=cache.count+1
        cache.names[spellId]=name
    end
    if name then trackSelected(caster,name,spellId,nil) end
end
function HUD.flushCatalogEffects()
    if not HUD.catalogSavePending then return end
    saveCfg()
    HUD.catalogSavePending=nil
    if HUD.page=="Encyclopedia" and HUD.settingsReady and HUD.settingsFrame:IsVisibleEx() then
        HUD.encyclopediaJump=HUD.encyclopediaSelected~=nil
        HUD.renderEncyclopedia()
    end
end
function HUD.liveBuff(id)
    if not id or (object.IsValidBuff and not safeCall(object.IsValidBuff,id)) then return nil end
    return safeCall(object.GetBuffInfo,id)
end
local function buffCast(e)
    if not e or not e.buffId or not hasCooldownRules() then return end
    local info=HUD.liveBuff(e.buffId)
    if not info or not info.producer then return end
    local caster=info.producer.casterId
    local spellId=info.producer.spellId
    -- A rule can match the observed buff's name OR its producing spell.
    local buffName=clean(info.name)
    if HUD.cooldownLookup(buffName) then
        trackSelected(caster,buffName,spellId,info.texture)
    end
    if spellId then watchSpell(caster,spellId) end
end
local function damageCast(e)
    if e and e.spellId then watchSpell(e.sourceId or e.source,e.spellId) end
end
local function healCast(e)
    if e and not e.isLifeSteal then watchSpell(e.sourceId or e.healerId,e.spellId) end
end
function HUD.syncCooldownCombatEvents()
    if not HUD.modernCombatEvents or not common.EnablePersonalEvent or not common.DisablePersonalEvent then return end
    local wanted={}
    if hasCooldownRules() then
        if settings.showGroup and settings.showCooldowns and next(settings.cooldowns) then
            for id in pairs(HUD.byId) do wanted[id]=true end
            local own=safeCall(avatar.GetId)
            if own then wanted[own]=true end
        end
        if settings.showEnemyRoster and (next(settings.overviewCooldowns) or next(settings.mobCooldowns)) then
            for _,id in pairs(HUD.visibleUnits()) do
                if HUD.loadedUnit(id) then wanted[id]=true end
            end
        end
    end
    local active=HUD.cooldownCombatSubscriptions or {}
    HUD.cooldownCombatSubscriptions=active
    local events={"EVENT_UNIT_DAMAGE_RECEIVED","EVENT_UNIT_HEAL_RECEIVED"}
    for id in pairs(active) do
        if not wanted[id] then
            for _,event in ipairs(events) do safeCall(common.DisablePersonalEvent,event,id) end
            active[id]=nil
        end
    end
    for id in pairs(wanted) do
        if not active[id] then
            for _,event in ipairs(events) do safeCall(common.EnablePersonalEvent,event,id) end
            active[id]=true
        end
    end
end
HUD.screenIndex=1
HUD.screenPage=0
HUD.screenFrames={}
HUD.screenCooldowns={}
function HUD.screenForm(i)
    return settings.screenForms["form"..i] or {size=40,gap=4,columns=6}
end
-- Legacy assignment sections can predate panel layout data and rule ordering.
do
    local unordered,order={},0
    local stored=userMods.GetGlobalConfigSection(common.GetAddonName()) or {}
    -- Materialize the original default panels once, before advancing any IDs.
    for id=1,math.min(settings.screenFormCount,DEFAULT.screenFormCount) do
        settings.screenForms["form"..id]=HUD.screenForm(id)
    end
    for key,form in pairs(settings.screenForms) do
        if type(key)=="string" and key:match("^form%d+$") and type(form)=="table" and not form.deleted then
            form.size=math.max(1,tonumber(form.size) or 40)
            form.gap=tonumber(form.gap) or 4
            form.columns=math.max(1,math.floor(tonumber(form.columns) or 6))
            form.container=tonumber(form.container) or 1
        end
    end
    for key,rule in pairs(settings.screenBuffRules) do
        rule.order=tonumber(rule.order)
        if rule.order then order=math.max(order,rule.order) else unordered[#unordered+1]=key end
        local id=tonumber(rule.form)
        if id and id>=1 and id==math.floor(id) then
            rule.form=id
            if id>settings.screenFormCount and not settings.screenForms["form"..id] then
                -- Only old saves without a layout can recover the panel by its rule.
                -- With an explicit layout, reserve stale IDs so new panels start empty.
                if stored.screenFormCount==nil and settings.screenContainers>0 then
                    settings.screenForms["form"..id]=HUD.screenForm(id)
                else
                    settings.screenForms["form"..id]={deleted=true}
                end
            end
        end
    end
    table.sort(unordered,function(a,b) return tostring(a)<tostring(b) end)
    for i,key in ipairs(unordered) do settings.screenBuffRules[key].order=order+i end
end
-- Container numbers are presentation order. Form IDs must stay stable: rules,
-- live widgets and drag positions all refer to the same form number.
function HUD.reindexScreenTree(removedContainer)
    local forms=settings.screenForms
    local numbers,count={},0
    for c=1,settings.screenContainers do
        if c~=removedContainer and not forms["removed"..c] then
            count=count+1
            numbers[c]=count
        end
        forms["removed"..c]=nil
    end
    settings.screenContainers=count
    HUD.screenContainer=numbers[HUD.screenContainer]
    HUD.screenPanelNumbers={}
    HUD.screenPanelIds={}
    -- IDs may be sparse. Only visit active panels during combat.
    for key,form in pairs(forms) do
        local id=type(key)=="string" and tonumber(key:match("^form(%d+)$"))
        if id and id>0 and type(form)=="table" then
            if not form.deleted then
                settings.screenFormCount=math.max(settings.screenFormCount,id)
                local c=numbers[form.container or 1]
                if c then
                    form.container=c
                    HUD.screenPanelIds[#HUD.screenPanelIds+1]=id
                else
                    forms[key]={deleted=true}
                end
            end
        end
    end
    table.sort(HUD.screenPanelIds)
    for n,id in ipairs(HUD.screenPanelIds) do HUD.screenPanelNumbers[id]=n end
    for id,frame in pairs(HUD.screenFrames) do
        if not HUD.screenPanelNumbers[id] then
            frame.activeCount=0
            HUD.show(frame.root,false)
            DnD.Enable(frame.grip,false)
        end
    end
end
HUD.reindexScreenTree()
function HUD.animateScreenSlot(slot)
    local rule=slot.rule
    if not rule then return end
    local remaining=slot.untilMs and math.max(0,slot.untilMs-HUD.clockMs)
    local value=""
    if rule.timer and remaining then
        local decimals=rule.precision==3 or (rule.precision==2 and remaining<=1000)
        value=decimals and string.format("%.1f",remaining/1000) or tostring(math.ceil(remaining/1000))
    end
    setTxt(slot.time,value)
    HUD.show(slot.tint,rule.blink==true and math.floor(HUD.clockMs/math.max(1,rule.blinkMs or 300))%2==1)
end
HUD.filterLabels={
    {"Named","Название бафа"},{"OwnCaster","Наложен вами"},{"OtherCaster","Наложен другим персонажем"},
    {"Self","На вас"},{"TargetUnit","На вашей текущей цели"},{"AllyCaster","Источник — союзник"},{"EnemyCaster","Источник — противник"},
    {"AllyHost","Носитель — союзник"},{"EnemyHost","Носитель — противник"},{"Positive","Положительный эффект"},{"Negative","Отрицательный эффект"},
    {"Clean","Счищаемый эффект"},{"NoLimit","Без длительности"},{"Shorter","Проверять верхнюю границу"},{"Longer","Проверять нижнюю границу"},
    {"NonPlayer","На NPC, монстре или питомце"},{"Classes","Только выбранные классы"},
    {"BARD","Бард"},{"DRUID","Язычник"},{"ENGINEER","Инженер"},{"MAGE","Волшебник"},{"NECROMANCER","Некромант"},{"PALADIN","Храмовник"},
    {"PRIEST","Жрец"},{"PSIONIC","Мистик"},{"WARRIOR","Воин"},{"STALKER","Разведчик"},{"WARLOCK","Демонолог"},{"Recovery","Отсчитывать перезарядку"}}
function HUD.ruleFilters(rule)
    if rule.filters then return rule.filters end
    return {Named=true,Self=not rule.target,TargetUnit=rule.target,OwnCaster=rule.source==2,OtherCaster=rule.source==3,
        EnemyCaster=rule.source==4,AllyCaster=rule.source==5,AllyHost=rule.host==2,EnemyHost=rule.host==3,
        Positive=rule.kind==2,Negative=rule.kind==3,NoLimit=rule.infinite,NonPlayer=rule.npc,
        Shorter=rule.short~=nil,Longer=rule.long~=nil,Recovery=(rule.cooldown or 0)>0}
end
HUD.screenSeen={}
function HUD.drawScreenBuffs()
    HUD.screenDirty=false
    if not settings.screenEnabled then
        HUD.screenUnits=nil
        HUD.screenSeen={}
        HUD.syncPersonalEvents()
        for _,frame in pairs(HUD.screenFrames) do frame.activeCount=0;HUD.show(frame.root,false) end
        return
    end
    local lists={}
    for _,id in ipairs(HUD.screenPanelIds) do lists[id]={} end
    local snapshots,watched={},{}
    local preview=HUD.screenArrange and HUD.page=="ScreenBuffs" and HUD.settingsFrame and HUD.settingsFrame:IsVisibleEx()
    local own,target=safeCall(avatar.GetId),safeCall(avatar.GetTarget)
    local visible
    local seen={}
    local function inspect(id,e)
        seen[id]=seen[id] or {}
        local token=e.buffId or e.name
        local observed=seen[id][token] or (HUD.screenSeen[id] or {})[token]
        if not observed then
            local caster=e.producer and e.producer.casterId
            if caster and not safeCall(object.IsExist,caster) then caster=nil end
            local class=safeCall(unit.GetClass,id)
            observed={at=HUD.clockMs,caster=caster,friend=safeCall(object.IsFriend,id),enemy=safeCall(object.IsEnemy,id),
                casterFriend=caster and safeCall(object.IsFriend,caster),casterEnemy=not caster or safeCall(object.IsEnemy,caster),
                player=safeCall(unit.IsPlayer,id),class=str(type(class)=="table" and class.className or class or "UNKNOWN")}
        end
        seen[id][token]=observed
        return observed
    end
    for key,rule in pairs(settings.screenBuffRules) do
        local name=rule.name or key
        local filters=HUD.ruleFilters(rule)
        local id,effect,latest
        local function scan(owner)
            if not owner or (filters.Self and owner~=own) or (filters.TargetUnit and owner~=target) then return end
            if not snapshots[owner] then
                if HUD.loadedUnit(owner) then
                    watched[owner]=true
                    snapshots[owner]=getEffects(owner,settings.screenPreciseNames)
                else snapshots[owner]={} end
            end
            local function match(e)
                if not e then return end
                local o=inspect(owner,e)
                local sec=(e.durationMs or 0)/1000
                local g=e.groups or {}
                if (filters.OwnCaster and o.caster~=own) or (filters.OtherCaster and o.caster==own)
                    or (filters.EnemyCaster and not o.casterEnemy) or (filters.AllyCaster and not o.casterFriend)
                    or (filters.AllyHost and not o.friend) or (filters.EnemyHost and not o.enemy)
                    or (filters.Positive and e.positive~=true) or (filters.Negative and e.positive~=false)
                    or (filters.NonPlayer and o.player~=false) or (filters.Classes and (not o.player or not filters[o.class]))
                    or (filters.NoLimit and sec>0) or (filters.Shorter and sec>=(rule.short or 0))
                    or (filters.Longer and sec<=(rule.long or 0)) or (filters.Clean and not (g.magics or g.stackablemagics)) then return end
                if not latest or o.at>latest or (o.at==latest and tostring(e.buffId)>tostring(effect.buffId)) then id,effect,latest=owner,e,o.at end
            end
            if filters.Named then match(snapshots[owner][name]) else for _,e in pairs(snapshots[owner]) do match(e) end end
        end
        local active=lists[rule.form] and rule.enabled~=false and (preview or HUD.screenForm(rule.form).enabled~=false)
        if active then
            if filters.Self then scan(own) elseif filters.TargetUnit then scan(target)
            else
                visible=visible or HUD.visibleUnits()
                scan(own);scan(target)
                for _,owner in pairs(visible) do if owner~=own and owner~=target then scan(owner) end end
            end
        end
        local cd=HUD.screenCooldowns[key]
        if not active or not filters.Recovery or not rule.cooldown or rule.cooldown<=0 then
            HUD.screenCooldowns[key]=nil
        elseif effect then
            if not cd or cd.owner~=id or cd.buffId~=effect.buffId or not cd.present then
                cd={owner=id,buffId=effect.buffId,texture=effect.texture,expires=HUD.clockMs+rule.cooldown*1000}
                HUD.screenCooldowns[key]=cd
            end
            cd.present=true
        elseif cd and (not filters.TargetUnit or cd.owner==target) and cd.expires>HUD.clockMs then
            cd.present=false
            effect={remainingMs=cd.expires-HUD.clockMs,texture=cd.texture,cooling=true}
        else
            HUD.screenCooldowns[key]=nil
        end
        if active and (effect or preview) then
            table.insert(lists[rule.form],{name=effect and effect.name or name,owner=id,rule=rule,effect=effect or {texture=HUD.catalogTexture({name=name}),stacks=2,remainingMs=9000}})
        end
    end
    HUD.screenSeen=seen
    HUD.screenUnits=watched
    HUD.syncPersonalEvents()
    for _,i in ipairs(HUD.screenPanelIds) do
        local list=lists[i]
        local frame=HUD.screenFrames[i]
        if #list>0 or preview then
            if not frame then
                local root=panel(mainForm,"hud_ScreenForm"..i,350,180+((i-1)%6)*82,1,1,{r=0,g=0,b=0,a=0},"PnlSolidNC")
                local grip=button(root,"hud_ScreenGrip"..i,"",0,0,100,24)
                DnD.Init(root,grip,true,false)
                frame={root=root,grip=grip,slots={}}
                HUD.screenFrames[i]=frame
            end
            table.sort(list,function(a,b)
                return a.rule.order<b.rule.order
            end)
            local f=HUD.screenForm(i)
            local stride=f.size+f.gap
            local strideY=f.size+(f.gapY or f.gap)
            local top=preview and 26 or 0
            local w=math.max(preview and 100 or 1,math.min(#list,f.columns)*stride)
            local h=math.max(1,top+math.ceil(#list/f.columns)*strideY)
            local vertical=(f.direction or 1)>=3
            if vertical then w=math.max(preview and 100 or 1,math.ceil(#list/f.columns)*stride);h=math.max(1,top+math.min(#list,f.columns)*strideY) end
            setBtn(frame.grip,f.name or ("Панель "..HUD.screenPanelNumbers[i]))
            local place=frame.root:GetPlacementPlain()
            if place.sizeX~=w or place.sizeY~=h then place.sizeX=w;place.sizeY=h;frame.root:SetPlacementPlain(place) end
            HUD.show(frame.root,f.enabled~=false or preview==true)
            HUD.show(frame.grip,preview)
            DnD.Enable(frame.grip,preview==true)
            for j,item in ipairs(list) do
                local slot=frame.slots[j]
                if not slot then
                    local key="hud_ScreenSlot"..i.."_"..j
                    local base=panel(frame.root,key,0,0,1,1,HUD.settingsColors.surface,"PnlSolidNC")
                    slot={base=base,icon=make(base,"TM_Icon",key.."Art",0,0,1,1),tint=panel(base,key.."Tint",0,0,1,1,{r=1,g=1,b=1,a=.4},"PnlSolidNC"),time=label(base,key.."Time","",1,0,40,20),stack=label(base,key.."Stack","",1,20,40,20)}
                    for _,v in pairs(slot) do v:SetTransparentInput(true) end
                    frame.slots[j]=slot
                end
                local col,row=(j-1)%f.columns,math.floor((j-1)/f.columns)
                if f.direction==2 or f.direction==4 then col=math.min(#list,f.columns)-1-col end
                if vertical then col,row=row,col end
                local x,y=col*stride,top+row*strideY
                if slot.x~=x or slot.y~=y or slot.size~=f.size then
                    pos(slot.base,x,y,f.size,f.size)
                    pos(slot.icon,0,0,f.size,f.size)
                    pos(slot.stack,2,math.max(0,f.size-20),f.size-2,20)
                    pos(slot.time,1,0,f.size-2,20)
                    pos(slot.tint,0,0,f.size,f.size)
                    slot.x,slot.y,slot.size=x,y,f.size
                end
                local e=item.effect
                HUD.show(slot.icon,HUD.texture(slot.icon,e.texture))
                HUD.tint(slot.icon,{r=1,g=1,b=1,a=(e.cooling and (f.coolOpacity or 60) or (f.opacity or 100))/100})
                slot.rule=item.rule
                slot.untilMs=e.expires or (e.remainingMs and HUD.clockMs+e.remainingMs)
                HUD.tint(slot.tint,{r=(item.rule.red or 255)/255,g=(item.rule.green or 255)/255,b=(item.rule.blue or 255)/255,a=(item.rule.alpha or 40)/100})
                HUD.animateScreenSlot(slot)
                setTxt(slot.stack,item.rule.stacks and (e.stacks or 1)>1 and tostring(e.stacks) or (not e.texture and item.name:sub(1,3) or ""))
                HUD.show(slot.base,true)
            end
            frame.activeCount=#list
            for j=#list+1,#frame.slots do HUD.show(frame.slots[j].base,false) end
        elseif frame then frame.activeCount=0;HUD.show(frame.root,false) end
    end
end
function HUD.minimapEngine()
    local minimap=stateMainForm:GetChildUnchecked("Minimap",false)
    if minimap then
        for _,name in ipairs({"Circle","Square"}) do
            local shape=minimap:GetChildUnchecked(name,false)
            if shape and shape:IsVisibleEx() then return shape:GetChildUnchecked("MapEngine",true) end
        end
    end
    local overlay=stateMainForm:GetChildUnchecked("ContextOverlayMap",false)
    local main=overlay and overlay:GetChildUnchecked("MainPanel",false)
    if main and main:IsVisibleEx() then return main:GetChildUnchecked("MapTexture",true) end
end
-- Durations from the installed DominationBuffsWatcher track definitions, in seconds.
HUD.dominationTracks={
    Domination={["Дикая ярость"]=60, ["Регенерация"]=120},
    Domination02={["Знамя лидера"]=180},
    Domination03={["Дикая ярость"]=120, ["Ускорение"]=120},
    Domination05={["Протокол эффективности"]=45, ["Протокол распада"]=45, ["Протокол оптимизации"]=30},
    Domination06={["Дикая ярость"]=60, ["Ускорение"]=60},
}
function HUD.updateDominationMinimap(engine,zone,placement)
    local rows=HUD.dominationMapRows or {}
    HUD.dominationMapRows=rows
    if engine and HUD.dominationMapParent~=engine then
        for _,row in ipairs(rows) do safeCall(function() row.root:DestroyWidget() end) end
        rows={}
        HUD.dominationMapRows=rows
        HUD.dominationMapParent=engine
    end
    local zoneName=zone and zone.sysZoneName
    local rules=settings.minimapDomination and HUD.dominationTracks[zoneName]
    local map=zone and zone.zonesMapId
    if HUD.dominationMapZone~=zoneName or HUD.dominationMapId~=map or not settings.minimapDomination then
        HUD.dominationMapPoints={}
        HUD.dominationMapZone=zoneName
        HUD.dominationMapId=map
    end
    local points=HUD.dominationMapPoints or {}
    HUD.dominationMapPoints=points
    local count=0
    if rules then
        local now=tonumber(safeCall(function() return mission.GetPlayTimeMs() end)) or HUD.tick*1000
        local tracks=safeCall(function() return objects.GetTracks() end)
        if tracks then
            local seen={}
            for _,id in pairs(tracks) do
                local info=safeCall(function() return objects.GetTrackInfo(id) end)
                local name=info and clean(info.playerName)
                local seconds=name and rules[name]
                local point=seconds and info.position
                if point and point.posX and point.posY then
                    local key=name..":"..math.floor(point.posX+.5)..":"..math.floor(point.posY+.5)
                    local state=points[key]
                    if not state or state.track~=id or not state.present then
                        state={track=id,position=point,icon=info.image,untilMs=now+seconds*1000,name=name}
                        points[key]=state
                    end
                    state.present=true
                    seen[key]=true
                end
            end
            for key,point in pairs(points) do
                if not seen[key] then point.present=false end
                if not point.present and now>=point.untilMs then points[key]=nil end
            end
        end
        local geo=engine and map and safeCall(cartographer.GetMapGeodata,map)
        if geo and geo.width>0 and geo.height>0 then
            for _,point in pairs(points) do
                local x=(point.position.posX-geo.x)/geo.width
                local y=1-(point.position.posY-geo.y)/geo.height
                if x>=0 and x<=1 and y>=0 and y<=1 then
                    count=count+1
                    local row=rows[count]
                    if not row then
                        local root=panel(mainForm,"hud_DominationMapPoint"..count,0,0,110,24,{r=0,g=0,b=0,a=0})
                        if not safeCall(function() engine:AddChild(root);return true end) then
                            root:DestroyWidget()
                            count=count-1
                            break
                        end
                        root:SetTransparentInput(true)
                        row={root=root,icon=make(root,"TM_Icon","hud_DominationMapIcon"..count,0,1,20,20),
                            text=label(root,"hud_DominationMapTime"..count,"",22,0,88,22)}
                        row.icon:SetTransparentInput(true)
                        row.text:SetTransparentInput(true)
                        rows[count]=row
                    end
                    if point.icon and point.icon~=row.texture then
                        row.icon:SetBackgroundTexture(point.icon)
                        row.texture=point.icon
                    end
                    row.icon:Show(point.icon~=nil)
                    local remaining=math.max(0,math.ceil((point.untilMs-now)/1000))
                    setTxt(row.text,(point.icon and "" or point.name.." ")..remaining.."с")
                    pos(row.root,x*placement.sizeX-10,y*placement.sizeY-10)
                    row.root:Show(true)
                end
            end
        end
    end
    for i=count+1,#rows do safeCall(function() rows[i].root:Show(false) end) end
end
function HUD.updateMinimapAllies()
    local rows=HUD.minimapRows or {}
    HUD.minimapRows=rows
    local engine=(settings.minimapAllies or settings.minimapDomination) and safeCall(HUD.minimapEngine)
    local zone=(settings.minimapAllies or settings.minimapDomination) and safeCall(cartographer.GetCurrentZoneInfo)
    local placement=engine and engine:GetPlacementPlain()
    HUD.updateDominationMinimap(engine,zone,placement)
    if engine and engine~=HUD.minimapParent then
        for _,row in ipairs(rows) do safeCall(function() row.root:DestroyWidget() end) end
        rows={}
        HUD.minimapRows=rows
        HUD.minimapParent=engine
    end
    local count=0
    if engine and settings.minimapAllies then
        local map=zone and zone.zonesMapId
        local own=avatar.GetId()
        if map and placement.sizeX>0 and placement.sizeY>0 then
            for _,member in ipairs(roster()) do
                local id=member.id
                local point=id and id~=own and HUD.loadedUnit(id) and safeCall(object.GetPos,id)
                local geo=point and safeCall(cartographer.GetObjectGeodata,id,map)
                if geo and geo.width>0 and geo.height>0 then
                    local x=(point.posX-geo.x)/geo.width
                    local y=1-(point.posY-geo.y)/geo.height
                    if x>=0 and x<=1 and y>=0 and y<=1 then
                        count=count+1
                        local row=rows[count]
                        if not row then
                            local parent=panel(mainForm,"hud_MinimapAlly"..count,0,0,100,36,{r=0,g=0,b=0,a=0})
                            local attached=safeCall(function() engine:AddChild(parent);return true end)
                            if not attached then parent:DestroyWidget();count=count-1;break end
                            parent:SetTransparentInput(true)
                            row={root=parent,icon=make(parent,"TM_Icon","hud_MinimapAllyIcon"..count,41,16,18,18),
                                name=label(parent,"hud_MinimapAllyName"..count,"",0,0,100,17)}
                            row.icon:SetTransparentInput(true)
                            row.name:SetTransparentInput(true)
                            rows[count]=row
                        end
                        local class=safeCall(unit.GetClass,id)
                        local key=str(type(class)=="table" and class.className or class or member.className):upper()
                        local icon=classTextures[key] or classTextures.UNKNOWN
                        if icon and row.texture~=icon then row.icon:SetBackgroundTexture(icon);row.texture=icon end
                        row.icon:Show(icon~=nil)
                        setTxt(row.name,clean(member.name))
                        pos(row.root,x*placement.sizeX-50,y*placement.sizeY-25)
                        row.root:Show(true)
                    end
                end
            end
        end
    end
    for i=count+1,#rows do safeCall(function() rows[i].root:Show(false) end) end
end
HUD.itemOverlayFields={
    {key="level",text="Уровень предмета"},{key="binding",text="Привязка"},
    {key="time",text="Оставшееся время"},{key="upgrade",text="Процент улучшения"},
    {key="set",text="Набор Драконьего Облика"}
}
function HUD.itemOverlayChild(parent,name,recursive)
    return parent and safeCall(function() return parent:GetChildUnchecked(name,recursive or false) end)
end
function HUD.itemOverlayForm(addon,name)
    local form=safeCall(function() return common.GetAddonMainForm(addon) end)
    local panel=HUD.itemOverlayChild(form,name)
    HUD.watchItemOverlayWindow(panel)
    if panel and safeCall(function() return panel:IsVisibleEx() end) then return panel end
end
function HUD.watchItemOverlayWindow(window)
    if not window then return end
    local watched=HUD.itemOverlayWindows
    local key=window:GetInstanceId()
    if key and not watched[key] and safeCall(function() window:SetOnShowNotification(true);return true end) then
        watched[key]=window
    end
end
function HUD.itemOverlaySetName(id)
    local cached=HUD.setNames[id]
    if cached~=nil then return cached end
    local bonus=safeCall(itemLib.GetSetBonusInfo,id)
    if bonus then
        local name=bonus.hasSetBonus and clean(bonus.name)
        HUD.setNames[id]=(name and name~="") and name or false
        return HUD.setNames[id]
    end
end
function HUD.itemOverlaySetCounts(inventory)
    if settings.itemOverlayHidden.set then return end
    local names,counts={},{}
    for _,id in pairs(inventory) do
        if id and names[id]==nil then
            local name=HUD.itemOverlaySetName(id)
            names[id]=name or false
            if name then counts[name]=(counts[name] or 0)+1 end
        end
    end
    return {names=names,counts=counts}
end
-- Cache metadata for a short interval only. Timers, per-window set counts
-- and auction captions are independent even if a slot is reused.
function HUD.itemStaticInfo(id)
    local hidden=settings.itemOverlayHidden
    local values={}
    if not hidden.level then
        local level=safeCall(itemLib.GetLevel,id)
        if type(level)=="number" and level>=2 then values.level=tostring(math.floor(level)) end
    end
    if not hidden.binding then
        local binding=safeCall(itemLib.GetBindingInfo,id)
        if safeCall(itemLib.IsGuildItem,id) then values.binding={r=.83,g=.32,b=1,a=1}
        elseif binding and (binding.isBound or binding.binding~=nil and binding.binding==rawget(_G,"ITEM_BINDING_BIND_ON_PICKUP")) then values.binding={r=1,g=.23,b=.20,a=1}
        elseif binding and binding.binding~=nil and binding.binding~=ITEM_BINDING_BIND_NONE then values.binding={r=1,g=.70,b=.18,a=1} end
    end
    if not hidden.upgrade then
        local budgets=safeCall(itemLib.GetBudgets,id)
        if budgets then
            local offense=safeCall(function() return budgets[ENUM_FloatingBudgetType_OffenceBudget] end)
            local defense=safeCall(function() return budgets[ENUM_FloatingBudgetType_DefenceBudget] end)
            local main=safeCall(function() return budgets[ENUM_FloatingBudgetType_MainBudget] end)
            local amount=tonumber(offense) or tonumber(defense) or tonumber(main)
            if type(budgets)=="table" and (not amount or amount==0) then
                -- Prefer a populated budget over a zero placeholder.
                for _,v in pairs(budgets) do
                    if tonumber(v) and tonumber(v)>(amount or 0) then amount=tonumber(v) end
                end
            end
            if amount then values.upgrade=math.floor(amount+.5).."%" end
        end
    end
    return values
end
function HUD.paintItemOverlay(slot,id,seen,equipment,sets,auctionLine)
    if not slot or not id or not slot:IsVisibleEx() then return end
    local hidden=settings.itemOverlayHidden
    local data=HUD.itemData[id]
    if not data then
        data=HUD.itemStaticInfo(id)
        HUD.itemData[id]=data
    end
    local values={level=data.level,binding=data.binding,upgrade=data.upgrade}
    if not hidden.time then
        local temp=safeCall(itemLib.GetTemporaryInfo,id)
        if temp and type(temp.remainingMs)=="number" and temp.remainingMs>=0 then
            local seconds=temp.remainingMs/1000
            values.level=nil
            values.timeUrgent=seconds<86400
            if seconds>=86400 then values.time=math.ceil(seconds/86400).."д"
            elseif seconds>=3600 then values.time=math.ceil(seconds/3600).."ч"
            elseif seconds>=60 then values.time=math.ceil(seconds/60).."м"
            else values.time=math.ceil(seconds).."с" end
        end
    end
    if not hidden.set then
        local name
        if sets and sets.names[id]~=nil then name=sets.names[id]
        else name=HUD.itemOverlaySetName(id) end
        if name then
            local tail=name:match("([%wА-Яа-яЁё%-]+)[^%wА-Яа-яЁё]*$")
            values.set=tail or name
            if auctionLine then values.fullSet=name end
            local count=sets and sets.counts[name]
            if count then
                if count>=6 then values.setColor="0xff55ff55"
                elseif count>=2 then values.setColor="0xffffff35"
                else values.setColor="0xffff4545" end
            end
        end
    end
    if auctionLine and (values.fullSet or values.upgrade) then
        if safeCall(HUD.paintLotDetails,auctionLine,slot,values,seen) then
            values.upgrade,values.set,values.fullSet=nil,nil,nil
        end
    end
    if not next(values) then return end
    local rows=HUD.itemOverlaySlots
    local key=slot:GetInstanceId()
    if not key then return end
    local row=rows[key]
    if not row or not row.root:IsValid() then
        HUD.itemOverlaySerial=(HUD.itemOverlaySerial or 0)+1
        local name="hud_ItemOverlay"..HUD.itemOverlaySerial
        -- The native slot has a protected owner. Build the tree under our form first.
        local root=panel(mainForm,name,0,0,1,1,{r=0,g=0,b=0,a=0})
        root:SetTransparentInput(true)
        root:SetPriority(20)
        row={root=root,slot=slot,values={}}
        for _,field in ipairs(HUD.itemOverlayFields) do
            if field.key~="binding" then
                local template=(field.key=="level" or field.key=="time" or field.key=="upgrade") and "TM_TxtR" or "TM_TxtL"
                local text=make(root,template,name..field.key,0,0,1,16)
                text:SetTransparentInput(true)
                row[field.key]=text
            end
        end
        local outline={r=.08,g=.04,b=.05,a=1}
        row.level:SetFormat('<html fontname="AllodsFantasy" fontsize="14" color="0xffffffff" alignx="right" shadow="0" outline="1"><r name="value"/></html>')
        if row.level.SetFade then row.level:SetFade(.85) end
        row.upgrade:SetFormat('<html fontname="AllodsFantasy" fontsize="14" color="0xffffe778" alignx="left" shadow="0" outline="2"><r name="value"/></html>')
        row.binding=panel(root,name.."Lock",2,0,14,16,{r=0,g=0,b=0,a=0})
        local shackle=panel(row.binding,name.."Shackle",2,0,10,9,outline)
        local arch=panel(shackle,name.."ShackleLight",1,1,8,7,{r=.92,g=.87,b=.78,a=1})
        local hole=panel(arch,name.."ShackleHole",2,2,4,5,outline)
        local shell=panel(row.binding,name.."LockShell",0,7,14,9,outline)
        row.lockFill=panel(shell,name.."LockFill",1,1,12,7,{r=1,g=1,b=1,a=1})
        local keyhole=panel(row.lockFill,name.."Keyhole",5,1,2,5,outline)
        for _,widget in ipairs({row.binding,shackle,arch,hole,shell,row.lockFill,keyhole}) do
            widget:SetTransparentInput(true)
        end
        if not safeCall(function() slot:AddChild(root);return true end) then
            root:DestroyWidget()
            return
        end
        rows[key]=row
    end
    seen[key]=true
    -- Inspection cells can be auto-sized. The resource placement may say 0x0.
    local placement=safeCall(function() return slot:GetSmartPlacementPlain() end)
        or slot:GetPlacementPlain()
    local width,height=placement.sizeX or 0,placement.sizeY or 0
    if width<=0 then width=40 end
    if height<=0 then height=40 end
    width,height=math.max(24,width),math.max(24,height)
    local both=values.upgrade and values.set and true or false
    if row.width~=width or row.height~=height or row.both~=both then
        row.width,row.height,row.both=width,height,both
        pos(row.root,0,0,width,height)
        pos(row.level,2,1,width-4,16)
        pos(row.time,2,1,width-4,17)
        pos(row.binding,2,math.floor((height-16)/2),14,16)
        pos(row.set,2,height-16,width-4,14)
        -- Keep the set at the bottom when an item also supplies a percentage.
        pos(row.upgrade,2,math.max(0,height-18-(both and 14 or 0)),width-4,16)
    end
    for _,field in ipairs(HUD.itemOverlayFields) do
        local value=values[field.key]
        local previous=row.values[field.key]
        local colorChanged
        if field.key=="time" and value and values.timeUrgent~=row.values.timeUrgent then
            colorChanged=true
            local color=values.timeUrgent and "0xffff5555" or "0xffffffff"
            HUD.widgetCache(row.time).text=nil
            row.time:SetFormat('<html fontname="AllodsFantasy" fontsize="15" color="'..color..
                '" alignx="right" shadow="0" outline="2"><r name="value"/></html>')
        elseif field.key=="set" and value and (values.setColor or "0xffffffff")~=row.setColor then
            colorChanged=true
            row.setColor=values.setColor or "0xffffffff"
            HUD.widgetCache(row.set).text=nil
            row.set:SetFormat('<html fontname="AllodsFantasy" fontsize="12" color="'..row.setColor..
                '" alignx="left" shadow="0" outline="1"><r name="value"/></html>')
        end
        if not row.painted or colorChanged or value~=previous and (field.key~="binding" or not value or not previous
            or value.r~=previous.r or value.g~=previous.g or value.b~=previous.b) then
            row[field.key]:Show(value~=nil)
            if value then
                if field.key=="binding" then row.lockFill:SetBackgroundColor(value)
                else setTxt(row[field.key],value) end
            end
        end
    end
    row.values=values
    row.painted=true
    if not row.visible or not row.root:IsVisibleEx() then
        row.root:Show(true)
        row.visible=true
    end
    return values
end
function HUD.ritualContainer(preset)
    if preset==nil then return ITEM_CONT_EQUIPMENT_RITUAL end
    if preset==DUMMY_TYPE_SECONDARY then return ITEM_CONT_EQUIPMENT_RITUAL_1 end
    if preset==DUMMY_TYPE_TERTIARY then return ITEM_CONT_EQUIPMENT_RITUAL_2 end
    if preset==DUMMY_TYPE_QUATERNARY then return ITEM_CONT_EQUIPMENT_RITUAL_3 end
    return ITEM_CONT_EQUIPMENT_RITUAL
end
-- Complete a private snapshot before counting sets. A preset can be available
-- through individual slots even while its bulk list is empty.
function HUD.itemOverlayEquipment(slots,container,player)
    local source
    if player then source=safeCall(unit.GetEquipmentItemIds,player,container)
    else source=safeCall(containerLib.GetItems,container) end
    local inventory,visible={},{}
    for index,id in pairs(source or {}) do
        if id then inventory[index]=id end
    end
    for slot,index in pairs(slots) do
        local id=inventory[index]
        if not id then
            if player then id=safeCall(unit.GetEquipmentItemId,player,index,container)
            else id=safeCall(containerLib.GetItem,container,index) end
        end
        if id then
            inventory[index]=id
            visible[slot]=id
        end
    end
    -- Never mix the generic ritual set with a partially loaded preset.
    if not next(inventory) and container~=ITEM_CONT_EQUIPMENT and container~=ITEM_CONT_EQUIPMENT_RITUAL then
        return HUD.itemOverlayEquipment(slots,ITEM_CONT_EQUIPMENT_RITUAL,player)
    end
    return visible,inventory
end
function HUD.paintInspectedItemOverlays(seen)
    local child=HUD.itemOverlayChild
    local window=HUD.itemOverlayForm("InspectCharacter","MainPanel") or HUD.itemOverlayForm("InspectCharacter","Primary")
    if not window then return "" end
    if not safeCall(avatar.IsInspectAllowed) then return "В этом режиме игра запрещает аддонам осмотр." end
    local info=safeCall(avatar.GetInspectInfo)
    local player=info and info.playerId
    if not player and safeCall(avatar.IsTargetInspected) then player=safeCall(avatar.GetTarget) end
    if not player or not safeCall(object.IsExist,player) then return "Ожидание данных осмотра..." end
    local primary=child(window,"Primary",true) or window
    local equipment=child(primary,"EquipmentPanel",true) or child(window,"EquipmentPanel",true)
    if not equipment then return "Панель экипировки для осмотра не найдена." end
    local ritual=child(primary,"RitualPanel",true) or child(window,"RitualPanel",true)
    local variantButton=child(ritual,"Base",true) or child(ritual,"RitualButton",true)
        or child(window,"ToggleRitualButton",true) or child(window,"RitualButton",true)
        or child(equipment,"Base") or child(primary,"Base")
    local variant=variantButton and safeCall(function() return variantButton:GetVariant() end)
    local showingRitual=variant~=nil and variant~=0
    local container=ITEM_CONT_EQUIPMENT
    if showingRitual then
        container=HUD.ritualContainer(safeCall(unit.GetRitualActivePreset,player))
    end
    local slots={DRESS_SLOT_HELM,DRESS_SLOT_MANTLE,DRESS_SLOT_CLOAK,DRESS_SLOT_ARMOR,DRESS_SLOT_GLOVES,
        DRESS_SLOT_BELT,DRESS_SLOT_PANTS,DRESS_SLOT_BOOTS,DRESS_SLOT_EARRING2,DRESS_SLOT_EARRING1,
        DRESS_SLOT_NECKLACE,DRESS_SLOT_TABARD,DRESS_SLOT_SHIRT,DRESS_SLOT_BRACERS,DRESS_SLOT_RING1,
        DRESS_SLOT_RING2,DRESS_SLOT_MAINHAND,DRESS_SLOT_RANGED,DRESS_SLOT_OFFHAND,DRESS_SLOT_AMMO,
        DRESS_SLOT_DEATHINSURANCE,DRESS_SLOT_TRINKET,DRESS_SLOT_POWEREDLSWEAPON,
        DRESS_SLOT_ARTIFACT1,DRESS_SLOT_ARTIFACT2,DRESS_SLOT_ARTIFACT3}
    local cells={}
    for i=1,26 do
        local index=slots[i]
        if index~=nil and (not showingRitual or i<20 and i~=12 or i==22) then
            local slot=child(equipment,("EquipmentSlot%02d"):format(i),true)
            if slot and slot:IsVisibleEx() then cells[slot]=index end
        end
    end
    local visible,inventory=HUD.itemOverlayEquipment(cells,container,player)
    if not next(visible) then return "Игра пока не передала экипировку для осмотра." end
    local sets=showingRitual and HUD.itemOverlaySetCounts(inventory)
    local upgrades,bonuses=0,0
    for slot,id in pairs(visible) do
        local values=HUD.paintItemOverlay(slot,id,seen,true,sets)
        if values and values.upgrade then upgrades=upgrades+1 end
        if values and values.set then bonuses=bonuses+1 end
    end
    if showingRitual then
        if not settings.itemOverlayHidden.set then return "Осмотр ДО. Предметов с набором: "..bonuses end
    elseif not settings.itemOverlayHidden.upgrade then
        return "Осмотр экипировки. Предметов с процентом: "..upgrades
    end
    return ""
end
-- Native windows can rebuild or reuse cells while switching pages.
function HUD.paintBankItems(bank,seen)
    local child=HUD.itemOverlayChild
    local container=bank:GetName()=="DepositeBoxContainer" and bank or child(bank,"DepositeBoxContainer",true) or child(bank,"Container",true) or bank
    if not container then return end
    local inventory=safeCall(containerLib.GetItems,ITEM_CONT_DEPOSITE) or {}
    local count=safeCall(function() return container:GetElementCount() end) or 0
    local plates={}
    local function collect(parent)
        for _,w in ipairs(safeCall(function() return parent:GetNamedChildren() end) or {}) do
            local n=tonumber(w:GetName():match("Plate(%d+)$"))
            if n then plates[n]=w end
        end
    end
    collect(container)
    for i=1,count do
        local w=container:At(i)
        if w then
            local n=tonumber(w:GetName():match("Plate(%d+)$"))
            if n then plates[n]=w else collect(w) end
        end
    end
    local cols=0
    for _,plate in pairs(plates) do
        for _,w in ipairs(plate:GetNamedChildren()) do
            cols=math.max(cols,tonumber(w:GetName():match("^Slot(%d+)$")) or 0)
        end
        if cols>=12 then break end
    end
    if cols<12 then cols=12 end
    local first=plates[0] and 0 or 1
    for index,id in pairs(inventory) do
        if type(index)=="number" and id then
            local n=math.floor(index/cols)+first
            local plate=plates[n]
            if not plate then
                local suffix=("%02d"):format(n)
                plate=child(container,"SlotsPlate"..suffix,true) or child(container,"Plate"..suffix,true)
            end
            if plate then
                local slot=child(plate,("Slot%02d"):format(index%cols+1),true)
                HUD.paintItemOverlay(slot,id,seen)
            end
        end
    end
end
-- Keep the full set name out of the narrow icon. Fall back to the icon
-- while native auction rows are still being laid out.
function HUD.paintLotDetails(line,icon,values,seen)
    if not line.GetRealRect or not icon.GetRealRect then return end
    local r,i=line:GetRealRect(),icon:GetRealRect()
    if not r or not i then return end
    local screen=HUD.overlayScale
    local sx,sy=1,1
    if screen and screen.fullVirtualSizeX and screen.fullVirtualSizeY
        and (screen.realSizeX or 0)>0 and (screen.realSizeY or 0)>0 then
        sx,sy=screen.fullVirtualSizeX/screen.realSizeX,screen.fullVirtualSizeY/screen.realSizeY
    end
    local x=math.floor((i.x2-r.x1)*sx+.5)+8
    local y=math.floor((r.y2-r.y1)*sy+.5)-17
    local width=math.min(240,math.floor((r.x2-r.x1)*sx)-x-4)
    if x<0 or width<60 or y<30 then return end
    local key="lot_"..line:GetInstanceId()
    local row=HUD.itemOverlaySlots[key]
    if not row or not row.root:IsValid() then
        HUD.itemOverlaySerial=(HUD.itemOverlaySerial or 0)+1
        local root=make(mainForm,"TM_TxtL","hud_LotDetails"..HUD.itemOverlaySerial,x,y,width,16)
        root:SetTransparentInput(true)
        root:SetPriority(20)
        root:SetFormat('<html fontname="AllodsFantasy" fontsize="13" color="0xffffe778" alignx="left" shadow="0" outline="1"><r name="value"/></html>')
        if not pcall(function() line:AddChild(root) end) then root:DestroyWidget();return end
        row={root=root,slot=line}
        HUD.itemOverlaySlots[key]=row
    end
    local text=values.fullSet and values.upgrade and (values.upgrade.."   "..values.fullSet) or values.fullSet or values.upgrade
    if row.x~=x or row.y~=y or row.width~=width then
        pos(row.root,x,y,width,16)
        row.x,row.y,row.width=x,y,width
    end
    if row.text~=text then setTxt(row.root,text);row.text=text end
    if not row.visible or not row.root:IsVisibleEx() then row.root:Show(true) end
    row.visible=true
    seen[key]=true
    return true
end
function HUD.paintAuctionItems(window,seen)
    local child=HUD.itemOverlayChild
    local list=child(window,"List",true)
    if not list then return end
    HUD.watchItemOverlayWindow(list)
    if not list:IsVisibleEx() then return end
    local ids=safeCall(auction.GetAuctions) or {}
    local first=(child(list,"Line00") or child(list,"Line0")) and 0 or 1
    local count=list.GetElementCount and list:GetElementCount() or 0
    for i,lot in pairs(ids) do
        if type(i)=="number" then
            local line=child(list,("Line%02d"):format(i+first)) or child(list,"Line"..(i+first))
            if not line and i<count then line=list:At(i+1) end
            if line and line:IsVisibleEx() then
                local frame=child(line,"SlotFrame",true) or line
                local icon=child(frame,"Icon",true) or child(line,"Icon",true)
                local data=safeCall(auction.GetAuctionInfo,lot)
                HUD.paintItemOverlay(icon,data and data.itemId,seen,nil,nil,line)
            end
        end
    end
end
function HUD.paintTradeItems(window,seen)
    local child=HUD.itemOverlayChild
    local own=safeCall(avatar.GetId)
    for _,getter in ipairs({interaction.GetExchangeInviter,interaction.GetExchangeInvited}) do
        local data=safeCall(getter)
        if data and data.playerId then
            local frame=child(window,data.playerId==own and "UserFrame" or "CustomerFrame",true)
            local first=child(frame,"Plate00",true) and 0 or 1
            for index,id in pairs(data.items or {}) do
                local plate=child(frame,("Plate%02d"):format(index+first),true)
                HUD.paintItemOverlay(child(plate,"ItemIcon",true),id,seen)
            end
        end
    end
end
function HUD.paintVendorItems(window,seen)
    local child=HUD.itemOverlayChild
    local frame=child(window,"BackFrame",true)
    local tabs=child(window,"TabPanel",true)
    if not frame or not tabs then return end
    local getter
    for key,fn in pairs({TabTrade=avatar.GetVendorList,TabBuyback=avatar.GetVendorBuyback,TabPlayerTrade=avatar.GetSecondhandList}) do
        local tab=child(tabs,key,true)
        if tab and tab:GetVariant()==1 then getter=fn;break end
    end
    if not getter then return end
    local items=safeCall(getter) or {}
    local pageText=child(window,"CurrentPage",true)
    local page=pageText and tonumber(clean(safeCall(function() return pageText:GetWString() end) or ""):match("%d+"))
    local prev=child(window,"ActionLeft",true)
    if not page and prev and prev:IsEnabled() then return end
    local cells={}
    for i=1,100 do
        local plate=child(frame,("Plate%02d"):format(i),true)
        if not plate then break end
        cells[i]=plate
    end
    local offset=(math.max(1,page or 1)-1)*#cells+(items[0] and 0 or 1)
    for i,plate in ipairs(cells) do
        local data=items[offset+i-1]
        if data then HUD.paintItemOverlay(child(plate,"ItemIcon",true),data.id,seen) end
    end
end
function HUD.updateItemOverlays()
    if HUD.itemsDirty or not HUD.itemRefreshAt or HUD.tick>=HUD.itemRefreshAt or not settings.itemOverlayEnabled then
        HUD.itemData,HUD.setNames={},{}
        HUD.itemRefreshAt=HUD.tick+4
    end
    HUD.itemsDirty=false
    local rows=HUD.itemOverlaySlots or {}
    HUD.itemOverlaySlots=rows
    local watched=HUD.itemOverlayWindows or {}
    HUD.itemOverlayWindows=watched
    for key,window in pairs(watched) do
        if not safeCall(function() return window:IsValid() end) then watched[key]=nil end
    end
    local seen={}
    if settings.itemOverlayEnabled then
        local status=HUD.paintInspectedItemOverlays(seen)
        if HUD.inspectStatus~=status then
            HUD.inspectStatus=status
            setTxt(HUD.inspectLabel,status)
        end
        local child=HUD.itemOverlayChild
        local function items(container)
            return container and safeCall(containerLib.GetItems,container) or {}
        end
        local function grid(parent,inventory,offset,count,columns,linePrefix,slotPrefix,pad)
            if not parent or not count then return end
            for index=0,count-1 do
                local id=inventory[offset+index]
                if id then
                    local line=child(parent,linePrefix..("%02d"):format(math.floor(index/columns)+1))
                    local number=index%columns+1
                    local slot=child(line,slotPrefix..(pad and ("%02d"):format(number) or tostring(number)))
                    HUD.paintItemOverlay(slot,id,seen)
                end
            end
        end
        local bag=HUD.itemOverlayForm("ContextBag","Bag")
        if bag then
            local tabs=child(bag,"Tabs")
            local active
            for i=1,4 do
                local tab=child(tabs,"Tab0"..i)
                if tab and tab:GetVariant()==1 then active=i;break end
            end
            local offset,count=0,safeCall(avatar.InventoryGetBaseBagSlotCount)
            if active and active>1 then
                local pocket=safeCall(avatar.InventoryGetPocketInfo,active-2)
                offset,count=pocket and pocket.firstIndex,pocket and pocket.size
            end
            local inventory=items(ITEM_CONT_INVENTORY)
            if offset then grid(child(bag,"Area"),inventory,offset,count,6,"SlotLine","Item0") end
            local overflow=child(bag,"Overflow")
            HUD.watchItemOverlayWindow(overflow)
            if overflow and overflow:IsVisibleEx() then
                grid(overflow,items(ITEM_CONT_INVENTORY_OVERFLOW),0,12,6,"OverflowLine","Item0")
            end
        end
        local bank=HUD.itemOverlayForm("ContextDepositeBox","MainPanel")
        bank=bank or HUD.itemOverlayForm("ContextDepositeBox","DepositeBoxContainer")
        if bank then HUD.paintBankItems(bank,seen) end
        local auctionWindow=HUD.itemOverlayForm("ContextAuction","Main")
        if auctionWindow then
            HUD.overlayScale=safeCall(common.GetPosConverterParams)
            HUD.paintAuctionItems(auctionWindow,seen)
        end
        local trade=HUD.itemOverlayForm("ContextPlayerTrade","MainPanel") or HUD.itemOverlayForm("ContextPlayerTrade","Main")
        if trade then HUD.paintTradeItems(trade,seen) end
        local vendor=HUD.itemOverlayForm("ContextVendorTrade","ParentForm") or HUD.itemOverlayForm("ContextVendorTrade","MainPanel") or HUD.itemOverlayForm("ContextVendorTrade","Main")
        if vendor then HUD.paintVendorItems(vendor,seen) end
        local character=HUD.itemOverlayForm("ContextCharacter2","MainPanel")
        local equipment=child(character,"FrameEquipment")
        if equipment then
            local ritual=child(child(equipment,"RitualPanel"),"RitualButton")
            local variant=ritual and ritual:GetVariant() or 0
            local container=ITEM_CONT_EQUIPMENT
            if variant~=0 then
                container=HUD.ritualContainer(safeCall(avatar.GetRitualActivePreset))
            end
            local cells={}
            local slots={DRESS_SLOT_HELM,DRESS_SLOT_MANTLE,DRESS_SLOT_CLOAK,DRESS_SLOT_ARMOR,DRESS_SLOT_GLOVES,
                DRESS_SLOT_BELT,DRESS_SLOT_PANTS,DRESS_SLOT_BOOTS,DRESS_SLOT_DEATHINSURANCE,DRESS_SLOT_EARRING2,
                DRESS_SLOT_EARRING1,DRESS_SLOT_NECKLACE,DRESS_SLOT_TABARD,DRESS_SLOT_SHIRT,DRESS_SLOT_BRACERS,
                DRESS_SLOT_RING1,DRESS_SLOT_RING2,DRESS_SLOT_TRINKET,DRESS_SLOT_MAINHAND,DRESS_SLOT_RANGED,
                DRESS_SLOT_OFFHAND,DRESS_SLOT_AMMO,DRESS_SLOT_ARTIFACT1,DRESS_SLOT_ARTIFACT2,DRESS_SLOT_ARTIFACT3}
            local extra=child(equipment,"AdditionalSlots")
            for i=1,25 do
                local index=slots[i]
                if index~=nil and (variant==0 or i~=9 and i~=13 and i<22) then
                    local widget="Slot"..("%02d"):format(i)
                    local slot=child(equipment,widget) or child(extra,widget)
                    if slot and slot:IsVisibleEx() then cells[slot]=index end
                end
            end
            local visible,inventory=HUD.itemOverlayEquipment(cells,container)
            local sets=variant~=0 and HUD.itemOverlaySetCounts(inventory)
            for slot,id in pairs(visible) do
                HUD.paintItemOverlay(slot,id,seen,true,sets)
            end
        end
    end
    for key,row in pairs(rows) do
        if not safeCall(function() return row.slot:IsValid() and row.root:IsValid() end) then
            HUD.widgetState[row.root]=nil
            for _,field in ipairs(HUD.itemOverlayFields) do
                local w=row[field.key]
                if w then HUD.widgetState[w]=nil end
            end
            rows[key]=nil
        elseif row.visible and (not settings.itemOverlayEnabled or not seen[key]) then
            row.root:Show(false)
            row.visible=false
        end
    end
end
local function tick()
    HUD.tick=HUD.tick+1
    HUD.buffSnapshots={}
    if HUD.fastTimerRunning and HUD.timerProgress==false then
        -- Some clients accept PlayFadeEffectSequence without sending steps.
        HUD.fastTimerRunning=false
        flushCombatRefresh()
    end
    HUD.timerProgress=false
    HUD.worldList,HUD.inWorldBatch=nil,true
    if HUD.worldDirty then
        HUD.worldDirty=false
        if settings.noticeEnabled or HUD.soundWorld then HUD.syncNoticeUnits() end
    end
    for id,visited in pairs(HUD.buffVisited) do
        if HUD.tick-visited>3 then
            HUD.buffVisited[id],HUD.buffOrder[id],HUD.buffTimerCache[id]=nil,nil,nil
        end
    end
    if HUD.pendingPanelRestore then
        local message=HUD.finishPanelRestore(HUD.pendingPanelRestore,true)
        if HUD.page=="Builds" then
            setTxt(HUD.buildWidgets.status,message)
            HUD.renderPanelUndo()
        end
    end
    if settings.itemOverlayEnabled then HUD.refreshItemOverlays() end
    if settings.minimapAllies or settings.minimapDomination then safeCall(HUD.updateMinimapAllies) end
    HUD.syncCooldownCombatEvents()
    HUD.updateManualMarks()
    if HUD.raidRegistrationSent and HUD.tick-HUD.raidRegistrationSent>10 then
        HUD.raidRegistrationSent=nil
        HUD.raidRegistrationStatus("Игра не подтвердила выбранную роль.")
    end
    local statWidgets=HUD.statWidgets
    if statWidgets and statWidgets.quickNoticeUntil and HUD.tick>=statWidgets.quickNoticeUntil then
        statWidgets.quickNotice:Show(false)
        statWidgets.quickNoticeUntil=nil
    end
    local job=HUD.statRestore
    if job and HUD.tick>=job.deadline then
        HUD.statRestore=nil
        HUD.statNotice("Игра не подтвердила смену стата. Проверь предметы.")
    end
    HUD.syncNativeRaid()
    if not HUD.fastTimerRunning then HUD.clockMs=HUD.clockMs+1000 end
    if settings.screenEnabled then HUD.drawScreenBuffs() end
    HUD.flushCatalogEffects()
    -- renderEnemyRoster below handles DR alignment once, including after a drag.
    -- On clients without animation-step events, fall back to 1-second timer.
    if not HUD.fastTimerRunning then
        if #HUD.noticeQueue>0 then HUD.expireNotices() end
        HUD.flashTicks=HUD.flashTicks+10
        HUD.blinkPhase=flashPhaseFor("ally")
        refreshFlashVisibility()
    end
    for cacheKey,casts in pairs(HUD.casts) do
        for spell,cd in pairs(casts) do
            cd.remaining=(cd.remaining or 0)-1
            if cd.remaining<=0 then casts[spell]=nil end
        end
        if next(casts)==nil then HUD.casts[cacheKey]=nil end
    end
    -- Expire DR tracking for targets not seen for a minute.
    if HUD.tick%30==0 then
        for unitId,groups in pairs(HUD.diminishingTrack) do
            local recentlyObserved=false
            for _,record in pairs(groups) do
                if HUD.clockMs-(record.lastSeenMs or 0)<60000 then
                    recentlyObserved=true;break
                end
            end
            if not recentlyObserved then HUD.diminishingTrack[unitId]=nil end
        end
    end
    -- One UI module must never prevent the other panels from updating.
    for _,job in ipairs({
        {"roster",drawRoster},
        {"world_mark",refreshTargetMark},
        {"overview",renderEnemyRoster}
    }) do
        local ok,err=pcall(job[2])
        if not ok then
            local raw=tostring(err)
            local line=raw:match("Main%.lua:(%d+)")
            local reason=raw:match("Main%.lua:%d+:%s*(.+)") or raw
            local stage=(job[1]=="roster" and HUD.rosterStage) or job[1]
            HUD.lastError="timer/"..job[1].." ["..tostring(stage or "unknown").."] "..
                (line and ("L"..line..": ") or "")..reason
            if HUD.emptyHint then
                pcall(function()
                    setTxt(HUD.emptyHint,"HUD ERROR: "..HUD.lastError)
                    HUD.emptyHint:Show(true)
                end)
            end
            if HUD.errorDetail then
                pcall(function()
                    setTxt(HUD.errorDetail,"PartyHUD: "..HUD.lastError)
                    HUD.errorDetail:Show(true)
                end)
            end
        elseif job[1]=="roster" and HUD.errorDetail and
            not (HUD.lastError and HUD.lastError:match("^click/")) then
            HUD.errorDetail:Show(false)
        end
    end
    HUD.worldList,HUD.inWorldBatch=nil,false
end

-- GUI -------------------------------------------------------------------------
local function createRow(i)
    local r={idx=i}
    r.root=panel(HUD.groupFrame,"hud_Member"..i,2,2+(i-1)*settings.rowHeight,
        settings.frameWidth,settings.rowHeight-5,color(settings.frameColor))
    r.inside=panel(r.root,"hud_Inside"..i,2,2,settings.frameWidth-4,settings.rowHeight-9,COLORS.row)
    r.accent=panel(r.root,"hud_Accent"..i,0,0,2,settings.rowHeight-5,COLORS.row)
    r.classBg=panel(r.root,"hud_ClassBg"..i,4,4,30,35,COLORS.row)
    r.class=make(r.root,"TM_Icon","hud_Class"..i,7,8,25,24)
    r.partyArmorFallback=make(r.root,"IcoDef","hud_GroupArmorFallback"..i,6,3,17,17)
    r.partyArmorIcon=make(r.root,"TM_Icon","hud_GroupArmorIcon"..i,6,3,17,17)
    for _,w in ipairs({r.partyArmorFallback,r.partyArmorIcon}) do
        w:SetTransparentInput(true)
        w:Show(false)
    end
    r.hpBg=panel(r.root,"hud_HpBg"..i,41,19,350,24,COLORS.hidden)
    r.hpFill=panel(r.hpBg,"hud_HpFill"..i,0,0,0,24,color(settings.hpColor))
    r.invulnerabilityGlass=panel(r.hpBg,"hud_InvulnGlass"..i,0,0,0,24,HUD.INVULN_GLASS)
    pcall(function() r.invulnerabilityGlass:SetTransparentInput(true) end)
    r.invulnerabilityGlass:Show(false)
    r.shieldBg=panel(r.root,"hud_ShieldBg"..i,41,3,100,5,{r=0,g=0,b=0,a=0})
    r.shieldFill=panel(r.shieldBg,"hud_ShieldFill"..i,0,0,0,5,{r=0,g=1,b=1,a=1})
    r.shieldTxt=make(r.root,"APHShieldText","hud_ShieldText"..i,310,3,60,16)
    r.name=make(r.root,"TM_TxtL","hud_Name"..i,46,20,160,23)
    r.hpTxt=make(r.root,"TM_TxtR","hud_HP"..i,320,20,50,23)
    r.buffIcons={}
    r.cds={}
    -- Top-most transparent hit area: LMB selects ally in the game client.
    r.target=make(r.root,"TM_RowBtn","hud_Target"..i,0,0,settings.frameWidth,settings.rowHeight-5)
    -- The existing click layer doubles as the reorder surface when unlocked.
    r.dragGrip=r.target
    -- The outline stays above icons added to the pool after the first draw.
    r.selectedOutline=HUD.createInvulnerabilityOutline(r.root,"hud_RaidSelected"..i,
        {r=1,g=.79,b=.25,a=1})
    r.invulnerabilityOutline=HUD.createInvulnerabilityOutline(r.root,"hud_InvulnFrame"..i,
        {r=.52,g=.91,b=1,a=1})
    for _,edges in ipairs({r.selectedOutline,r.invulnerabilityOutline}) do
        for _,edge in pairs(edges or {}) do edge:SetPriority(4) end
    end
    layoutRow(r)
    r.root:Show(false)
    return r
end
-- One visible effects list; each entry still belongs to its original config table.
-- Combining the UI must never overwrite an existing buff with a same-named debuff.
local function getSelectedFlashItem(items)
    if HUD.page~="Effects" then return nil end
    if HUD.flashSelectedPage~=HUD.page or HUD.flashSelectedScope~=HUD.effectScope then
        HUD.flashSelectedName=nil
        HUD.flashSelectedKind=nil
        HUD.flashSelectedPage=HUD.page
        HUD.flashSelectedScope=HUD.effectScope
    end
    for _,item in ipairs(items or {}) do
        if item.name==HUD.flashSelectedName and item.kind==HUD.flashSelectedKind then return item end
    end
    local item=items and items[1] or nil
    HUD.flashSelectedName=item and item.name or nil
    HUD.flashSelectedKind=item and item.kind or nil
    return item
end
function HUD.effectAssignmentOrderKey()
    return HUD.settingsContext=="target" and HUD.audienceForMode(HUD.overviewEditMode) or "party"
end

local function pageItems()
    local result={}
    if HUD.page=="Effects" then
        local scope=HUD.effectScope or "ally"
        -- Each gear shows only effects belonging to its own profile.
        -- Keep effectCatalog for importing old APH1 codes, never as UI data.
        local names={}
        for _,def in ipairs({{"Buffs","buff"},{"Debuffs","debuff"}}) do
            local key=scopedEffectKey(def[1],scope)
            for name,enabled in pairs(settings[key] or {}) do
                if enabled and (HUD.settingsContext~="target" or HUD.Encyclopedia.EffectBinding(settings,name,HUD.audienceForMode(HUD.overviewEditMode),def[2])) then
                    local item=names[name]
                    if not item then
                        item={name=name,kind=def[2],page=def[1],extra=""}
                        names[name]=item
                    end
                    item[scope]=true
                end
            end
        end
        for _,item in pairs(names) do result[#result+1]=item end
        local order=settings.effectAssignmentOrder[HUD.effectAssignmentOrderKey()] or {}
        table.sort(result,function(a,b)
            local first,second=tonumber(order[a.name]) or 0,tonumber(order[b.name]) or 0
            if first~=second then return first<second end
            return a.name<b.name
        end)
        return result
    end
    local key=HUD.page=="Cooldowns" and profileCooldownKey() or HUD.page=="Alerts" and profileAlertsKey() or dataText[HUD.page]
    if not key then return result end
    for name,val in pairs(settings[key] or {}) do
        if val then
            local extra=""
            if HUD.page=="Cooldowns" then
                extra=(val=="auto" or val==true) and "  [АВТО]" or ("  ["..tostring(val).." с]")
            end
            result[#result+1]={name=name,extra=extra,page=HUD.page}
        end
    end
    if HUD.page=="Cooldowns" then
        table.sort(result,function(a,b) return HUD.cooldownComesFirst(key,a.name,b.name) end)
    else
        table.sort(result,function(a,b) return a.name<b.name end)
    end
    return result
end
-- Pixel-precise input limits, shared by the +/- controls and manual entry.
local SIZE_SPECS={
    PartyShield={key="partyShieldHeight",low=2,high=10},
    PartyClass={key="partyClassSize",low=10,high=48}, PartyArmor={key="partyArmorSize",low=10,high=48},
    Width={key="frameWidth",low=240,high=720},
    Height={key="rowHeight",low=58,high=120},
    Icon={key="iconSize",low=12,high=64},
    Buff={key="buffIconSize",low=12,high=72},
    BuffCount={key="buffIconCount",low=1,high=10},
    Gap={key="rowSpacing",low=0,high=60}
}
HUD.layoutEditor={
    PartyWidth={setting="frameWidth",caption="Ширина панели",low=240,high=720,step=5},
    PartyHeight={setting="rowHeight",caption="Высота строки",low=58,high=120,step=2},
    PartyBuff={setting="buffIconSize",caption="Размер иконок эффектов",low=12,high=72,step=1},
    PartyBuffGap={setting="partyBuffIconGap",caption="Отступ между эффектами",low=0,high=16,step=1},
    OverviewWidth={setting="overviewWidth",caption="Ширина панели",low=220,high=720,step=5},
    OverviewHeight={setting="overviewRowHeight",caption="Высота строки",low=24,high=80,step=2},
    OverviewBuff={setting="overviewBuffIconSize",caption="Размер иконок эффектов",low=12,high=56,step=1},
    OverviewBuffGap={setting="overviewBuffIconGap",caption="Отступ между эффектами",low=0,high=16,step=1}
}
HUD.layoutEditorKeys={"PartyWidth","PartyHeight","PartyBuff","PartyBuffGap",
    "OverviewWidth","OverviewHeight","OverviewBuff","OverviewBuffGap"}
local paintBlueCheck
-- Sidebar navigation is purely a different entry point into existing
-- settings pages. It does not clone or reinitialize any effect/CD profile.
HUD.sidebarSections={
    {key="general",text="Общее",context="global",pages={"Layout"}},
    {key="party",text="Рейд",context="party",pages={"General","Effects","Alerts","Cooldowns"}},
    {key="overview",text="Цели",context="target",pages={"Overview","Effects","Cooldowns","Filters","Alerts"}},
    {key="mark",text="Метка цели",context="global",pages={"TargetMark"}},
    {key="manualmarks",text="Ручные метки",context="global",pages={"ManualMarks"}},
    {key="minimap",text="Миникарта",context="global",pages={"Minimap"}},
    {key="items",text="Предметы",context="global",pages={"Items"}},
    {key="dr",text="Диминишинг",context="global",pages={"Diminishing"}},
    {key="encyclopedia",text="Список способностей",context="global",pages={"Encyclopedia"}},
    {key="accept",text="Автопринятие",context="global",pages={"Accept"}},
    {key="screen",text="Экранные бафы",context="global",pages={"ScreenBuffs"}},
    {key="builds",text="Билды",context="global",pages={"Builds"}},
    {key="stats",text="Характеристики",context="global",pages={"Stats"}},
    {key="pets",text="Выбор питомцев",context="global",pages={"Pets"}},
    {key="notices",text="Оповещения",context="global",pages={"Notices"}},
    {key="sounds",text="Звуки",context="global",pages={"Sounds"}},
    {key="share",text="Обмен",context="global",pages={"Share"}}
}
HUD.sidebarModuleSettings={
    pets="petBlockEnabled",
    party="showGroup", overview="showEnemyRoster", mark="showTargetMark",
    dr="overviewShowDiminishing", accept="autoAcceptEnabled", screen="screenEnabled",
    notices="noticeEnabled", sounds="soundModuleEnabled"
}
HUD.sectionsByKey={}
for _,entry in ipairs(HUD.sidebarSections) do HUD.sectionsByKey[entry.key]=entry end
HUD.selectedSidebar="general"
HUD.page="Layout"
HUD.overviewEditMode=settings.rosterMode
HUD.settingsColors={
    window={r=.068,g=.102,b=.141,a=.986}, sidebar={r=.048,g=.078,b=.112,a=1},
    surface={r=.095,g=.14,b=.183,a=1}, line={r=.25,g=.70,b=.64,a=1}
}
function HUD.selectSettingsPage(key,page)
    local entry=HUD.sectionsByKey[key]
    HUD.acceptEditing=nil
    HUD.selectedSidebar=key
    if key=="encyclopedia" and HUD.page~="Encyclopedia" then
        HUD.encyclopediaSelected=nil
        HUD.encyclopediaResetScroll=true
    end
    HUD.settingsContext=entry.context
    HUD.overviewEditMode=settings.rosterMode
    HUD.page=page or entry.pages[1]
    if entry.context=="target" and HUD.page=="Effects" then
        HUD.overviewEditMode=ROSTER_MODES[settings.targetEffectsTab]=="mob" and "mob" or "ally"
    end
    HUD.targetProfile=overviewProfile(HUD.overviewEditMode)
    HUD.effectScope=entry.context=="party" and "ally" or HUD.targetProfile
    HUD.cooldownScope=entry.context=="party" and "party" or "overview"
    HUD.listPage=0
    HUD.flashSelectedPage=nil
    HUD.flashSelectedName=nil
    HUD.flashHexDisplayedName=nil
    HUD.lastAlertHexScope=nil
    HUD.encyclopediaAddOpen=false
    HUD.assignmentPicker=nil
    HUD.targetFiltersLoaded=false
end
HUD.encyclopediaFilter="all"
HUD.encyclopediaSearch=""
function HUD.loadCatalogBookIcons()
    local icons={}
    local function remember(info,texture,kind,id)
        if info and info.name and texture then
            local name=HUD.Encyclopedia.PlainName(clean(info.name))
            if name then
                icons[name]=texture
                HUD.rememberIconSource(name,kind,id)
            end
        end
    end
    for _,id in pairs(safeCall(avatar.GetSpellBook) or {}) do
        remember(safeCall(spellLib and spellLib.GetDescription,id),safeCall(spellLib and spellLib.GetIcon,id),"spell",id)
    end
    for _,id in pairs(safeCall(avatar.GetAbilities) or {}) do
        local info=safeCall(avatar.GetAbilityInfo,id)
        remember(info,info and info.texture,"ability",id)
    end
    HUD.bookIcons=icons
end
function HUD.catalogTexture(item)
    if not HUD.bookIcons then HUD.loadCatalogBookIcons() end
    local function lookup(name)
        if not name then return end
        local live=HUD.effectTextureCache[name] or HUD.bookIcons[name]
        if live then return live end
        local cached=HUD.restoredCatalogIcons[name]
        if cached then return cached end
        local sources=settings.catalogIconSources[name]
        if type(sources)~="table" then return end
        local buff=sources.buff and safeCall(object.GetBuffInfo,sources.buff)
        local icon=(buff and buff.texture) or sources.texture
        if not icon and sources.spell then icon=safeCall(spellLib.GetIcon,sources.spell) end
        if not icon and sources.ability then
            local ability=safeCall(avatar.GetAbilityInfo,sources.ability)
            icon=ability and ability.texture
        end
        HUD.restoredCatalogIcons[name]=icon
        return icon
    end
    return lookup(item.iconName) or lookup(item.name)
end
function HUD.refreshBookIcons()
    HUD.spellWatch=nil
    HUD.bookIcons=nil
    if HUD.settingsFrame and HUD.settingsFrame:IsVisibleEx() then
        if HUD.page=="Encyclopedia" then HUD.renderEncyclopedia() end
        if HUD.assignmentPicker then HUD.renderAssignmentPicker() end
    end
end
function HUD.assignmentContext()
    if HUD.settingsContext=="party" then return "party","ally","cooldowns","Свой рейд" end
    local mode=HUD.overviewEditMode
    local caption=ROSTER_MODE_LABELS[mode]
    if (HUD.page=="Cooldowns" or HUD.page=="Effects") and mode~="mob" then caption="Игроки" end
    return HUD.audienceForMode(mode),overviewProfile(mode),profileCooldownKey(),caption
end
function HUD.renderAssignmentPicker()
    local w=HUD.widgets.assignmentPicker
    local state=HUD.assignmentPicker
    w.root:Show(state~=nil)
    if not state then return end
    local _,_,_,caption=HUD.assignmentContext()
    local assigned={}
    local catalog={}
    for name,entry in pairs(settings.encyclopediaEntries) do catalog[name]=entry end
    for _,item in ipairs(state.screen and {} or pageItems()) do
        assigned[item.name]=item
        if not catalog[item.name] then catalog[item.name]={kind=item.kind or "unknown"} end
    end
    local entries={}
    for _,item in ipairs(HUD.Encyclopedia.List({encyclopediaEntries=catalog},nil,state.query,"all")) do
        item.assignment=assigned[item.name]
        entries[#entries+1]=item
    end
    local count=math.max(1,math.ceil(#entries/#w.rows))
    state.page=math.max(1,math.min(state.page,count))
    setTxt(w.title,state.screen and "Выберите эффект из каталога" or caption.." / "..tabText[HUD.page])
    setTxt(w.count,tostring(state.page).."/"..count)
    w.empty:Show(#entries==0)
    for i,row in ipairs(w.rows) do
        local item=entries[(state.page-1)*#w.rows+i]
        row.item=item
        row.line:Show(item~=nil)
        if item then
            paintBlueCheck(row.check,item.assignment~=nil,true)
            setTxt(row.label,item.label)
            local icon=HUD.catalogTexture(item)
            HUD.show(row.icon,HUD.texture(row.icon,icon))
        end
    end
end
function HUD.toggleCatalogAssignment(item)
    if item.assignment then
        HUD.removeListedAssignment(item.assignment)
        return
    end
    local action,_,cdKey=HUD.assignmentContext()
    if HUD.page=="Cooldowns" or HUD.page=="Effects" then
        local order={}
        local listed=pageItems()
        for i,entry in ipairs(listed) do order[entry.name]=i end
        order[item.name]=#listed+1
        if HUD.page=="Cooldowns" then
            settings.cooldownOrder[cdKey]=order
        else
            settings.effectAssignmentOrder[HUD.effectAssignmentOrderKey()]=order
        end
    end
    if HUD.page=="Cooldowns" then
        settings[cdKey][item.name]="auto"
    elseif HUD.page=="Alerts" then
        settings[profileAlertsKey()][item.name]=true
    elseif HUD.page=="Effects" then
        HUD.Encyclopedia.Toggle(settings,item.name,action)
    end
end
function HUD.renderEncyclopedia()
    local w=HUD.widgets.encyclopedia
    local page=HUD.page=="Encyclopedia"
    w.root:Show(page)
    if not page then return end
    local list=HUD.Encyclopedia.List(settings,HUD.encyclopediaSeen,HUD.encyclopediaSearch,HUD.encyclopediaFilter)
    HUD.encyclopediaResults=list
    local active,activeIndex
    for i,item in ipairs(list) do
        if item.name==HUD.encyclopediaSelected then
            active,activeIndex=item,i
            break
        end
    end
    HUD.encyclopediaSelected=active and active.name or nil

    local listWidth=active and 214 or 574
    local widthChanged=w.listWidth~=listWidth
    local offset=w.scroll:GetContainerOffset()
    if widthChanged then
        w.listWidth=listWidth
        pos(w.list,0,0,listWidth,671)
        pos(w.scroll,7,101,listWidth-14,540)
        pos(w.search,7,51,listWidth-101,29)
        pos(w.clear,listWidth-88,51,81,29)
        pos(w.filter,listWidth-103,10,96,31)
        pos(w.addButton,7,10,active and 99 or 150,31)
    end
    setBtn(w.addButton,active and "+ Запись" or "+ Новая запись")
    setTxt(w.stats,"Записей: "..#list)
    setBtn(w.filter,HUD.encyclopediaFilter=="favorite" and "Избранное" or "Все")

    local oldCount=w.scroll:GetElementCount()
    for i=oldCount,#list+1,-1 do
        local row=w.rows[i]
        w.scroll:Remove(row.button)
        row.button:Show(false)
    end
    for i,item in ipairs(list) do
        local row=w.rows[i]
        if not row then
            local entry=button(w.list,"hud_EncyPick"..i,"",0,0,listWidth-30,32)
            local icon=make(entry,"TM_Icon","hud_EncyIcon",4,3,26,26)
            icon:SetTransparentInput(true)
            row={button=entry,icon=icon}
            w.rows[i]=row
        end
        if widthChanged or i>oldCount then pos(row.button,0,0,listWidth-30,32) end
        if i>oldCount then
            w.scroll:PushBack(row.button)
            row.button:Show(true)
        end
        local texture=HUD.catalogTexture(item)
        setBtn(row.button,short(item.label,active and 10 or 31))
        HUD.variant(row.button,i==activeIndex)
        HUD.show(row.icon,HUD.texture(row.icon,texture))
    end
    if widthChanged or oldCount~=#list then
        w.scroll:ForceReposition()
    end
    if HUD.encyclopediaResetScroll then
        w.scroll:SetContainerOffset(0)
        HUD.encyclopediaResetScroll=false
    elseif widthChanged or oldCount~=#list then
        w.scroll:SetContainerOffset(math.min(offset,w.scroll:GetMaxContainerOffset()))
    end
    if HUD.encyclopediaJump and activeIndex then
        w.scroll:EnsureVisible(w.rows[activeIndex].button)
    end
    HUD.encyclopediaJump=false
    w.details:Show(active~=nil)
    w.empty:Show(#list==0)
    w.modal:Show(HUD.encyclopediaAddOpen==true)
    if HUD.encyclopediaAddOpen then setTxt(w.addError,HUD.encyclopediaAddError or "") end
    setTxt(w.status,HUD.encyclopediaMessage or "")
    if not active then
        HUD.encyclopediaCardName=nil
        return
    end
    local meta=settings.encyclopediaEntries[active.name]
    if HUD.encyclopediaCardName~=active.name then
        w.alias:SetText(ws(meta.label or ""))
        w.iconName:SetText(ws(meta.iconName or ""))
        HUD.encyclopediaCardName=active.name
    end
    setTxt(w.name,active.name)
    setBtn(w.favorite,meta.favorite and "Избранное +" or "Избранное")
    local texture=HUD.catalogTexture(active)
    w.icon:Show(texture~=nil and pcall(function() w.icon:SetBackgroundTexture(texture) end))
end

HUD.soundNames={"Колокольчик","Сигнал","Магия","Пробитие","Ай, больно в ноге","Anime girl voice","Bonk","Engineer No","Есть пробитие","Faaah","Gay","Хуй","Короля не убить","Мяу 3","Падение трубы","Meow","Металлическая труба","Мяу котика","MLG Airhorn","Movie 1","На колени","New Project","Nyaa","Оу май","Пх","Прибыл Годжо Сатору","Roblox Bye","Крякалка","Тайминг s1mple","Vine Boom","Yippee","Z1trxks","Жёсткий пиу"}
HUD.soundIds={"Ding","Alert","Magic","UserMeow","UserSound1","UserSound2","UserSound3","UserSound4","UserSound5","UserSound6","UserSound7","UserSound8","UserSound9","UserSound10","UserSound11","UserSound12","UserSound13","UserSound14","UserSound15","UserSound16","UserSound17","UserSound18","UserSound19","UserSound20","UserSound22","UserSound23","UserSound24","UserSound25","UserSound26","UserSound27","UserSound28","UserSound29","UserSound30"}
HUD.soundEvents={"Начало каста","Начало своего КД","Появление эффекта"}
HUD.soundEventIndex=1
HUD.soundIndex=1
HUD.soundOffset=0
HUD.soundSides={"Все","Своя группа","Враги"}
HUD.soundSideIndex=1
function HUD.playCue(index)
    local id=HUD.soundIds[index]
    if not id or (common.IsSoundEnabled and not common.IsSoundEnabled()) then return false end
    HUD.soundCache=HUD.soundCache or {}
    local cue=HUD.soundCache[id]
    if not cue then
        local group=common.GetAddonRelatedSoundGroup("PartyCues",true)
        if not group or not group:HasSound(id) then return false end
        cue=safeCall(common.CreateSound,group:GetSound(id))
        if not cue then return false end
        HUD.soundCache[id]=cue
    end
    cue:Play()
    return true
end
function HUD.soundEvent(e,kind,ownCast)
    if not settings.soundModuleEnabled or not e or not next(settings.soundRules) then return end
    local name=e.name
    local caster=ownCast and safeCall(avatar.GetId) or e.id
    if kind==2 then
        if e.effect~=EFFECT_TYPE_COOLDOWN_STARTED then return end
        caster=safeCall(avatar.GetId)
        local desc=safeCall(spellLib.GetDescription,e.id)
        name=desc and desc.name
    elseif kind==3 then
        name=e.buffName
        if not name then
            local buff=HUD.liveBuff(e.buffId)
            name=buff and buff.name
        end
        caster=e.objectId
    end
    local key=name and HUD.Encyclopedia.NormalizeName(clean(name))
    local rule=key and settings.soundRules[key]
    if not rule or rule.event~=kind then return end
    local side=rule.side or 1
    if side~=1 then
        if not caster then return end
        local enemy=safeCall(object.IsEnemy,caster)
        if side==3 and enemy~=true then return end
        if side==2 and caster~=safeCall(avatar.GetId) then
            if enemy==true then return end
            local function contains(members,id)
                for _,m in pairs(members or {}) do if m.id==id then return true end end
                return false
            end
            local member=contains(safeCall(group.GetMembers),caster)
            if not member and safeCall(raid.IsExist) then
                local own=safeCall(avatar.GetId)
                for _,members in pairs(safeCall(raid.GetMembers) or {}) do
                    if contains(members,own) and contains(members,caster) then member=true;break end
                end
            end
            if not member then return end
        end
    end
    HUD.playCue(rule.sound)
end
HUD.buildClasses={"WARRIOR","PALADIN","STALKER","MAGE","PRIEST","NECROMANCER","DRUID","PSIONIC","BARD","ENGINEER","WARLOCK"}
function HUD.visitBuildCells(fn)
    local base=avatar.GetBaseTalentTableSize()
    local fields=avatar.GetFieldTalentTableSize()
    for field=-1,fields.fieldsCount-1 do
        local rows=field<0 and base.layersCount or fields.rowsCount
        local cols=field<0 and base.linesCount or fields.columnsCount
        for row=0,rows-1 do
            for col=0,cols-1 do
                local t
                if field<0 then t=avatar.GetBaseTalentInfo(row,col)
                else t=avatar.GetFieldTalentInfo(field,row,col) end
                if t and not t.isEmpty then fn("c"..(field+1).."_"..row.."_"..col,t,field,row,col) end
            end
        end
    end
end
function HUD.readNativeRaidOption(id,info)
    if type(options.SetOptionEnabled)=="function" then
        if info.dataType==UI_OPTION_DATA_BOOLEAN then
            local value=options.IsOptionEnabled(id)
            if type(value)=="boolean" then return value,"boolean" end
        elseif info.dataType==UI_OPTION_DATA_DISCRETE or info.dataType==UI_OPTION_DATA_DISCRETE_FLOAT then
            local index=options.GetOptionIndex(id)
            if index==0 or index==1 then return index==1,"index" end
        end
    elseif info.currentIndex==0 or info.currentIndex==1 then
        return info.currentIndex==1,"legacy"
    end
end
function HUD.writeNativeRaidOption(id,kind,value,page)
    if kind=="boolean" then options.SetOptionEnabled(id,value,true)
    elseif kind=="index" then options.SetOptionIndex(id,value and 1 or 0,true)
    else
        options.SetOptionCurrentIndex(id,value and 1 or 0)
        options.Apply(page)
    end
end
function HUD.prepareNativeRaidMode()
    if HUD.nativeRaidModePrepared then return end
    local ok,prepared=pcall(function()
        options.Update()
        local function prepare(id,info,page)
            local value,kind=HUD.readNativeRaidOption(id,info)
            if value==nil then return false end
            if not value then
                HUD.writeNativeRaidOption(id,kind,true,page)
                HUD.previousNativeRaidMode={id=id,page=page}
            end
            return true
        end
        local modern=type(options.SetOptionEnabled)=="function"
        if modern then
            local id="use_raid_for_group"
            local info=safeCall(options.GetOptionInfo,id)
            if type(info)=="table" and prepare(id,info) then return true end
        end
        local pages=options.GetPageIds()
        local page=pages and pages[3]
        if not page then return false end
        for _,groupId in pairs(options.GetGroupIds(page) or {}) do
            local blocks=options.GetBlockIds(groupId) or {}
            if modern then
                for _,block in pairs(blocks) do
                    for _,id in pairs(options.GetOptionIds(block) or {}) do
                        local info=options.GetOptionInfo(id)
                        local name=info and str(info.name):lower() or ""
                        local raidName=name:find("рейд",1,true) or name:find("Рейд",1,true)
                        local groupName=name:find("групп",1,true) or name:find("Групп",1,true)
                        if raidName and groupName and prepare(id,info) then return true end
                    end
                end
            else
                local ids=blocks[0] and options.GetOptionIds(blocks[0])
                local id=ids and ids[6]
                local info=id and options.GetOptionInfo(id)
                if info and prepare(id,info,page) then return true end
            end
        end
        return false
    end)
    HUD.nativeRaidModePrepared=ok and prepared
end
local nativeRaidWidgets={{"Raid","Raid"},{"Raid","Toolbar"},{"Plates","Party"},{"Buffs","Party"}}
function HUD.syncNativeRaid(restore)
    local hidden=HUD.hiddenNativeRaid or {}
    HUD.hiddenNativeRaid=hidden
    if restore or settings.showNativeRaid~=false then
        for widget in pairs(hidden) do
            if safeCall(function() return widget:IsValid() end) then
                safeCall(function() widget:Show(true) end)
            end
            hidden[widget]=nil
        end
        local previous=HUD.previousNativeRaidMode
        if previous then
            safeCall(function()
                options.Update()
                local value,kind=HUD.readNativeRaidOption(previous.id,options.GetOptionInfo(previous.id))
                if value then HUD.writeNativeRaidOption(previous.id,kind,false,previous.page) end
            end)
        end
        HUD.previousNativeRaidMode=nil
        HUD.nativeRaidModePrepared=nil
        return
    end
    HUD.prepareNativeRaidMode()
    for _,path in ipairs(nativeRaidWidgets) do
        local form=safeCall(function() return common.GetAddonMainForm(path[1]) end)
        local widget=form and safeCall(function() return form:GetChildChecked(path[2],false) end)
        if widget and safeCall(function() return widget:IsVisible() end) then
            if safeCall(function() widget:Show(false); return true end) then hidden[widget]=true end
        end
    end
end
function HUD.savedBuildRank(build,key)
    local rank=build.cells[key] or 0
    if not build.directRanks and key:match("^c0_") then
        rank=math.max(0,rank-1)
    end
    return rank
end
function HUD.buildPreviewCell(t,rank)
    local info=(t.ranks and (t.ranks[rank] or t.ranks[1])) or {}
    return {name=str(info.name),image=(t.replacement and t.replacement.image) or info.image}
end
function HUD.alloderBuildLink(class,build)
    local tags={DRUID="d",MAGE="m",NECROMANCER="n",PALADIN="t",PRIEST="p",PSIONIC="v",
        STALKER="s",WARRIOR="w",BARD="b",ENGINEER="e",WARLOCK="l"}
    local base=safeCall(avatar.GetBaseTalentTableSize)
    local fields=safeCall(avatar.GetFieldTalentTableSize)
    if not base or not fields or not tags[class] then return end
    local bits={}
    local ranks={[0]="00","01","10","11"}
    for row=0,base.layersCount-1 do
        for col=0,base.linesCount-1 do
            local rank=HUD.savedBuildRank(build,"c0_"..row.."_"..col)
            if not ranks[rank] then return end
            bits[#bits+1]=ranks[rank]
        end
    end
    for field=1,fields.fieldsCount do
        for row=0,fields.rowsCount-1 do
            for col=0,fields.columnsCount-1 do
                if row~=(fields.rowsCount-1)/2 or col~=(fields.columnsCount-1)/2 then
                    bits[#bits+1]=HUD.savedBuildRank(build,"c"..field.."_"..row.."_"..col)>0 and "1" or "0"
                end
            end
        end
    end
    local alphabet="0123456789abcdefghijklmnopqrstuv"
    local encoded={}
    local payload=table.concat(bits)
    for i=1,#payload,5 do
        local chunk=payload:sub(i,i+4)
        local index=tonumber(chunk..string.rep("0",5-#chunk),2)+1
        encoded[#encoded+1]=alphabet:sub(index,index)
    end
    return "https://alloder.pro/calc#"..tags[class].."$"..table.concat(encoded).."::13ydj3"
end
function HUD.buildData()
    local section=common.GetAddonName().."_BuildLibrary"
    return userMods.GetGlobalConfigSection(section) or {},section
end
-- Native panel data is signed (and can contain multiple forms for a warlock).
-- Pass it back unchanged. Keep only the live bindings for this restore in memory.
function HUD.validPanel(data)
    if type(data)=="table" then return next(data)~=nil end
    return type(data)=="string" and data:find("%S")~=nil
end
function HUD.panelContextMatches(job)
    return job and job.player==avatar.GetId() and job.class==str(avatar.GetClass())
        and job.active==avatar.GetActiveBuild()
end
function HUD.hasBuildTalents(build)
    local missing={}
    for key in pairs(build.cells) do
        if HUD.savedBuildRank(build,key)>0 then missing[key]=true end
    end
    HUD.visitBuildCells(function(key,t,field)
        local rank=field<0 and (t.currentRank or 0) or (t.isLearned and 1 or 0)
        if rank>=HUD.savedBuildRank(build,key) then missing[key]=nil end
    end)
    return not next(missing)
end
function HUD.readPanelActions(size)
    local slots={}
    for i=0,size-1 do
        local action=avatar.GetActionInfo(i)
        if action then
            local kind,id=action.type,action.id
            local bind,key=nil,id
            if kind==ACTION_TYPE_SPELL then
                id=safeCall(spellLib.GetObjectSpell,id)
                -- Object IDs can change when a spell is recreated during a build switch.
                if id then key=safeCall(common.GetIntIdFromResource,id) or key end
                bind=avatar.BindSpellToActionPanel
            elseif kind==ACTION_TYPE_ITEM then bind=avatar.BindItemToActionPanel
            elseif kind==ACTION_TYPE_MOUNT then bind=avatar.BindMountSkinToActionPanel
            elseif kind==ACTION_TYPE_EMOTE then bind=avatar.BindEmoteToActionPanel
            elseif kind==ACTION_TYPE_MOUNT_METAMORPH then bind=avatar.BindMountMetamorphToActionPanel end
            slots[i]={key=tostring(kind)..":"..tostring(key),id=id,bind=bind,item=kind==ACTION_TYPE_ITEM,
                single=kind==ACTION_TYPE_MOUNT_METAMORPH}
        end
    end
    return slots
end
function HUD.samePanel(job,slots)
    for i=0,job.size-1 do
        local a,b=job.slots[i],slots[i]
        if (a and a.key)~=(b and b.key) then return false end
    end
    return true
end
function HUD.checkPanelFills(job,after)
    local missing=0
    for i,key in pairs(job.fills) do
        if not after[i] or after[i].key~=key then missing=missing+1 end
    end
    if missing>0 and job.wait<5 then
        HUD.pendingPanelRestore=job
        return "Проверяю возвращённые кнопки..."
    end
    -- Re-applying the same build can remove and then restore the same extras.
    -- Keep the previous undo when the final layout has not actually changed.
    if not HUD.panelContextMatches(HUD.panelUndo) or not HUD.samePanel(job,after) then HUD.panelUndo=job end
    if job.lost+missing>0 then
        return "Не удалось вернуть кнопок: "..(job.lost+job.skipped+missing)..". Доступна отмена."
    end
    if job.skipped>0 then return "Все действия на месте. Пропущено дублей: "..job.skipped end
    if job.empty then return "Игра вернула пустую панель. Вернул прежние кнопки." end
    if job.restored>0 then return "Раскладка применена. Сохранено ещё кнопок: "..job.restored end
    return "Раскладка применена."
end
function HUD.finishPanelRestore(job,delayed)
    HUD.pendingPanelRestore=nil
    if not HUD.panelContextMatches(job) or avatar.GetMaxActionCount()~=job.size then
        return "Проверка панели прервана."
    end
    job.wait=(job.wait or 0)+(delayed and 1 or 0)
    local after=safeCall(HUD.readPanelActions,job.size)
    if not after or object.IsInCombat(job.player) then
        HUD.panelUndo=job
        return "Проверка панели прервана. Доступна отмена вне боя."
    end
    if job.undoing then
        if HUD.samePanel(job,after) then
            HUD.panelUndo=nil
            return "Прежняя раскладка восстановлена."
        end
        if job.wait>=5 then return "Игра не подтвердила отмену. Можно повторить." end
        HUD.pendingPanelRestore=job
        return "Проверяю отмену..."
    end
    -- A submitted Bind* may still be in flight. Verify it without sending it twice.
    if job.fills then return HUD.checkPanelFills(job,after) end
    local empty=not next(after)
    local changed=not HUD.samePanel(job,after)
    if (not changed or empty) and job.wait<5 then
        HUD.pendingPanelRestore=job
        return "Проверяю раскладку..."
    end
    if not changed then return "Раскладка не изменилась." end
    local counts={}
    for _,action in pairs(after) do counts[action.key]=(counts[action.key] or 0)+1 end
    -- First reserve exact matches, then consume moved buttons, including duplicates.
    local moved,missing,duplicates={},{},{}
    for i=0,job.size-1 do
        local old=job.slots[i]
        if old and after[i] and old.key==after[i].key then counts[old.key]=counts[old.key]-1 end
    end
    for i=0,job.size-1 do
        local old=job.slots[i]
        if old and (not after[i] or after[i].key~=old.key) then
            if (counts[old.key] or 0)>0 then
                counts[old.key]=counts[old.key]-1
            elseif counts[old.key]~=nil then
                duplicates[#duplicates+1]={index=i,action=old}
            else
                counts[old.key]=0
                if after[i] then moved[#moved+1]=old else missing[i]=old end
            end
        end
    end
    -- Fill holes only. When space is tight, keep distinct actions before extra copies.
    local slot,restored,lost,skipped=0,0,0,0
    job.fills={}
    local function fill(old,preferred)
        local index=preferred
        if not index or after[index] then
            while slot<job.size and after[slot] do slot=slot+1 end
            index=slot
        end
        if index>=job.size or avatar.GetActionInfo(index) then return false end
        -- A consumed item can leave an obsolete ID in the saved action bar.
        -- BindItemToActionPanel increments the client error counter even inside pcall.
        if old.item then
            local lib=rawget(_G,"itemLib")
            if lib and lib.IsItem then
                if not safeCall(lib.IsItem,old.id) then return false end
            elseif lib and lib.GetItemInfo and not safeCall(lib.GetItemInfo,old.id) then return false end
        end
        local ok,result
        if old.single then ok,result=pcall(old.bind,index) else ok,result=pcall(old.bind,old.id,index) end
        if not ok or result==false then return false end
        -- Reserve immediately, even when GetActionInfo still sees a free slot.
        after[index]=old
        job.fills[index]=old.key
        restored=restored+1
        return true
    end
    for i,old in pairs(missing) do if not fill(old,i) then lost=lost+1 end end
    for _,old in ipairs(moved) do if not fill(old) then lost=lost+1 end end
    for _,copy in ipairs(duplicates) do
        if not fill(copy.action,copy.index) then skipped=skipped+1 end
    end
    job.empty,job.restored,job.lost,job.skipped=empty,restored,lost,skipped
    job.wait=0
    if restored>0 then after=safeCall(HUD.readPanelActions,job.size) or {} end
    return HUD.checkPanelFills(job,after)
end
function HUD.restoreBuildPanel(selected,active)
    if not selected or not HUD.validPanel(selected.bars) then return "В этом билде нет сохранённой панели." end
    if not safeCall(HUD.hasBuildTalents,selected) then
        return "Сначала установи этот билд и дождись изучения умений."
    end
    local class=avatar.GetClass()
    local backup=safeCall(avatar.SaveActionPanel,class,active)
    local size=safeCall(avatar.GetMaxActionCount)
    if not HUD.validPanel(backup) or not size or size<1 then return "Текущая панель ещё недоступна." end
    local slots=safeCall(HUD.readPanelActions,size)
    if not slots then return "Не удалось прочитать текущие кнопки." end
    for _,action in pairs(slots) do
        if not action.bind or not (action.single or action.id) then return "Дождись загрузки всех кнопок." end
    end
    local job={player=avatar.GetId(),class=str(class),active=active,backup=backup,size=size,slots=slots}
    local ok,result=pcall(avatar.LoadActionPanel,class,active,selected.bars)
    if not ok or result==false then return "Игра не приняла сохранённую панель." end
    return HUD.finishPanelRestore(job,false)
end
function HUD.buildAction(action)
    local w=HUD.buildWidgets
    local class=HUD.buildClass
    local data,section=HUD.buildData()
    local list=data[class] or {}
    local selected=list[HUD.buildIndex]
    if action=="Delete" then
        if not selected then return "Выбери сохранённый билд." end
        if HUD.buildDeleteClass~=class or HUD.buildDeleteIndex~=HUD.buildIndex then
            HUD.buildDeleteClass=class
            HUD.buildDeleteIndex=HUD.buildIndex
            return "Нажми «Подтвердить», чтобы удалить выбранный билд."
        end
        table.remove(list,HUD.buildIndex)
        userMods.SetGlobalConfigSection(section,data)
        HUD.buildIndex=math.max(1,math.min(HUD.buildIndex,#list))
        HUD.buildDeleteClass=nil
        if #list==0 then
            HUD.buildExpanded=false
            HUD.renderScreenSettings()
        end
        return "Билд удалён."
    end
    HUD.buildDeleteClass=nil
    if action=="Prev" or action=="Next" then
        if #list>0 then HUD.buildIndex=(HUD.buildIndex-1+(action=="Next" and 1 or -1))%#list+1 end
        return ""
    end
    if action=="Export" and selected then
        local link=HUD.alloderBuildLink(class,selected)
        w.exportBox:Show(link~=nil)
        if not link then return "Не удалось закодировать этот билд для Alloder.pro." end
        w.exportBox:SetText(ws(link))
        return "Скопируй ссылку на калькулятор из поля ниже."
    end
    w.exportBox:Show(false)
    if action=="Preview" then HUD.buildExpanded=not HUD.buildExpanded;HUD.renderScreenSettings();return "" end
    if class~=str(avatar.GetClass()) then return "Для этого действия нужен персонаж выбранного класса." end
    if object.IsInCombat(avatar.GetId()) then return "Доступно вне боя." end
    local active=avatar.GetActiveBuild()
    if active==nil or avatar.GetViewedBuild()~=active then return "Открой текущий билд персонажа в окне талантов." end
    if HUD.pendingPanelRestore then return "Дождись проверки предыдущей раскладки." end
    if action=="Bars" then return HUD.restoreBuildPanel(selected,active) end
    if action=="UndoBars" then
        local undo=HUD.panelUndo
        if not HUD.panelContextMatches(undo) then return "Открой прежнюю грань персонажа." end
        local ok,result=pcall(avatar.LoadActionPanel,avatar.GetClass(),active,undo.backup)
        if not ok or result==false then return "Игра не приняла прежнюю раскладку." end
        undo.undoing=true
        undo.wait=0
        return HUD.finishPanelRestore(undo,false)
    end
    if action=="Save" then
        local name=clean(w.input:GetText())
        if name=="" then return "Введи название билда." end
        local bars=safeCall(avatar.SaveActionPanel,avatar.GetClass(),active)
        if not HUD.validPanel(bars) then return "Панель не загружена. Билд не перезаписан." end
        local build={name=name,cells={},directRanks=true,bars=bars}
        local atlas={}
        HUD.visitBuildCells(function(key,t,field)
            if field<0 and (t.currentRank or 0)>0 then build.cells[key]=t.currentRank
            elseif field>=0 and t.isLearned then build.cells[key]=1 end
            atlas[key]=HUD.buildPreviewCell(t,build.cells[key])
        end)
        data.previewAtlas=data.previewAtlas or {}
        data.previewAtlas[class]=atlas
        local i=#list+1
        for n,item in ipairs(list) do if clean(item.name)==name then i=n;break end end
        list[i]=build;data[class]=list
        userMods.SetGlobalConfigSection(section,data)
        HUD.buildIndex=i
        return "Билд сохранён."
    end
    if not selected then return "Сначала сохрани билд." end
    if action=="Apply" then
        local base,pending,connected,remaining={},{},{},{}
        local function coordinate(row,col) return row..":"..col end
        for key in pairs(selected.cells) do
            if HUD.savedBuildRank(selected,key)>0 then remaining[key]=true end
        end
        local conflict=false
        HUD.visitBuildCells(function(key,t,field,row,col)
            remaining[key]=nil
            local rank=field<0 and (t.currentRank or 0) or (t.isLearned and 1 or 0)
            local wanted=HUD.savedBuildRank(selected,key)
            if rank>wanted then conflict=true end
            if field>=0 then
                connected[field]=connected[field] or {}
                if rank>0 then connected[field][coordinate(row,col)]=true end
            end
            if wanted>rank then
                local cell={field=field,row=row,col=col,count=wanted-rank}
                local list=field<0 and base or pending
                list[#list+1]=cell
            end
        end)
        if conflict or next(remaining) then return "Распределение отличается. Открой чистый билд или сбрось таланты перед установкой." end
        if #base==0 and #pending==0 then return "Этот билд уже установлен." end
        local ok,err=pcall(function()
            -- Queue base ranks in tree order. Availability can reflect only committed ranks.
            for _,cell in ipairs(base) do
                for rank=1,cell.count do avatar.StoreBaseTalent(cell.row,cell.col) end
            end
            -- Walk from learned rubies across nodes already queued in this batch.
            while #pending>0 do
                local blocked={}
                for _,cell in ipairs(pending) do
                    local field,row,col=cell.field,cell.row,cell.col
                    local learned=connected[field]
                    if learned[coordinate(row-1,col)] or learned[coordinate(row+1,col)]
                        or learned[coordinate(row,col-1)] or learned[coordinate(row,col+1)]
                        or avatar.CanUpdateFieldTalent(field,row,col) then
                        avatar.StoreFieldTalent(field,row,col)
                        learned[coordinate(row,col)]=true
                    else
                        blocked[#blocked+1]=cell
                    end
                end
                if #blocked==#pending then error("No path to saved ruby in field "..(blocked[1].field+1)) end
                pending=blocked
            end
            avatar.ApplyStoredTalents()
        end)
        if not ok then
            safeCall(avatar.ClearStoredTalents)
            safeCall(function() common.LogInfo(common.GetAddonName(),"APH build: "..tostring(err)) end)
            return "Не удалось подготовить билд. Подробности в mods.txt."
        end
        return "Распределение отправлено игре."
    end
end
function HUD.statLibrary()
    local section=common.GetAddonName().."_StatLibrary"
    return userMods.GetGlobalConfigSection(section) or {},section
end
function HUD.equipmentStats(item)
    local result={}
    local bonus=item and itemLib.GetBonus(item)
    for _,stat in pairs(bonus and bonus.specStats or {}) do
        local side=stat.type==ENUM_SpecialStatType_Offence and "attack"
            or stat.type==ENUM_SpecialStatType_Defence and "defense"
        if side and stat.id and (not result[side] or stat.value>result[side].value) then result[side]=stat end
    end
    return result
end
function HUD.statNotice(message)
    local w=HUD.statWidgets
    w.lastRestoreMessage=message
    setTxt(w.status,message)
    setTxt(w.quickNotice,message)
    w.quickNotice:Show(true)
    w.quickNoticeUntil=HUD.tick+6
end
function HUD.advanceStatRestore()
    local job=HUD.statRestore
    if not job then return end
    local function finish(message)
        HUD.statRestore=nil
        HUD.statNotice(message)
    end
    local player=avatar.GetId()
    if player~=job.player or object.IsInCombat(player) then
        return finish("Смена статов остановлена. Проверь персонажа и режим боя.")
    end
    local equipment=unit.GetEquipmentItemIds(player,ITEM_CONT_EQUIPMENT) or {}
    for _,row in ipairs(job.slots) do
        if equipment[row.slot]~=row.item then return finish("Экипировка изменилась. Применение остановлено.") end
    end
    local inventory
    for _,row in ipairs(job.slots) do
        if not job.pending[row.item] then
            local current=HUD.equipmentStats(row.item)
            for _,side in ipairs({"attack","defense"}) do
                local wanted=row.target[side]
                local stat=current[side]
                if wanted and not stat then return finish("На предмете больше нет нужного типа стата.") end
                if wanted and wanted~=stat.id and not wanted:IsEqual(stat.id) then
                    local key=tostring(row.slot)..side
                    local attempts=job.attempts[key] or 0
                    if attempts>=10 then return finish("Лимит попыток. Часть статов могла измениться.") end
                    local best,bestPriority
                    inventory=inventory or containerLib.GetItems(ITEM_CONT_INVENTORY) or {}
                    for _,id in pairs(inventory) do
                        local info=itemLib.GetItemInfo(id)
                        local name=info and HUD.Encyclopedia.NormalizeName(str(info.name))
                        local category=side=="attack" and "атак" or "защит"
                        if name and name:find("инсигни",1,true) and name:find(category,1,true)
                            and itemLib.CanUseOnItem(id,row.item) and itemLib.IsUseOnItemAndTakeActions(id) then
                            local priority=(name:find("вечн",1,true) or name:find("премиальн",1,true) or name:find("пылающ",1,true)) and 2 or 1
                            if not best or priority>bestPriority then best,bestPriority=id,priority end
                        end
                    end
                    if not best then return finish("Нет подходящей инсигнии "..(side=="attack" and "атаки." or "защиты.")) end
                    job.attempts[key]=attempts+1
                    job.pending[row.item]=true
                    job.deadline=HUD.tick+10
                    local ok,result=pcall(avatar.UseItemOnItemAndTakeActions,best,row.item)
                    if not ok or result==false then return finish("Игра отклонила применение инсигнии.") end
                    break
                end
            end
        end
    end
    if not next(job.pending) then finish("Профиль экипировки установлен.") end
end
function HUD.statAction(action,quickPreset)
    local w=HUD.statWidgets
    local data,section=HUD.statLibrary()
    local list=data[w.class] or {}
    local preset=quickPreset or list[w.index]
    if action~="Delete" then w.confirm=nil end
    if action=="Prev" or action=="Next" then
        if #list>0 then w.index=(w.index-1+(action=="Next" and 1 or -1))%#list+1 end
        return ""
    end
    if action=="Preview" then w.expanded=not w.expanded;return "" end
    if action=="Delete" and preset then
        if not w.confirm then w.confirm=true;return "Подтверди удаление выбранного набора." end
        table.remove(list,w.index)
        w.index=math.max(1,math.min(w.index,#list))
        w.quickPage=math.max(0,math.min(w.quickPage or 0,math.ceil(#list/7)-1))
        w.confirm=nil
        userMods.SetGlobalConfigSection(section,data)
        return "Набор удалён."
    end
    if action=="Save" or action=="Overwrite" then
        if w.class~=str(avatar.GetClass()) then return "Для сохранения выбери класс текущего персонажа." end
        if action=="Overwrite" and not preset then return "Выбери профиль." end
        local name=action=="Overwrite" and preset.name or clean(w.input:GetText())
        if name=="" then return "Введи название набора." end
        local equipment,values={},{}
        for slot,item in pairs(unit.GetEquipmentItemIds(avatar.GetId(),ITEM_CONT_EQUIPMENT) or {}) do
            local itemStats=HUD.equipmentStats(item)
            local target={}
            for side,stat in pairs(itemStats) do target[side]=stat.id end
            if next(target) then equipment[tostring(slot)]=target end
        end
        if not next(equipment) then return "Нет экипировки со специальными характеристиками." end
        for _,stat in pairs(avatar.GetInnateStats() or {}) do
            if stat.sysName and type(stat.effective)=="number" then values[stat.sysName]=stat.effective end
        end
        local index=w.index
        if action=="Save" then
            index=#list+1
            for i,row in ipairs(list) do if row.name==name then index=i;break end end
        end
        list[index]={name=name,values=values,equipment=equipment,onScreen=list[index] and list[index].onScreen}
        data[w.class]=list
        userMods.SetGlobalConfigSection(section,data)
        w.index=index
        return action=="Overwrite" and "Статы профиля обновлены." or "Статы экипировки сохранены."
    end
    if action~="Apply" or not preset then return "" end
    if not preset.equipment or not next(preset.equipment) then
        return "Старый профиль. Надень нужную экипировку и пересохрани его."
    end
    if HUD.statRestore then return "Смена статов уже выполняется." end
    local player=avatar.GetId()
    if object.IsInCombat(player) then return "Применение доступно вне боя." end
    local worn=unit.GetEquipmentItemIds(player,ITEM_CONT_EQUIPMENT) or {}
    local slots={}
    for slot,target in pairs(preset.equipment) do
        local index=tonumber(slot)
        if not index or not worn[index] then return "Надень предметы во все слоты профиля." end
        slots[#slots+1]={slot=index,item=worn[index],target=target}
    end
    table.sort(slots,function(a,b) return a.slot<b.slot end)
    HUD.statRestore={player=player,slots=slots,attempts={},pending={}}
    HUD.advanceStatRestore()
    if HUD.statRestore then return "Меняю статы экипировки..." end
    return w.lastRestoreMessage

end
function HUD.statOnScreen(data,class,preset)
    if preset.onScreen~=nil then return preset.onScreen end
    for _,slot in pairs((data.quick or {})[class] or {}) do
        if slot.enabled and slot.name==preset.name then return true end
    end
    return false
end
function HUD.refreshStatQuick()
    local w=HUD.statWidgets
    if not w then return end
    local class=str(safeCall(avatar.GetClass))
    local data=HUD.statLibrary()
    local width=math.max(60,math.min(180,tonumber(data.quickWidth) or 107))
    local count=0
    for _,profileClass in ipairs(HUD.buildClasses) do
        for _,preset in ipairs(data[profileClass] or {}) do
            if preset.equipment and HUD.statOnScreen(data,profileClass,preset) then
                count=count+1
                local row=w.quickButtons[count]
                if not row then
                    row={hud=button(w.quickHud,"hud_StatUse"..count,"",0,0,width,26)}
                    w.quickButtons[count]=row
                end
                row.active=preset
                pos(row.hud,((count-1)%5)*(width+5),23+math.floor((count-1)/5)*29,width,26)
                setBtn(row.hud,profileClass==class and preset.name or preset.name.." / "..CLASS_NAMES[profileClass])
                row.hud:Show(true)
            end
        end
    end
    for i=count+1,#w.quickButtons do
        w.quickButtons[i].active=nil
        w.quickButtons[i].hud:Show(false)
    end
    local place=w.quickHud:GetPlacementPlain()
    place.sizeX=math.max(130,math.min(count,5)*(width+5)-5)
    place.sizeY=23+math.max(1,math.ceil(count/5))*29+34
    w.quickHud:SetPlacementPlain(place)
    pos(w.quickNotice,0,place.sizeY-34,place.sizeX,34)
    w.quickHud:Show(count>0)
end
function HUD.renderProfileSelect(w,list,selected,emptyText)
    setBtn(w.selected,(list[selected] and clean(list[selected].name) or emptyText).."  v")
    local menuOpen=w.selectOpen==true and #list>0
    w.selectMenu:Show(menuOpen)
    local page=math.max(0,math.min(w.selectPage or 0,math.ceil(#list/8)-1))
    w.selectPage=page
    for i,btn in ipairs(w.selectRows) do
        local index=page*8+i
        local row=list[index]
        btn:Show(menuOpen and row~=nil)
        if row then
            setBtn(btn,row.name)
            btn:SetVariant(index==selected and 1 or 0)
        end
    end
    local many=#list>8
    w.selectPrev:Show(menuOpen and many and page>0)
    w.selectNext:Show(menuOpen and many and (page+1)*8<#list)
    local footer=4+math.min(8,#list-page*8)*31
    pos(w.selectPrev,6,footer,44,28)
    pos(w.selectNext,500,footer,44,28)
    pos(w.selectMenu,8,201,550,footer+4+(many and 34 or 0))
end
function HUD.renderStats()
    local w=HUD.statWidgets
    HUD.refreshStatQuick()
    w.root:Show(HUD.page=="Stats")
    if HUD.page~="Stats" then w.confirm=nil;w.selectOpen=false;return end
    HUD.show(HUD.widgets.hint,false)
    w.class=w.class or str(safeCall(avatar.GetClass))
    if not CLASS_NAMES[w.class] then w.class="WARRIOR" end
    for key,btn in pairs(w.classes) do btn:SetVariant(key==w.class and 1 or 0) end
    local data=HUD.statLibrary()
    local list=data[w.class] or {}
    local preset=list[w.index]
    HUD.renderProfileSelect(w,list,w.index,"Нет сохранённых наборов")
    for _,btn in ipairs({w.apply,w.delete,w.preview,w.overwrite}) do btn:Show(preset~=nil) end
    setBtn(w.delete,w.confirm and "Подтвердить" or "Удалить набор")
    setBtn(w.preview,w.expanded and "Скрыть характеристики" or "Посмотреть характеристики")
    local names={
        {"Атакующие характеристики",{"Plain","Мастерство"},{"Rage","Решимость"},{"Finisher","Беспощадность"},{"Lethality","Удача"},{"Swiftness","Стремительность"},{"Mastery","Господство"},{"Persistence","Упорство"}},
        {"Защитные характеристики",{"Endurance","Стойкость"},{"Will","Воля"},{"Lifesteal","Кровожадность"},{"Vitality","Живучесть"},{"Caution","Осторожность"},{"Instinct","Инстинкт"}}
    }
    local visible=w.expanded and preset and not w.quickOpen
    local used={}
    local function writeRow(index,x,y,width,name,value)
        local row=w.detailRows[index]
        if not row then
            row={name=label(w.details,"hud_StatDetailName"..index,"",0,0,1,24),
                 value=label(w.details,"hud_StatDetailValue"..index,"",0,0,1,24)}
            w.detailRows[index]=row
        end
        pos(row.name,x,y,value and width-66 or width,24)
        pos(row.value,x+width-64,y,64,24)
        setTxt(row.name,name)
        setTxt(row.value,value and ("%.2f"):format(value):gsub("%.?0+$","") or "")
        row.name:Show(true)
        row.value:Show(value~=nil)
    end
    for _,row in ipairs(w.detailRows) do row.name:Show(false);row.value:Show(false) end
    local index=0
    if visible then
        for column,group in ipairs(names) do
            local x=(column-1)*275
            local y=0
            index=index+1
            writeRow(index,x,y,270,group[1])
            for i=2,#group do
                local key="ENUM_InnateStats_"..group[i][1]
                local value=preset.values[key]
                if value~=nil then
                    index=index+1
                    y=y+27
                    writeRow(index,x,y,270,group[i][2],value)
                    used[key]=true
                end
            end
        end
        local extras={}
        for key in pairs(preset.values) do if not used[key] then extras[#extras+1]=key end end
        table.sort(extras)
        for i,key in ipairs(extras) do
            index=index+1
            writeRow(index,((i-1)%2)*275,228+math.floor((i-1)/2)*25,270,key:gsub("^ENUM_InnateStats_",""),preset.values[key])
        end
    end
    w.details:Show(visible and true or false)
    w.quickPanel:Show(w.quickOpen==true)
    setBtn(w.quickToggle,(w.quickOpen and "- " or "+ ").."Быстрые плашки")
    setTxt(w.quickWidth,"Ширина: "..(tonumber(data.quickWidth) or 107))
    local first=(w.quickPage or 0)*7
    for i,row in ipairs(w.quickRows) do
        local profile=list[first+i]
        local eligible=profile and profile.equipment~=nil
        row.label:Show(profile~=nil)
        if profile then setTxt(row.label,profile.name) end
        paintBlueCheck(row.check,eligible and HUD.statOnScreen(data,w.class,profile),eligible==true)
    end
    w.quickPrev:Show(first>0)
    w.quickNext:Show(first+7<#list)
end
function HUD.renderPanelUndo()
    local w=HUD.buildWidgets
    w.undo:Show(not HUD.pendingPanelRestore and HUD.panelUndo~=nil and HUD.panelUndo.class==HUD.buildClass
        and HUD.panelContextMatches(HUD.panelUndo) and not w.exportBox:IsVisibleEx())
end
function HUD.renderBuilds()
    local w=HUD.buildWidgets
    w.root:Show(HUD.page=="Builds")
    if HUD.page~="Builds" then HUD.buildDeleteClass=nil;w.selectOpen=false;w.exportBox:Show(false);return end
    HUD.show(HUD.widgets.hint,false)
    HUD.buildClass=HUD.buildClass or str(safeCall(avatar.GetClass))
    if not CLASS_NAMES[HUD.buildClass] then HUD.buildClass="WARRIOR" end
    HUD.buildIndex=HUD.buildIndex or 1
    for key,btn in pairs(w.classes) do btn:SetVariant(key==HUD.buildClass and 1 or 0) end
    local library=HUD.buildData()
    local list=library[HUD.buildClass] or {}
    local build=list[HUD.buildIndex]
    HUD.renderProfileSelect(w,list,HUD.buildIndex,"Нет сохранённых билдов")
    w.export:Show(build~=nil)
    HUD.renderPanelUndo()
    w.delete:Show(build~=nil)
    setBtn(w.delete,HUD.buildDeleteClass==HUD.buildClass and HUD.buildDeleteIndex==HUD.buildIndex and "Подтвердить" or "Удалить билд")
    setBtn(w.preview,HUD.buildExpanded and "Свернуть схему" or "Развернуть схему билда")
    for _,tile in ipairs(w.tiles) do tile:Show(false) end
    for _,caption in pairs(w.ranks) do caption:Show(false) end
    local expanded=build and HUD.buildExpanded
    w.headings=w.headings or {}
    for _,h in pairs(w.headings) do h:Show(false) end
    if w.detail then w.detail:Show(false) end
    pos(w.root,17,85,expanded and 990 or 566,720)
    if not expanded or w.selectOpen then return end
    local atlas=(library.previewAtlas or {})[HUD.buildClass] or {}
    if HUD.buildClass==str(safeCall(avatar.GetClass)) then
        atlas={}
        HUD.visitBuildCells(function(key,t) atlas[key]=HUD.buildPreviewCell(t,HUD.savedBuildRank(build,key)) end)
    end
    local widths={4,9,9,9}
    local heights={1,1,1,1}
    local function measure(key)
        local f,r,c=key:match("^c(%d+)_(%d+)_(%d+)$")
        if f then
            local i=tonumber(f)+1
            if widths[i] then
                widths[i]=math.max(widths[i],tonumber(c)+1)
                heights[i]=math.max(heights[i],tonumber(r)+1)
            end
        end
    end
    for key in pairs(atlas) do measure(key) end
    for key in pairs(build.cells) do measure(key) end
    local size=math.min(30,math.floor(946/(widths[1]+widths[2]+widths[3]+widths[4])),math.floor(327/math.max(unpack(heights))))
    local x,n=math.floor((990-30-size*(widths[1]+widths[2]+widths[3]+widths[4]))/2),0
    w.icons=w.icons or {}
    w.rankText=w.rankText or {}
    w.tips={}
    w.detail=w.detail or label(w.root,"hud_BuildDetail","",8,340,960,23)
    setTxt(w.detail,"Наведите на ячейку, чтобы увидеть название и ранг.")
    w.detail:Show(true)
    for i,cols in ipairs(widths) do
        local h=w.headings[i] or label(w.root,"hud_BuildHeading"..i,"",x,368,cols*size,23)
        w.headings[i]=h
        pos(h,x,368,cols*size,23);setTxt(h,i==1 and "Умения" or "Поле вех "..(i-1));h:Show(true)
        for r=0,heights[i]-1 do
            for c=0,cols-1 do
                local key="c"..(i-1).."_"..r.."_"..c
                local cell=atlas[key]
                local displayRank=HUD.savedBuildRank(build,key)
                local rank=displayRank>0
                n=n+1
                local px,py=x+c*size,393+r*size
                local tile=w.tiles[n] or panel(w.root,"hud_BuildTile"..n,px,py,size-1,size-1,nil,"TM_HoverRow")
                w.tiles[n]=tile
                pos(tile,px,py,size-1,size-1)
                tile:SetBackgroundColor(rank and {r=.57,g=.45,b=.23,a=1} or {r=.15,g=.16,b=.17,a=1})
                tile:Show(true)
                local icon=w.icons[n]
                if cell and cell.image then
                    icon=icon or make(tile,"TM_Icon","hud_BuildArt"..n,1,1,size-3,size-3)
                    w.icons[n]=icon
                    pos(icon,1,1,size-3,size-3)
                    icon:SetBackgroundTexture(cell.image)
                    local tint=rank and 1 or .48
                    icon:SetBackgroundColor({r=tint,g=tint,b=tint,a=1})
                    icon:Show(true)
                elseif icon then
                    icon:Show(false)
                end
                if cell or rank then w.tips[n]=((cell and cell.name~="" and cell.name) or "Ячейка").."   Ранг "..displayRank end
                if rank and (i==1 or not (cell and cell.image)) then
                    local badge=w.ranks[n]
                    if not badge then
                        badge=panel(tile,"hud_BuildRankBadge"..n,0,0,14,16,{r=.04,g=.05,b=.06,a=.93})
                        badge:SetTransparentInput(true)
                        w.ranks[n]=badge
                        w.rankText[n]=label(badge,"hud_BuildRank"..n,"",3,0,11,16)
                        w.rankText[n]:SetTransparentInput(true)
                    end
                    pos(badge,size-16,size-18,14,16)
                    setTxt(w.rankText[n],tostring(displayRank))
                    badge:Show(true)
                end
            end
        end
        x=x+cols*size+10
    end
end
function HUD.checkPetTarget()
    if not settings.petBlockEnabled then return end
    local id=safeCall(avatar.GetTarget)
    if not HUD.loadedUnit(id) or safeCall(object.IsPlayer or unit.IsPlayer,id)==true then return end
    local isPet=safeCall(unit.IsPet,id)==true
    local owner=safeCall(unit.GetFollowerMaster,id)
    if not owner and isPet then owner=safeCall(unit.GetPetOwner,id) end
    if not owner and not isPet then return end
    local class=HUD.loadedUnit(owner) and safeCall(unit.GetClass,owner)
    local key=str(type(class)=="table" and class.className or class):upper()
    if not settings.petBlockedClasses[key] then return end
    safeCall(avatar.UnselectTarget)
end
HUD.noticeColors={{"Золото","ffce58"},{"Красный","ff5656"},{"Зелёный","63ff97"},{"Голубой","62dfff"},{"Розовый","ff72dd"},{"Белый","ffffff"},{"Оранжевый","ff9138"}}
HUD.noticeRows={"На мне","На союзнике","На враге","С меня","С союзника","С врага"}
HUD.noticeIndex={}
HUD.noticeSeen={}
HUD.noticeQueue={}
function HUD.indexNotices()
    HUD.noticeIndex={}
    HUD.noticeSeen={}
    for key,r in pairs(settings.noticeRules) do
        local name=HUD.Encyclopedia.NormalizeName(r.name)
        local rules=HUD.noticeIndex[name] or {}
        rules[#rules+1]=r
        HUD.noticeIndex[name]=rules
    end
    for _,rules in pairs(HUD.noticeIndex) do
        table.sort(rules,function(a,b) return a.order<b.order end)
    end
end
HUD.indexNotices()
function HUD.syncNoticeUnits()
    local wanted,sounds={},{}
    local notices=settings.noticeEnabled and next(HUD.noticeIndex)
    local everyone,party,enemies=false,false,false
    if settings.soundModuleEnabled then
        for _,rule in pairs(settings.soundRules) do
            if type(rule)=="table" and rule.event==3 then
                if rule.side==2 then party=true
                elseif rule.side==3 then enemies=true
                else everyone=true end
            end
        end
    end
    local own=safeCall(avatar.GetId)
    if own and notices then wanted[own]=true end
    if own and (party or everyone) then sounds[own]=true end
    HUD.soundWorld=everyone or enemies
    HUD.soundParty=party
    if notices or HUD.soundWorld then
        for _,id in pairs(HUD.visibleUnits()) do
            if HUD.loadedUnit(id) then
                if notices then wanted[id]=true end
                if everyone or (enemies and safeCall(object.IsEnemy,id)) then sounds[id]=true end
            end
        end
    end
    HUD.soundUnits=sounds
    for id in pairs(HUD.noticeUnits or {}) do
        if not wanted[id] then HUD.noticeSeen[id]=nil end
    end
    HUD.noticeUnits=wanted
    HUD.syncPersonalEvents()
end
function HUD.drawNotices()
    if not HUD.noticeUI then return end
    local w=HUD.noticeUI
    local size=settings.noticeSize
    local edit=settings.noticeEnabled and HUD.page=="Notices" and HUD.settingsFrame:IsVisibleEx()
    w.grip:Show(edit)
    DnD.Enable(w.grip,edit)
    w.root:Show(settings.noticeEnabled and (edit or #HUD.noticeQueue>0))
    for i,line in ipairs(w.lines) do
        local msg=HUD.noticeQueue[i]
        line:Show(msg~=nil)
        if msg then
            pos(line,0,30+(i-1)*(size+7),720,size+7)
            HUD.widgetCache(line).text=nil
            line:SetFormat('<html fontname="AllodsWest" fontsize="'..size..'" color="0xff'..HUD.noticeColors[msg.color][2]..'" alignx="center" aligny="middle" shadow="1" outline="2"><r name="value"/></html>')
            setTxt(line,msg.text)
        end
    end
end
function HUD.pushNotice(text,tint)
    table.insert(HUD.noticeQueue,1,{text=text,color=tint,expires=HUD.clockMs+settings.noticeTime*1000})
    HUD.noticeQueue[5]=nil
    HUD.drawNotices()
    if settings.noticeSound>0 then safeCall(HUD.playCue,settings.noticeSound) end
end
function HUD.expireNotices()
    local changed=false
    for i=#HUD.noticeQueue,1,-1 do
        if HUD.noticeQueue[i].expires<=HUD.clockMs then table.remove(HUD.noticeQueue,i);changed=true end
    end
    if changed then HUD.drawNotices() end
end
function HUD.noticeText(text,who,stacks)
    return (text:gsub("{%s*[Нн][Ии][Кк]%s*}",function() return who end)
        :gsub("{%s*[Сс][Тт][Аа][Кк]%s*}",tostring(stacks)))
end
function HUD.noticeEvent(e,removed)
    if not settings.noticeEnabled or not next(HUD.noticeIndex) or not e or not e.buffId or not e.objectId then return end
    local id,bid=e.objectId,e.buffId
    local seen=HUD.noticeSeen[id] or {}
    local old=seen[bid]
    local row,rules,who,stacks
    if removed and old then
        seen[bid]=nil
        rules,row,who,stacks=old.rules,old.side+3,old.who,old.stacks
    else
        -- A removed buff ID is already invalid. Its event still carries the name.
        local b
        local name=e.buffName
        if not name and not removed then
            b=HUD.liveBuff(bid)
            name=b and b.name
        end
        if not name then return end
        rules=HUD.noticeIndex[HUD.Encyclopedia.NormalizeName(clean(name))]
        if not rules then return end
        if removed then
            stacks=1
        else
            b=b or HUD.liveBuff(bid)
            if not b then return end
            stacks=math.max(1,tonumber(b.stackCount) or 1)
            if old and old.rules==rules and old.stacks==stacks then return end
        end
        if id==safeCall(avatar.GetId) then row=1
        elseif not HUD.loadedUnit(id) then return
        elseif safeCall(object.IsEnemy,id) then row=3
        elseif safeCall(object.IsFriend,id) or HUD.byId[id] then row=2
        else return end
        who=clean(safeCall(object.GetName,id) or "")
        if removed then row=row+3
        else
            HUD.noticeSeen[id]=seen
            seen[bid]={rules=rules,side=row,who=who,stacks=stacks}
        end
    end
    local previous=old and old.rules==rules and old.stacks or 0
    for _,rule in ipairs(rules) do
        local c=rule["r"..row]
        if c and c.on and stacks>=rule.stack and (removed or previous<rule.stack) then
            local msg=c.text~="" and c.text or ((removed and "Снят " or "")..rule.name.." • "..who)
            HUD.pushNotice(HUD.noticeText(msg,who,stacks),c.color)
        end
    end
end
function HUD.createNotices(theme)
    local w={rows={},list={},lines={},page=0}
    HUD.noticeUI=w
    w.root=panel(mainForm,"hud_NoticeRoot",420,180,720,290,{r=0,g=0,b=0,a=0},"PnlSolidNC")
    w.grip=button(w.root,"hud_NoticeGrip","Переместить оповещения",230,0,260,26)
    DnD.Init(w.root,w.grip,true,false)
    for i=1,4 do
        w.lines[i]=label(w.root,"hud_NoticeLine"..i,"",0,30,720,50)
        w.lines[i]:SetTransparentInput(true)
    end
    local p=panel(HUD.settingsBody,"hud_NoticePanel",17,82,566,675,theme.surface)
    w.panel=p
    local function btn(k,s,x,y,width) return button(p,"hud_Notice"..k,s,x,y,width,30) end
    local function edit(k,x,y,width) return make(p,"EdtShare","hud_Notice"..k,x,y,width,30) end
    label(p,"hud_NoticeTitle","Название бафа",12,8,355,24)
    label(p,"hud_NoticeStackTitle","От стаков",436,8,116,24)
    w.name=edit("Name",12,35,412)
    w.stack=edit("Stack",436,35,115)
    for i,title in ipairs(HUD.noticeRows) do
        local y=102+(i-1)*35+(i>3 and 32 or 0)
        if i==1 or i==4 then label(p,"hud_NoticeGroup"..i,i==1 and "Появление эффекта" or "Снятие эффекта",12,y-27,540,24) end
        w.rows[i]={toggle=btn("Toggle"..i,title,12,y,144),text=edit("Text"..i,162,y,263),tint=btn("Color"..i,"",432,y,120)}
    end
    label(p,"hud_NoticeHelp","В тексте можно указать {ник} и {стак}.",12,347,545,25)
    btn("Save","Сохранить",12,378,160)
    btn("New","Новое",179,378,117)
    btn("Test","Проверить",303,378,126)
    btn("Delete","Удалить",436,378,116)
    w.size=btn("Size","",12,419,137)
    w.time=btn("Time","",155,419,137)
    w.sound=btn("Sound","",298,419,254)
    w.status=label(p,"hud_NoticeStatus","",12,457,540,26)
    for i=1,4 do w.list[i]=btn("Pick"..i,"",12,488+(i-1)*35,540) end
    btn("Prev","<",12,633,56)
    w.count=label(p,"hud_NoticeCount","",90,635,370,25)
    btn("Next",">",496,633,56)
    w.menu=panel(p,"hud_NoticeSoundMenu",230,451,322,220,theme.window)
    w.scroll=make(w.menu,"Scr","hud_NoticeSoundScroll",3,3,316,214)
    w.cues={}
    for i=0,#HUD.soundNames do
        local row=button(w.menu,"hud_NoticeCue"..i,HUD.soundNames[i] or "Без звука",0,0,295,32)
        w.cues[i]=row
        w.scroll:PushBack(row)
    end
    w.menu:Show(false)
    HUD.editNotice()
    HUD.drawNotices()
end
function HUD.editNotice(key)
    local w=HUD.noticeUI
    w.key=key
    local r=settings.noticeRules[key] or {}
    w.name:SetText(ws(r.name or ""))
    w.stack:SetText(ws(tostring(r.stack or 1)))
    for i,line in ipairs(w.rows) do
        local c=r["r"..i] or {on=i==1,color=i==3 and 2 or 1}
        line.on,line.color=c.on,c.color
        line.text:SetText(ws(c.text or ""))
    end
    setTxt(w.status,"Перетащите плашку оповещений на экране.")
end
function HUD.renderNotices()
    local w=HUD.noticeUI
    if HUD.page~="Notices" or not settings.noticeEnabled then w.menu:Show(false) end
    w.panel:Show(HUD.page=="Notices")
    HUD.drawNotices()
    if HUD.page~="Notices" then return end
    for i,line in ipairs(w.rows) do
        line.toggle:SetVariant(line.on and 1 or 0)
        setBtn(line.toggle,HUD.noticeRows[i])
        setBtn(line.tint,HUD.noticeColors[line.color][1])
    end
    setBtn(w.size,"Шрифт "..settings.noticeSize)
    setBtn(w.time,"Время "..settings.noticeTime.." с")
    setBtn(w.sound,"Звук  /  "..(HUD.soundNames[settings.noticeSound] or "Выкл").."  v")
    w.keys={}
    for k in pairs(settings.noticeRules) do w.keys[#w.keys+1]=k end
    table.sort(w.keys,function(a,b) return settings.noticeRules[a].order<settings.noticeRules[b].order end)
    local pages=math.max(1,math.ceil(#w.keys/4))
    w.page=math.max(0,math.min(w.page,pages-1))
    for i,b in ipairs(w.list) do
        local k=w.keys[w.page*4+i]
        b:Show(k~=nil)
        if k then
            local rule=settings.noticeRules[k]
            setBtn(b,rule.order..". "..rule.name.."  /  от "..rule.stack.." ст.")
            b:SetVariant(k==w.key and 1 or 0)
        end
    end
    setTxt(w.count,"Оповещения   "..(w.page+1).." / "..pages)
end
function HUD.noticeClick(action)
    if not settings.noticeEnabled then return end
    local w=HUD.noticeUI
    local i=tonumber(action:match("%d+$"))
    local line=w.rows[i]
    local open=w.menu:IsVisibleEx()
    w.menu:Show(false)
    if action~="Delete" then w.confirm=nil end
    local save=false
    if action:match("^Pick") then HUD.editNotice(w.keys[w.page*4+i])
    elseif action=="New" then HUD.editNotice()
    elseif action=="Next" then w.page=w.page+1
    elseif action=="Prev" then w.page=w.page-1
    elseif action:match("^Toggle") then line.on=not line.on
    elseif action:match("^Color") then line.color=line.color%#HUD.noticeColors+1
    elseif action=="Size" then settings.noticeSize=settings.noticeSize>=55 and 20 or settings.noticeSize+5;save=true
    elseif action=="Time" then settings.noticeTime=settings.noticeTime%15+1;save=true
    elseif action=="Sound" then
        if not open then
            for index,b in pairs(w.cues) do b:SetVariant(index==settings.noticeSound and 1 or 0) end
            w.menu:Show(true)
            if w.scroll.EnsureVisible then w.scroll:EnsureVisible(w.cues[settings.noticeSound] or w.cues[0]) end
        end
    elseif action:match("^Cue%d+$") and open and w.cues[i] then
        settings.noticeSound=i
        save=true
    elseif action=="Delete" and w.key then
        if w.confirm~=w.key then w.confirm=w.key;setTxt(w.status,"Нажмите «Удалить» ещё раз для подтверждения.");return end
        settings.noticeRules[w.key]=nil
        HUD.editNotice()
        save=true
    elseif action=="Save" or action=="Test" then
        local name=HUD.Encyclopedia.PlainName(clean(w.name:GetText()))
        if not name then setTxt(w.status,"Введите название бафа.");return end
        local r={name=name,stack=math.max(1,math.floor(tonumber(clean(w.stack:GetText())) or 1))}
        local enabled=false
        for n,v in ipairs(w.rows) do
            local msg=clean(v.text:GetText())
            r["r"..n]={on=v.on,color=v.color,text=msg}
            if v.on and not enabled and action=="Test" then
                local text=msg~="" and msg or ((n>3 and "Снят " or "")..name.." • Игрок")
                HUD.pushNotice(HUD.noticeText(text,"Игрок",r.stack),v.color)
                return
            end
            enabled=enabled or v.on
        end
        if not enabled then setTxt(w.status,"Включите хотя бы одну строку.");return end
        local selected=settings.noticeRules[w.key]
        if selected and HUD.Encyclopedia.NormalizeName(selected.name)==HUD.Encyclopedia.NormalizeName(name) then
            r.order=selected.order
        else
            local last=w.keys[#w.keys]
            r.order=(last and settings.noticeRules[last].order or 0)+1
            w.page=math.floor(#w.keys/4)
            w.key="notice"..r.order
        end
        settings.noticeRules[w.key]=r
        HUD.editNotice(w.key)
        save=true
    end
    if save then
        saveCfg()
        if action=="Delete" or action=="Save" then HUD.indexNotices();HUD.syncNoticeUnits() end
        setTxt(w.status,action=="Save" and "Сохранено. Другой баф добавится отдельной строкой." or "Сохранено")
    end
    HUD.renderNotices()
end
function HUD.renderSounds()
    local show=HUD.page=="Sounds"
    HUD.soundPanel:Show(show)
    if not show then HUD.soundDropdownOpen=false end
    HUD.soundDropdown:Show(show and HUD.soundDropdownOpen==true)
    if not show then return end
    setBtn(HUD.soundSide,HUD.soundSides[HUD.soundSideIndex])
    setBtn(HUD.soundTrigger,HUD.soundEvents[HUD.soundEventIndex])
    setBtn(HUD.soundChoice,HUD.soundNames[HUD.soundIndex].."  v")
    local keys={}
    for key in pairs(settings.soundRules) do keys[#keys+1]=key end
    table.sort(keys)
    HUD.soundOffset=math.min(math.max(0,HUD.soundOffset),math.max(0,math.floor((#keys-1)/8)*8))
    HUD.soundKeys=keys
    for i,row in ipairs(HUD.soundRows) do
        local rule=settings.soundRules[keys[HUD.soundOffset+i]]
        row[1]:Show(rule~=nil)
        row[2]:Show(rule~=nil)
        if rule then setBtn(row[1],rule.name.."  /  "..HUD.soundEvents[rule.event].."  /  "..HUD.soundNames[rule.sound].." / "..HUD.soundSides[rule.side or 1]) end
    end
    HUD.soundPrev:Show(HUD.soundOffset>0)
    HUD.soundNext:Show(HUD.soundOffset+8<#keys)
    setTxt(HUD.soundMessage,HUD.soundStatus or "Нажми на правило, чтобы изменить его.")
end

HUD.peopleModes={"Все","Свой список","Друзья","Друзья и гильдия"}
HUD.mapModes={"Все карты","Только из списка","Кроме списка"}
HUD.acceptSections={
    {key="Invites",text="Автопринятие приглашений",fields={
        {"check","Group","Принимать приглашения в группу"},{"people","GroupMode","Группа"},
        {"check","Raid","Принимать приглашения в отряд"},{"people","RaidMode","Отряд"},{"list","InvNames","Список приглашений"}}},
    {key="Queue",text="Автоматический подбор группы",fields={
        {"check","MatchEnd","Выходить после окончания сражения"},{"map","EndMode","Карты после сражения"},
        {"list","EndMaps","Карты после сражения"},{"check","Match","Принимать очередь и обычные вопросы Да / Нет"},
        {"check","RaidRegistration","Автоприём в Обсерваторию и Садрок"},{"check","Roles","Выбирать доступные роли"},{"check","Damage","ДД"},{"check","Heal","Хил"},{"check","Tank","Танк"}}},
    {key="InviteOut",text="Автоприглашение",fields={
        {"check","AutoInvite","Приглашать по личному сообщению"},{"people","InviteMode","От кого"},
        {"edit","InviteCmd","Команды в личке"},{"list","InviteNames","Список для личных сообщений"}}},
    {key="Leader",text="Автопередача лидерства",fields={
        {"people","LeadMode","От кого"},{"edit","LeadCmd","Команды передачи лидерства"},{"list","LeadNames","Список передачи лидерства"}}},
    {key="Exit",text="Автовыход",fields={
        {"map","ExitMode","Карты для выхода по личному сообщению"},{"edit","ExitCmd","Команды выхода"},{"list","ExitMaps","Карты для выхода"}}}
}
HUD.acceptPrefDefaults={InviteCmd="+",LeadCmd="!лидер",ExitCmd="!выход",InviteMode=2,LeadMode=2}
function HUD.acceptPref(key)
    local value=settings.acceptPrefs[key]
    if value~=nil then return value end
    if key=="GroupMode" or key=="RaidMode" then return settings.autoAcceptTypes.TrustedOnly and 2 or 1 end
    if key=="InvNames" or key=="LeadNames" or key=="InviteNames" then return settings.autoAcceptTrusted end
    return HUD.acceptPrefDefaults[key]
end
function HUD.sectionEnabled(key)
    local value=settings.acceptPrefs[key.."Enabled"]
    if value~=nil then return value end
    if key=="Leader" then return settings.autoAcceptTypes.Lead==true end
    if key=="Exit" then return settings.autoAcceptTypes.Leave==true end
    return true
end
function HUD.acceptItems(key,raw)
    local items={}
    for entry in (raw or HUD.acceptPref(key) or ""):gmatch("[^,;]+") do
        entry=entry:match("^%s*(.-)%s*$")
        if entry~="" then items[#items+1]=entry end
    end
    return items
end
function HUD.inAcceptList(key,name)
    local wanted=HUD.Encyclopedia.NormalizeName(clean(name))
    if not wanted then return false end
    for _,entry in ipairs(HUD.acceptItems(key)) do
        if entry:sub(1,1)~="~" and HUD.Encyclopedia.NormalizeName(entry)==wanted then return true end
    end
    return false
end
function HUD.acceptPerson(modeKey,listKey,name)
    local mode=HUD.acceptPref(modeKey) or 1
    if mode==1 then return true end
    if mode==2 then return HUD.inAcceptList(listKey,name) end
    if mode==4 and guild.IsExist() and guild.GetMember(name) then return true end
    local wanted=clean(name)
    for _,id in pairs(social.GetFriendList() or {}) do
        local f=social.GetFriendInfo(id)
        if f and (clean(f.name)==wanted or clean(f.altName)==wanted) then return true end
    end
    return false
end
function HUD.acceptMap(modeKey,listKey)
    local mode=HUD.acceptPref(modeKey) or 1
    if mode==1 then return true end
    local map=cartographer.GetCurrentMapInfo()
    if not map or not map.name then return false end
    return HUD.inAcceptList(listKey,map.name)==(mode==2)
end
function HUD.acceptInvite(api)
    local info=api.GetInviteInfo()
    local key=api==group and "GroupMode" or "RaidMode"
    if info and info.invited and HUD.acceptPerson(key,"InvNames",info.inviterName) then api.Accept() end
end
function HUD.commandMatches(key,text)
    for _,cmd in ipairs(HUD.acceptItems(key)) do if cmd==text then return true end end
    return false
end
function HUD.runAcceptCommand(e)
    if not e or e.isEcho or not e.sender or (e.senderId and e.senderId==avatar.GetId()) then return end
    if e.chatType==nil or e.chatType~=CHAT_TYPE_WHISPER then return end
    local cmd=clean(e.msg)
    local rules=settings.autoAcceptTypes
    local inRaid=raid.IsExist()
    local party=inRaid and raid or group
    if HUD.sectionEnabled("InviteOut") then
        local invite=rules.AutoInvite and HUD.commandMatches("InviteCmd",cmd) and HUD.acceptPerson("InviteMode","InviteNames",e.sender)
        if invite and party.CanInvite() then party.InviteByName(e.sender);return end
    end
    if not e.senderUniqueId or not party.IsExist() then return end
    if HUD.sectionEnabled("Leader") and HUD.commandMatches("LeadCmd",cmd) and party.IsLeader() and
        party.GetMemberInfo(e.senderUniqueId) and HUD.acceptPerson("LeadMode","LeadNames",e.sender) then
        if inRaid then raid.ChangeLeader(e.senderUniqueId) else group.SetLeader(e.senderUniqueId) end
    elseif HUD.sectionEnabled("Exit") and HUD.commandMatches("ExitCmd",cmd) and party.IsLeader(e.senderUniqueId)
        and HUD.acceptMap("ExitMode","ExitMaps") and party.CanLeave() then party.Leave() end
end
function HUD.leaveFinishedMatch()
    local progress=matchMaking.GetEventProgressInfo()
    if progress and progress.completed and HUD.acceptMap("EndMode","EndMaps") and matchMaking.CanAwayBattleEvent() then matchMaking.AwayBattleEvent() end
end
function HUD.isRaidRegistration(info,data,q)
    local function matches(value)
        local text=str(value):lower()
        return text:find("Обсерватор",1,true) or text:find("обсерватор",1,true)
            or text:find("Садрок",1,true) or text:find("садрок",1,true)
            or text:find("observator",1,true) or text:find("sadrok",1,true)
    end
    local client=info.clientData or {}
    if matches(data.text) or matches(q.text) or matches(data.destinationName) or matches(client.destinationName) then return true end
    local destination=data.destinationId or client.destinationId or data.destination or client.destination
    if not destination then destination=safeCall(function() return lfgLib.GetCurrentDestination() end) end
    if not destination then return false end
    if matches(destination) then return true end
    local description=safeCall(function() return destination:GetInfo() end)
    if description and matches(description.name) then return true end
    return matches(safeCall(function() return destination:GetPath() end))~=nil
end
function HUD.raidRegistrationStatus(message)
    if HUD.acceptRaidStatus then setTxt(HUD.acceptRaidStatus,message) end
    safeCall(function() common.LogInfo(common.GetAddonName(),"LFG: "..message) end)
end
function HUD.sendRaidRegistration(send,...)
    HUD.raidRegistrationSent=HUD.tick
    HUD.raidRegistrationStatus("Выбранная роль отправлена. Ожидаю ответ игры.")
    local ok,result=pcall(send,...)
    if not ok or result==false then
        HUD.raidRegistrationSent=nil
        HUD.raidRegistrationStatus("Клиент отклонил отправку выбранной роли.")
    end
end
function HUD.answerRaidVote(event)
    if not event then return end
    if not HUD.isRaidRegistration({}, {destinationId=event.destination}, {}) then return end
    local roles={}
    local rules=settings.autoAcceptTypes
    if rules.Damage then roles[#roles+1]=ENUM_LFGRole_DamageDealer end
    if rules.Heal then roles[#roles+1]=ENUM_LFGRole_Healer end
    if rules.Tank then roles[#roles+1]=ENUM_LFGRole_Tank end
    if #roles>0 then HUD.sendRaidRegistration(lfgLib.VoteYes,roles) end
end
function HUD.answerQueue(e)
    if not e or not e.id then return end
    local info=questionLib.GetInfo(e.id)
    local q=info and info.questionData
    local data=q and (q.questionCustomData or q)
    if not data or info.isObserver then return end
    local kind=data.sysType or data.type or q.sysType or info.type
    local rules=settings.autoAcceptTypes
    local raidRegistration=rules.RaidRegistration and HUD.isRaidRegistration(info,data,q)
    if kind=="ENUM_QuizQuestionType_CHOICE_ROLES" and (rules.Roles or raidRegistration) then
        local mask=0
        for _,role in ipairs({{"Damage",ENUM_LFGRole_DamageDealer,4},{"Heal",ENUM_LFGRole_Healer,2},{"Tank",ENUM_LFGRole_Tank,1}}) do
            if rules[role[1]] and role[2]~=nil then
                local available=not raidRegistration and lfgLib.IsRoleAvailable(role[2])
                if raidRegistration or (available and available.success) then mask=mask+role[3] end
            end
        end
        if mask>0 then
            if raidRegistration then HUD.sendRaidRegistration(questionLib.SendData,e.id,{choice=1,roles=mask})
            else questionLib.SendData(e.id,{choice=1,roles=mask}) end
        end
    elseif kind=="ENUM_QuizQuestionType_UNSPECIFIC" then
        local text=clean(data.text or q.text)
        local registrationPrompt=raidRegistration and (text:find("регистрац",1,true) or text:find("Регистрац",1,true) or text:find("очеред",1,true))
        if (rules.Match or registrationPrompt) and not text:find("пассажирское место Молнии",1,true) then questionLib.SendData(e.id,{choice=1}) end
    end
end
HUD.acceptOptions={
    {key="Purgatory",text="Воскресать из чистилища, как только доступно",
        event="EVENT_READY_FOR_FINALLY_RESPAWN",run=function()
            if avatar.IsReadyForFinallyRespawn() then avatar.FinallyRespawn() end
        end},
    {key="Death",text="Отправляться в чистилище при смерти вне боя",
        event="EVENT_UNIT_DEAD_CHANGED",run=function(e)
            local id=avatar.GetId()
            if id and e and e.unitId==id and object.IsDead(id) and
                not object.IsInCombat(id) and not avatar.IsInRespawn() then avatar.Respawn() end
        end},
    {key="Ready",text="Принимать проверки готовности (если не AFK)",event="EVENT_READY_CHECK_STARTED",run=function()
        if not unit.IsAfk(avatar.GetId()) then group.ReportReadyCheck(true) end
    end},
    {key="Mount",text="Принимать приглашения пассажира «Молнии»",event="EVENT_QUESTION_ADDED",run=function(e)
        if not e or not e.id then return end
        local info=questionLib.GetInfo(e.id)
        if not info or info.isObserver or info.type~="!QuizQuestion" then return end
        local data=info.questionData
        data=data and (data.questionCustomData or data)
        if data and clean(data.text):find("предлагает вам занять пассажирское место Молнии. Вы согласны?",1,true) then
            questionLib.SendData(e.id,{choice=1})
        end
    end},
    {key="Quest",text="Принимать общие задания",event="EVENT_QUEST_SHARE_INVITATION",run=function(e)
        if e.shareId then avatar.AcceptShareQuest(e.shareId) end
    end},
    {key="Res",text="Принимать запросы на воскрешение",event="EVENT_RESURRECT_REQUESTED",run=function()
        avatar.ResurrectReply(true)
    end},
    {key="Group",section="Invites",text="Приглашения в группу",event="EVENT_GROUP_INVITE",run=function() HUD.acceptInvite(group) end},
    {key="Raid",section="Invites",text="Приглашения в рейд",event="EVENT_RAID_INVITE",run=function() HUD.acceptInvite(raid) end},
    {key="TrustedOnly",section="Invites",text="Принимать приглашения только от разрешённых"},
    {key="Match",section="Queue",text="Принимать приглашение из очереди",
        event="EVENT_MATCH_MAKING_EVENT_TELEPORT_REQUEST",run=function()
            if matchMaking.InstancedEventTeleportReply then matchMaking.InstancedEventTeleportReply(true) end
        end},
    {key="AutoInvite",section="InviteOut",text="Приглашать по команде в личке"},
    {key="Lead",section="Leader",text="Передавать лидерство по команде в личке"},
    {key="Leave",section="Exit",text="Выходить из группы по команде в личке"},
    {key="MatchEnd",section="Queue",text="Покидать завершённые сражения",
        event="EVENT_MATCH_MAKING_EVENT_PROGRESS_COMPLETED_CHANGED",run=HUD.leaveFinishedMatch}
}
function HUD.renderAcceptEntries()
    local items=HUD.acceptItems(HUD.acceptEditing,clean(HUD.acceptEditorInput:GetText()))
    local offset=math.min(HUD.acceptListOffset or 0,math.max(0,math.floor((#items-1)/8)*8))
    HUD.acceptListOffset=offset
    for i,w in ipairs(HUD.acceptEntryRows) do
        local name=items[offset+i]
        w:Show(name~=nil)
        if name then w:SetVariant(name:sub(1,1)=="~" and 0 or 1);setBtn(w,(name:gsub("^~",""))) end
    end
    HUD.acceptListPrev:Show(offset>0)
    HUD.acceptListNext:Show(offset+8<#items)
end
function HUD.paintAcceptCheck(check,enabled)
    paintBlueCheck(check,enabled,true)
end
function HUD.renderAccept()
    local visible=HUD.page=="Accept"
    HUD.acceptPanel:Show(visible)
    HUD.sidebarPageTitle:Show(not visible)
    if not visible then return end
    HUD.acceptMisc:Show(not HUD.acceptOpenSection)
    local y=HUD.acceptOpenSection and 54 or 301
    for _,section in ipairs(HUD.acceptSections) do
        local open=HUD.acceptOpenSection==section.key
        pos(section.button,12,y,542,33)
        setBtn(section.button,(open and "- " or "+ ")..section.text)
        section.body:Show(open)
        if open then
            pos(section.body,12,y+38,542,section.height)
            HUD.paintAcceptCheck(section.toggle,HUD.sectionEnabled(section.key))
            for _,field in ipairs(section.fields) do
                local kind,key,caption=unpack(field)
                if kind=="people" or kind=="map" then
                    local modes=kind=="map" and HUD.mapModes or HUD.peopleModes
                    setBtn(field.widget,caption.."  /  "..modes[HUD.acceptPref(key) or 1])
                elseif kind=="list" then
                    local items=HUD.acceptItems(key)
                    local count=0
                    for _,item in ipairs(items) do if item:sub(1,1)~="~" then count=count+1 end end
                    setBtn(field.widget,caption.."  ("..count.." / "..#items..")")
                end
            end
        end
        y=y+40+(open and section.height or 0)
    end
    for key,check in pairs(HUD.acceptButtons) do HUD.paintAcceptCheck(check,settings.autoAcceptTypes[key]==true) end
    HUD.acceptEditor:Show(HUD.acceptEditing~=nil)

end
HUD.screenDirections={"Вправо","Влево","Вниз","Вверх"}
HUD.screenSources={"Любой","Я","Кроме меня","Враг","Союзник"}
HUD.screenKinds={"Все эффекты","Баф","Дебаф"}
HUD.screenDraft={timer=true,stacks=true,target=false}
function HUD.selectScreenContainer(container)
    HUD.screenContainer=container
    HUD.screenIndex=0
    for _,i in ipairs(HUD.screenPanelIds) do
        local f=HUD.screenForm(i)
        if (f.container or 1)==container then HUD.screenIndex=i;break end
    end
    HUD.screenMode="container"
    HUD.screenSelection=nil
end
function HUD.stopScreenArrange()
    if not HUD.screenArrange then return end
    HUD.screenArrange=false
    HUD.drawScreenBuffs()
end
function HUD.renderScreenSettings()
    local visible=HUD.page=="ScreenBuffs"
    if not visible or not settings.screenEnabled then HUD.stopScreenArrange() end
    if HUD.settingsFrame.SetFade then HUD.settingsFrame:SetFade(visible and HUD.screenArrange and .35 or 1) end
    local placement=HUD.settingsFrame:GetPlacementPlain()
    local width=visible and 1040 or (HUD.page=="Builds" and HUD.buildExpanded and 1250 or 838)
    local screen=safeCall(common.GetPosConverterParams) or {}
    local x,y=placement.posX or 0,placement.posY or 0
    if screen.fullVirtualSizeX and screen.fullVirtualSizeX>0 then
        x=math.max(0,math.min(x,screen.fullVirtualSizeX-width))
    end
    if screen.fullVirtualSizeY and screen.fullVirtualSizeY>0 then
        y=math.max(0,math.min(y,screen.fullVirtualSizeY-placement.sizeY))
    end
    if placement.sizeX~=width or placement.posX~=x or placement.posY~=y then
        pos(HUD.settingsFrame,x,y,width,placement.sizeY)
    end
    pos(HUD.settingsToolbar,0,0,width,40)
    pos(HUD.settingsHeader,6,5,width-331,30)
    pos(HUD.previewButton,width-319,5,128,30)
    pos(HUD.partyButton,width-185,5,128,30)
    pos(HUD.settingsClose,width-39,5,30,30)
    pos(HUD.settingsDivider,7,39,width-15,1)
    pos(HUD.settingsBody,229,0,width-238,822)
    HUD.screenPanel:Show(visible)
    if not visible then return end
    if not HUD.screenPanelNumbers[HUD.screenIndex] and (HUD.screenIndex~=0 or not HUD.screenContainer) then
        HUD.selectScreenContainer(math.min(1,settings.screenContainers))
    end
    local w=HUD.screenControls
    local f=HUD.screenForm(HUD.screenIndex)
    if w.editingPanel~=HUD.screenIndex then
        w.editingPanel=HUD.screenIndex
        w.panelName:SetText(ws(f.name or ""))
    end
    local function state(on) return on and "ВКЛ" or "ВЫКЛ" end
    w.Enable:Show(false)
    pos(w.Arrange,10,10,746,31)
    setBtn(w.Enable,"Экранные бафы: "..state(settings.screenEnabled))
    HUD.toggleLabel(w.Precise,"Точная проверка имён бафов",settings.screenPreciseNames)
    HUD.toggleLabel(w.Arrange,"Расстановка на экране",HUD.screenArrange)
    local current=HUD.screenIndex==0 and HUD.screenContainer or f.container or 1
    HUD.screenContainer=current
    setBtn(w.Container,"Контейнер "..current.."  v")
    setBtn(w.Form,(f.name or ("Панель "..(HUD.screenPanelNumbers[HUD.screenIndex] or 1))).."  v")
    HUD.toggleLabel(w.PanelOn,"Панель",f.enabled~=false)
    setBtn(w.Direction,HUD.screenDirections[f.direction or 1])
    local d=HUD.screenDraft
    setBtn(w.Precision,({"Таймер: секунды","Десятые в конце","Десятые всегда"})[d.precision or 1])
    for _,field in ipairs({"gapY","opacity","coolOpacity"}) do setTxt(w[field],tostring(f[field] or (field=="gapY" and f.gap or field=="coolOpacity" and 60 or 100))) end
    setBtn(w.MapReset,"Сброс на карте: "..state(settings.screenResetMap))
    for _,key in ipairs({"size","gap","columns"}) do setTxt(w[key],tostring(f[key])) end
    for key,field in pairs({Active="enabled",Timer="timer",Stacks="stacks",Blink="blink"}) do
        paintBlueCheck(w.checks[key],(key=="Active" and d.enabled~=false) or d[field]==true,true)
    end
    for _,entry in ipairs(HUD.filterLabels) do paintBlueCheck(w.checks[entry[1]],HUD.ruleFilters(d)[entry[1]]==true,true) end
    local nodes={}
    for c=1,settings.screenContainers do
        nodes[#nodes+1]={caption="Контейнер "..c,container=c}
        if current==c then
            for _,id in ipairs(HUD.screenPanelIds) do
                local form=HUD.screenForm(id)
                if (form.container or 1)==c then
                    nodes[#nodes+1]={caption=form.name or "Панель "..HUD.screenPanelNumbers[id],form=id}
                    if id==HUD.screenIndex then
                        local names={}
                        for name,rule in pairs(settings.screenBuffRules) do
                            if rule.form==id then names[#names+1]=name end
                        end
                        table.sort(names,function(a,b) return settings.screenBuffRules[a].order<settings.screenBuffRules[b].order end)
                        for _,name in ipairs(names) do nodes[#nodes+1]={caption=settings.screenBuffRules[name].name or name,buff=name} end
                    end
                end
            end
        end
    end
    HUD.screenNodes=nodes
    HUD.screenPage=0
    pos(w.treeRows,0,0,265,math.max(38,#nodes*38))
    for i=#w.rows+1,#nodes do w.rows[i]=w.newRow(i) end
    for i,row in ipairs(w.rows) do
        local node=nodes[HUD.screenPage*10+i]
        row[1]:Show(node~=nil)
        row[2]:Show(node~=nil)
        if node then
            local indent=node.container and 8 or node.form and 17 or 29
            pos(row[1],indent-7,(i-1)*38,236-indent+7,33)
            local texture=node.buff and HUD.catalogTexture({name=node.caption})
            row.icon:Show(texture~=nil and pcall(function() row.icon:SetBackgroundTexture(texture) end))
            setBtn(row[1],node.caption)
            row[1]:SetVariant((node.buff and node.buff==HUD.screenSelection or node.form==HUD.screenIndex and HUD.screenMode=="panel" or node.container==current and HUD.screenMode=="container") and 1 or 0)
        end
    end

    w.Form:Show(false);w.Container:Show(false)
    for _,key in ipairs({"NewForm","NewContainer","NewBuff"}) do w[key]:Show(HUD.screenMenu==true) end
    w.NewBuff:Show(HUD.screenMenu==true and HUD.screenIndex>0)
    w.NewForm:Show(HUD.screenMenu==true and current>0)
    local effect=HUD.screenMode=="effect"
    w.formBody:Show(not effect and HUD.screenMode~="container")
    w.effectBody:Show(effect)
    w.containerInfo:Show(HUD.screenMode=="container")
    setTxt(w.containerInfo,current>0 and ("Контейнер "..current.."  /  Добавьте панель или выберите её слева.")
        or "Нажмите «Добавить», чтобы создать первый контейнер.")

end
function HUD.settingsModuleDisabled()
    local setting=HUD.sidebarModuleSettings[HUD.selectedSidebar]
    return setting~=nil and settings[setting]~=true
end
function HUD.renderManualMarkList()
    local names={}
    for name in pairs(settings.manualMarkNames) do names[#names+1]=name end
    table.sort(names)
    local rows=HUD.manualMarkListRows
    local page=math.max(0,math.min(HUD.manualMarkPage or 0,math.ceil(#names/#rows)-1))
    HUD.manualMarkPage=page
    HUD.manualMarkListPrev:Show(page>0)
    HUD.manualMarkListNext:Show((page+1)*#rows<#names)
    setTxt(HUD.manualMarkListTitle,"Отмеченные цели  ("..#names..")")
    for i,row in ipairs(rows) do
        local name=names[page*#rows+i]
        row.name=name
        row.label:Show(name~=nil)
        row.remove:Show(name~=nil)
        if name then
            local style=HUD.manualMarkStyle(settings.manualMarkNames[name])
            setTxt(row.label,name.."  /  "..(style and style.label or "Метка"))
        end
    end
end
function HUD.renderManualMarkPanel()
    local panel=HUD.manualMarkPanel
    if not panel then return end
    local vertical=settings.manualMarkVertical
    local place=panel:GetPlacementPlain()
    place.sizeX=vertical and 48 or #HUD.manualMarkButtons*34+10
    place.sizeY=vertical and (23+#HUD.manualMarkButtons*29) or 52
    panel:SetPlacementPlain(place)
    pos(HUD.manualMarkGrip,0,0,place.sizeX,19)
    for i,chip in ipairs(HUD.manualMarkButtons) do
        pos(chip,vertical and 8 or 4+(i-1)*34,vertical and 22+(i-1)*29 or 22,32,27)
    end
    panel:Show(settings.manualMarksEnabled and settings.manualMarkPanelVisible)
end
local function renderSettings()
    if not HUD.settingsFrame then return end
    local disabled=HUD.settingsModuleDisabled()
    HUD.show(HUD.settingsBody,not disabled)
    HUD.show(HUD.disabledSettings,disabled)
    local active=HUD.sectionsByKey[HUD.selectedSidebar]
    local currentTabs=active.pages
    local visibleTab={}
    for i,t in ipairs(currentTabs) do visibleTab[t]=i end
    for _,t in ipairs(tabs) do
        local btn=HUD.widgets.tabs[t]
        local index=visibleTab[t]
        HUD.show(btn,index~=nil and #currentTabs>1)
        if index and #currentTabs>1 then
            local width=math.floor((566-6*(#currentTabs-1))/#currentTabs)
            pos(btn,17+(index-1)*(width+6),73,width,28)
            HUD.variant(btn,t==HUD.page)
        end
    end
    for _,entry in ipairs(HUD.sidebarSections) do
        local tab=HUD.sidebarNav[entry.key]
        HUD.variant(tab,active==entry)
        local check=HUD.sidebarChecks[entry.key]
        if check then paintBlueCheck(check,settings[HUD.sidebarModuleSettings[entry.key]]==true,true) end
    end
    setTxt(HUD.sidebarPageTitle,active.text)
    local preview=HUD.viewMode~="party"

    HUD.variant(HUD.previewButton,preview)
    HUD.variant(HUD.partyButton,not preview)
    for _,category in pairs(HUD.widgets.overviewCategory) do HUD.show(category,false) end
    local general=(HUD.page=="General")
    local layoutPage=(HUD.page=="Layout")
    local sharePage=(HUD.page=="Share")
    local markPage=(HUD.page=="TargetMark")
    local overviewPage=(HUD.page=="Overview")
    local drPage=(HUD.page=="Diminishing")
    local listPage=HUD.page=="Effects" or HUD.page=="Alerts" or HUD.page=="Cooldowns"
    local targetCooldowns=HUD.page=="Cooldowns" and HUD.settingsContext=="target"
    HUD.show(HUD.widgets.hint,HUD.page~="Notices" and HUD.page~="ScreenBuffs" and HUD.page~="Accept" and HUD.page~="Sounds" and not targetCooldowns and not overviewPage and not drPage and HUD.page~="Encyclopedia" and HUD.page~="Filters")
    local mobCooldowns=HUD.targetProfile=="mob"
    local playersTab=HUD.widgets.overviewCategory.enemy
    local mobsTab=HUD.widgets.overviewCategory.mob
    HUD.show(playersTab,targetCooldowns)
    HUD.show(mobsTab,targetCooldowns)
    if targetCooldowns then
        setBtn(mobsTab,ROSTER_MODE_LABELS.mob)
        setBtn(playersTab,"Игроки")
        playersTab:SetVariant(mobCooldowns and 0 or 1)
        mobsTab:SetVariant(mobCooldowns and 1 or 0)
        pos(mobsTab,161,106,134,28)
    end
    if HUD.page=="Effects" and HUD.settingsContext=="target" then
        HUD.show(HUD.widgets.hint,false)
        for i,mode in ipairs({"ally","mob"}) do
            local tab=HUD.widgets.overviewCategory[mode]
            pos(tab,17+(i-1)*144,106,134,28)
            setBtn(tab,mode=="ally" and "Игроки" or ROSTER_MODE_LABELS[mode])
            tab:SetVariant(mode==HUD.overviewEditMode and 1 or 0)
            HUD.show(tab,true)
        end
    end
    HUD.show(HUD.widgets.cooldownPriorityTitle,HUD.page=="Cooldowns")
    HUD.show(HUD.widgets.edit,false)
    HUD.show(HUD.widgets.add,false)
    HUD.show(HUD.widgets.remove,false)
    HUD.show(HUD.widgets.count,listPage)
    HUD.show(HUD.widgets.effectKindButton,false)
    if HUD.page=="Effects" then
        setTxt(HUD.widgets.hint,HUD.settingsContext=="target" and
            "Общий список эффектов для врагов, союзников и мобов. Введи эффект один раз." or
            "Эффекты своей пати. Отдельны от общего списка Обзора.")
    end
    for _,w in ipairs(HUD.widgets.list) do HUD.show(w,listPage) end
    for i,w in ipairs(HUD.widgets.deleteButtons) do
        HUD.show(w,false)
        HUD.show(HUD.widgets.cooldownSliders[i],false)
        HUD.show(HUD.widgets.cooldownPriorityValues[i],false)
        HUD.show(HUD.widgets.cooldownSideButtons[i],false)
        HUD.widgets.cooldownSliderItems[i]=nil
    end
    local flashPage=(HUD.page=="Effects")
    HUD.show(HUD.widgets.effectSummary,flashPage)
    for _,w in ipairs(HUD.widgets.contextEffectTune or {}) do HUD.show(w,flashPage) end
    for _,w in ipairs(HUD.widgets.contextCdTune or {}) do HUD.show(w,HUD.page=="Cooldowns") end
    if flashPage then
        setTxt(HUD.widgets.contextEffectSizeLabel,"Размер бафов: "..tostring(
            HUD.settingsContext=="party" and settings.buffIconSize or settings.overviewBuffIconSize).." px")
        setTxt(HUD.widgets.contextEffectGapLabel,"Отступ бафов: "..tostring(
            HUD.settingsContext=="party" and settings.partyBuffIconGap or settings.overviewBuffIconGap).." px")
    elseif HUD.page=="Cooldowns" then
        setTxt(HUD.widgets.contextCdSizeLabel,"Размер КД: "..tostring(
            HUD.settingsContext=="party" and settings.iconSize or settings.overviewCooldownIconSize).." px")
        setTxt(HUD.widgets.contextCdGapLabel,"Отступ КД: "..tostring(
            HUD.settingsContext=="party" and settings.partyCooldownIconGap or settings.overviewCooldownIconGap).." px")
    end
    for _,w in ipairs(HUD.widgets.effectColumnHeaders) do HUD.show(w,flashPage) end
    for _,w in ipairs(HUD.widgets.effectSelectButtons) do HUD.show(w,false) end
    for _,w in ipairs(HUD.widgets.effectSelectionMarks) do HUD.show(w,false) end
    for _,u in ipairs(HUD.widgets.effectSideUi) do HUD.show(u,false) end
    for _,u in ipairs(HUD.widgets.effectFlashUi) do paintBlueCheck(u,false,false) end
    for _,u in ipairs(HUD.widgets.effectFrameUi) do paintBlueCheck(u,false,false) end
    for _,w in ipairs(HUD.widgets.effectMiniIcons) do HUD.show(w,false) end
    for _,w in ipairs(HUD.widgets.effectMiniFallbacks) do HUD.show(w,false) end
    for _,w in ipairs(HUD.widgets.flashColorButtons) do HUD.show(w,false) end
    for _,w in ipairs(HUD.widgets.flashSwatches) do HUD.show(w,false) end
    for _,w in ipairs({HUD.widgets.flashHint,HUD.widgets.flashSelection,
        HUD.widgets.flashHex,HUD.widgets.flashApply,HUD.widgets.flashSwatch,
        HUD.widgets.flashSpeed,HUD.widgets.flashSpeedDec,
        HUD.widgets.flashSpeedInc,HUD.widgets.flashSpeedRange}) do HUD.show(w,flashPage) end
    HUD.show(HUD.widgets.effectScopeButton,false)
    if HUD.widgets.openEncyclopedia then HUD.show(HUD.widgets.openEncyclopedia,listPage) end
    HUD.show(HUD.widgets.saveAssignments,listPage)
    if listPage then setBtn(HUD.widgets.saveAssignments,"Сохранить назначения") end
    if flashPage then
        setBtn(HUD.widgets.effectScopeButton,HUD.settingsContext=="party" and "СВОЯ ПАТИ" or "ОБЩИЙ ОБЗОР")
    end
    HUD.show(HUD.widgets.flashFrameToggle,false)
    HUD.show(HUD.widgets.prevPage,listPage)
    HUD.show(HUD.widgets.nextPage,listPage)
    HUD.show(HUD.raidSettingsScroll,general)
    HUD.show(HUD.raidContent,general)
    if general then
        local expanded=HUD.raidSettingsExpanded
        HUD.show(HUD.raidSizePanel,expanded)
        if HUD.raidContentExpanded~=expanded then
            HUD.raidContentExpanded=expanded
            pos(HUD.raidContent,0,0,574,expanded and 798 or 680)
            HUD.raidSettingsScroll:ForceReposition()
            if not expanded then HUD.raidSettingsScroll:SetContainerOffset(0) end
        end
        HUD.variant(HUD.raidSettingsToggle,expanded)
        setBtn(HUD.raidSettingsToggle,expanded and "Свернуть размеры панели и иконок" or "+  Размеры панели и иконок")
        HUD.show(HUD.widgets.hint,false)
        HUD.toggleLabel(HUD.widgets.raidControls[1],"Группа 1–6",settings.raidShow1)
        HUD.toggleLabel(HUD.widgets.raidControls[2],"Группа 7–12",settings.raidShow2)
        paintBlueCheck(HUD.widgets.nativeRaidCheck,settings.showNativeRaid~=false,true)
    end
    HUD.show(HUD.widgets.previewTip,false)
    local layoutTop=82
    for i,group in ipairs(HUD.widgets.layoutPanels) do
        HUD.show(group.group,layoutPage)
        if layoutPage then
            local enabled=(i==1 and settings.showGroup) or (i==2 and settings.showEnemyRoster)
            local height=enabled and 258 or 86
            pos(group.group,17,layoutTop,566,height)
            HUD.show(group.box,enabled)
            HUD.show(group.disabled,not enabled)
            layoutTop=layoutTop+height+15
        end
    end
    HUD.show(HUD.widgets.layoutGuide,layoutPage)
    if layoutPage then
        HUD.show(HUD.widgets.hint,false)
        pos(HUD.widgets.layoutGuide,22,layoutTop,553,58)
        HUD.toggleLabel(HUD.widgets.layoutLock,"Перемещение рейда",settings.dragUnlocked)
        HUD.toggleLabel(HUD.widgets.layoutTargetLock,"Перемещение целей",settings.overviewDragUnlocked)
        for _,key in ipairs(HUD.layoutEditorKeys) do
            setTxt(HUD.widgets.layoutValues[key],tostring(settings[HUD.layoutEditor[key].setting]).." px")
        end
    end
    HUD.renderAccept()
    HUD.renderScreenSettings()
    HUD.renderBuilds()
    HUD.renderStats()
    HUD.show(HUD.petPanel,HUD.page=="Pets")
    if HUD.page=="Pets" then
        HUD.show(HUD.widgets.hint,false)
        for key,check in pairs(HUD.petChecks) do
            paintBlueCheck(check,settings.petBlockedClasses[key]==true,true)
        end
    end
    HUD.renderNotices()
    HUD.renderSounds()
    for _,w in ipairs(HUD.widgets.shareControls or {}) do HUD.show(w,sharePage) end
    for _,w in ipairs(HUD.widgets.markControls or {}) do HUD.show(w,markPage) end
    for _,w in ipairs(HUD.widgets.overviewControls or {}) do HUD.show(w,overviewPage) end
    for _,w in ipairs(HUD.widgets.targetFilterControls) do HUD.show(w,HUD.page=="Filters") end
    if HUD.page=="Filters" and not HUD.targetFiltersLoaded then
        for suffix,widget in pairs(HUD.widgets.targetFilters) do
            local names={}
            for value in pairs(settings["target"..suffix]) do names[#names+1]=value end
            table.sort(names)
            widget:SetText(ws(table.concat(names,"; ")))
        end
        HUD.targetFiltersLoaded=true
    end
    for _,w in ipairs(HUD.widgets.drControls) do HUD.show(w,drPage) end
    HUD.show(HUD.widgets.drToggle,false)
    if drPage then
        setBtn(HUD.widgets.drToggle,"Диминишинг в целях: "..(settings.overviewShowDiminishing and "ВКЛ" or "ВЫКЛ"))
        setTxt(HUD.widgets.drSize,"Размер иконок: "..settings.overviewDiminishingIconSize.." px")
        HUD.toggleLabel(HUD.widgets.drTimerToggle,"Таймеры",settings.drShowTimers)
        HUD.toggleLabel(HUD.widgets.drBlinkToggle,"Мигание иммунитета",settings.drBlink)
        for kind,control in pairs(HUD.widgets.drKinds) do
            HUD.toggleLabel(control,HUD.drLabels[kind],settings.drKinds[kind]~=false)
        end
    end
    HUD.renderEncyclopedia()
    HUD.renderAssignmentPicker()
    local itemPage=HUD.page=="Items"
    HUD.show(HUD.itemOverlaySettings,itemPage)
    HUD.show(HUD.inspectLabel,itemPage and settings.itemOverlayEnabled)
    HUD.show(HUD.itemLegend,itemPage and settings.itemOverlayEnabled)
    if itemPage then pos(HUD.itemOverlaySettings,17,92,566,settings.itemOverlayEnabled and 270 or 54) end
    HUD.toggleLabel(HUD.itemOverlaySwitch,"Подписи предметов",settings.itemOverlayEnabled)
    if itemPage then HUD.show(HUD.widgets.hint,false) end
    for _,field in ipairs(HUD.itemOverlayFields) do
        paintBlueCheck(field.check,not settings.itemOverlayHidden[field.key],itemPage and settings.itemOverlayEnabled)
        HUD.show(field.label,itemPage and settings.itemOverlayEnabled)
    end
    local minimapPage=HUD.page=="Minimap"
    HUD.show(HUD.minimapSettings,minimapPage)
    HUD.toggleLabel(HUD.widgets.minimapToggle,"Союзники на миникарте",settings.minimapAllies)
    HUD.toggleLabel(HUD.widgets.dominationMapToggle,"Бафы Доминиона",settings.minimapDomination)
    if minimapPage then HUD.show(HUD.widgets.hint,false) end
    local manualPage=HUD.page=="ManualMarks"
    HUD.show(HUD.manualMarkSettings,manualPage)
    if manualPage then HUD.show(HUD.widgets.hint,false) end
    HUD.renderManualMarkPanel()
    local panelVisible=settings.manualMarksEnabled and settings.manualMarkPanelVisible
    setBtn(HUD.widgets.manualMarksToggle,panelVisible and "Скрыть панель" or "Показать панель")
    if manualPage then HUD.renderManualMarkList() end
    setBtn(HUD.widgets.manualMarksVertical,settings.manualMarkVertical and "Расположение: вертикально" or "Расположение: горизонтально")
    for _,field in ipairs(HUD.manualMarkFields) do
        setTxt(field.label,field.caption.."  "..(settings[field.key]/field.divisor))
    end
    if not markPage then HUD.markMenuOpen=false end
    HUD.show(HUD.widgets.markMenu,markPage and HUD.markMenuOpen==true)
    HUD.show(HUD.widgets.markEnabled,false)
    if markPage then
        local prof=selectedMarkProfile()
        local st=MARK_STYLES[prof.style] or MARK_STYLES.classic
        setTxt(HUD.widgets.hint,"Метка над выбранной целью. Подходит для игроков и мобов.")
        setBtn(HUD.widgets.markEnabled,"3D-МЕТКА: "..(settings.showTargetMark and "ВКЛ" or "ВЫКЛ"))
        for key,row in pairs(HUD.widgets.markChoices) do row:SetVariant(key==prof.style and 1 or 0) end
        setBtn(HUD.widgets.markStyle,"Стиль: "..st.label.."  v")
        setBtn(HUD.widgets.markColorMode,"Цвет: "..(prof.colorMode=="class" and "по классу" or "свой"))
        HUD.toggleLabel(HUD.widgets.markPulse,"Пульсация",prof.pulse)
        setTxt(HUD.widgets.markScaleLabel,"Размер: "..tostring(prof.size).."%")
        setTxt(HUD.widgets.markXLabel,"Смещение X: "..tostring(prof.offsetX).." px")
        setTxt(HUD.widgets.markYLabel,"Высота: "..string.format("%.1f",prof.offsetY/10).." м")
        HUD.show(HUD.widgets.markHex,prof.colorMode=="custom")
        HUD.show(HUD.widgets.markHexApply,prof.colorMode=="custom")
        if HUD.markHexDisplayedKind~="universal" then
            HUD.widgets.markHex:SetText(ws(prof.color))
            HUD.markHexDisplayedKind="universal"
        end
        HUD.tint(HUD.widgets.markSwatch,color(prof.color))
        -- Texture previews were empty white squares in some Allods clients;
        -- a clear style label is more useful. The real marker is shown in 3D.
        setTxt(HUD.widgets.markPreview,st.label.." — одна метка на любой цели.\nРазмеры и пропорции восстановлены по BuffAnnounce; высота регулируется отдельно.")
        setTxt(HUD.widgets.markStatus,HUD.selectedTargetError and ("TARGET: "..HUD.selectedTargetError) or HUD.markError and ("Статус: "..HUD.markError) or
            HUD.markInfo or "Выбери любую цель — общая метка появится на ней.")
    end
    local editOverviewBuff=overviewPage and settings.overviewClassBuffMode
    HUD.show(HUD.widgets.overviewClassBuffInput,editOverviewBuff)
    HUD.show(HUD.widgets.overviewClassBuffApply,editOverviewBuff)
    if editOverviewBuff and HUD.displayedOverviewClassBuff~=settings.overviewClassBuffName then
        HUD.widgets.overviewClassBuffInput:SetText(ws(settings.overviewClassBuffName))
        HUD.displayedOverviewClassBuff=settings.overviewClassBuffName
    elseif not editOverviewBuff then
        HUD.displayedOverviewClassBuff=nil
    end
    if overviewPage then
        pos(HUD.widgets.overviewClass,17,187,editOverviewBuff and 207 or 566,32)
        HUD.toggleLabel(HUD.widgets.overviewClick,"Выбирать цель левой кнопкой мыши",settings.overviewClickTarget)
        setBtn(HUD.widgets.overviewClass,"Значок цели: "..(settings.overviewShowAspect==true and "аспект"
            or editOverviewBuff and "свой баф" or settings.overviewShowClass and "класс" or "скрыт"))
        HUD.toggleLabel(HUD.widgets.overviewArmor,"Броня в целях",settings.overviewShowArmor)
        HUD.toggleLabel(HUD.widgets.overviewPercent,"Здоровье в процентах",settings.overviewShowHpPercent)
        paintBlueCheck(HUD.widgets.overviewPetsCheck,settings.overviewShowPets==true,true)
        HUD.widgets.overviewWidthValue:SetText(ws(tostring(settings.overviewWidth)))
        HUD.widgets.overviewHeightValue:SetText(ws(tostring(settings.overviewRowHeight)))
        HUD.widgets.overviewGapValue:SetText(ws(tostring(settings.overviewRowGap)))
        HUD.widgets.overviewCountValue:SetText(ws(tostring(settings.overviewPageSize)))
        HUD.widgets.overviewClassIconValue:SetText(ws(tostring(settings.overviewClassIconSize)))
        HUD.widgets.overviewArmorIconValue:SetText(ws(tostring(settings.overviewArmorIconSize)))
        HUD.widgets.overviewDarkenValue:SetText(ws(tostring(settings.overviewDarken)))
        HUD.widgets.overviewGradientValue:SetText(ws(tostring(settings.overviewGradient)))
        setTxt(HUD.widgets.overviewBuffSizeLabel,"Бафы: "..tostring(settings.overviewBuffIconSize).." px")
        setTxt(HUD.widgets.overviewBuffGapLabel,"Шаг бафов: "..tostring(settings.overviewBuffIconGap))
        setTxt(HUD.widgets.overviewCdGapLabel,"Шаг КД: "..tostring(settings.overviewCooldownIconGap))
    end
    if sharePage then
        setBtn(HUD.widgets.shareScopeButton,"Экспорт: "..shareLabel(HUD.shareExportScope))
        setBtn(HUD.widgets.shareModeButton,"Импорт: "..(HUD.shareImportMode=="merge" and "ОБЪЕДИНИТЬ" or "ЗАМЕНИТЬ"))
        setTxt(HUD.widgets.shareStatus,HUD.shareStatus)
        -- Place success/error feedback immediately below the export button;
        -- on smaller screens the status widget at the bottom may be off-screen.
        setTxt(HUD.widgets.shareExportHelp,HUD.shareStatus)
        setTxt(HUD.widgets.hint,"Код Hoshi HUD (APH1). Для обмена используйте тот же формат.")
    end
    local cooldownPage=(HUD.page=="Cooldowns")
    HUD.show(HUD.widgets.cdEntryModeButton,false)
    HUD.show(HUD.widgets.cdEntryHelp,false)
    HUD.show(HUD.widgets.cdScopeButton,false)
    if cooldownPage then setBtn(HUD.widgets.cdScopeButton,
        HUD.settingsContext=="party" and "КД: СВОЯ ПАТИ" or ("КД: "..(PROFILE_CAPTION[HUD.targetProfile] or "ОБЗОР"))) end
    local alertPage=(HUD.page=="Alerts")
    for _,w in ipairs({HUD.widgets.alertControlsButton,HUD.widgets.alertDispellableButton,
        HUD.widgets.alertColorButton,HUD.widgets.alertHex,HUD.widgets.alertApply,
        HUD.widgets.alertSwatch,HUD.widgets.alertHelp}) do HUD.show(w,alertPage) end
    if alertPage then
        if HUD.lastAlertHexScope~=HUD.settingsContext..":"..tostring(HUD.targetProfile) then
            HUD.widgets.alertHex:SetText(ws(settings[profileAlertOption("Color")]))
            HUD.lastAlertHexScope=HUD.settingsContext..":"..tostring(HUD.targetProfile)
        end
        HUD.toggleLabel(HUD.widgets.alertControlsButton,"Контроль",settings[profileAlertOption("Controls")])
        HUD.toggleLabel(HUD.widgets.alertDispellableButton,"Счищаемые",settings[profileAlertOption("Dispellable")])
        setBtn(HUD.widgets.alertColorButton,"Цвет тревоги: "..colorTitle(settings[profileAlertOption("Color")]))
        HUD.widgets.alertSwatch:SetBackgroundColor(color(settings[profileAlertOption("Color")]))
        setTxt(HUD.widgets.alertHelp,"Назначай тревоги в каталоге способностей.\nАвтоматически: контроль (сап, оглушение, страх) и счищаемые магические дебафы.\nЦвет HP и рамки можно задать через HEX, например #090909." )
    end
    if cooldownPage then
        setBtn(HUD.widgets.cdEntryModeButton,
            "Добавление КД: "..(settings[profileCooldownModeKey()]=="auto" and "АВТО" or "ВРЕМЯ ВРУЧНУЮ"))
        setTxt(HUD.widgets.cdEntryHelp,settings[profileCooldownModeKey()]=="auto" and
            "Введите точное название бафа или умения. Время берётся из доступных игровых данных." or
            "Введите: Название=секунды (например: Защита=45). Срабатывает при наблюдении применения.")
    end
    local editClassBuff=general and settings.showClass and settings.partyClassBuffMode
    HUD.show(HUD.widgets.partyClassBuffInput,editClassBuff)
    HUD.show(HUD.widgets.partyClassBuffApply,editClassBuff)
    if editClassBuff and HUD.displayedPartyClassBuff~=settings.partyClassBuffName then
        HUD.widgets.partyClassBuffInput:SetText(ws(settings.partyClassBuffName))
        HUD.displayedPartyClassBuff=settings.partyClassBuffName
    elseif not editClassBuff then
        HUD.displayedPartyClassBuff=nil
    end
    if general then
        pos(HUD.widgets.classButton,14,164,editClassBuff and 203 or 546,32)
        HUD.toggleLabel(HUD.widgets.partyArmorButton,"Броня",settings.showPartyArmor)
        setBtn(HUD.widgets.posButton,"Откаты по умолчанию: "..(({left="слева",right="справа",bottom="снизу"})[settings.cooldownPosition] or "справа"))
        HUD.toggleLabel(HUD.widgets.autoButton,"Показывать откаты",settings.showCooldowns)
        setBtn(HUD.widgets.classButton,"Иконка: "..(not settings.showClass and "Скрыта"
            or settings.partyClassBuffMode and "Свой баф" or "Класс"))
        HUD.toggleLabel(HUD.widgets.groupHpPercent,"Здоровье в процентах",settings.showHpPercent)
        setBtn(HUD.widgets.hpButton,"HP: "..colorTitle(settings.hpColor))
        setBtn(HUD.widgets.shieldButton,"Цвет щита: "..colorTitle(settings.shieldColor))
        setBtn(HUD.widgets.frameButton,"РАМКА: "..colorTitle(settings.frameColor))
        HUD.show(HUD.widgets.hpButton,settings.colorMode=="single")
        HUD.show(HUD.widgets.hpHex,settings.colorMode=="single")
        HUD.show(HUD.widgets.hpApply,settings.colorMode=="single")
        HUD.show(HUD.widgets.hpSwatch,settings.colorMode=="single")
        HUD.show(HUD.widgets.frameButton,settings.colorMode=="single")
        HUD.show(HUD.widgets.frameHex,settings.colorMode=="single")
        HUD.show(HUD.widgets.frameApply,settings.colorMode=="single")
        HUD.show(HUD.widgets.frameSwatch,settings.colorMode=="single")
        HUD.tint(HUD.widgets.hpSwatch,color(settings.hpColor))
        HUD.tint(HUD.widgets.shieldSwatch,color(settings.shieldColor))
        HUD.tint(HUD.widgets.frameSwatch,color(settings.frameColor))
        HUD.widgets.sizeWidthValue:SetText(ws(tostring(settings.frameWidth)))
        HUD.widgets.sizeHeightValue:SetText(ws(tostring(settings.rowHeight)))
        HUD.widgets.sizePartyClassValue:SetText(ws(tostring(settings.partyClassSize)))
        HUD.widgets.sizePartyArmorValue:SetText(ws(tostring(settings.partyArmorSize)))
        HUD.widgets.sizePartyShieldValue:SetText(ws(tostring(settings.partyShieldHeight)))
        HUD.widgets.sizeGapValue:SetText(ws(tostring(settings.rowSpacing)))
        HUD.widgets.sizeIconValue:SetText(ws(tostring(settings.iconSize)))
        HUD.widgets.sizeBuffValue:SetText(ws(tostring(settings.buffIconSize)))
        HUD.widgets.sizeBuffCountValue:SetText(ws(tostring(settings.buffIconCount)))
        setTxt(HUD.widgets.partyBuffGapLabel,"Отступ бафов: "..tostring(settings.partyBuffIconGap).." px")
        setTxt(HUD.widgets.partyCdGapLabel,"Отступ КД: "..tostring(settings.partyCooldownIconGap).." px")
        setTxt(HUD.widgets.hint,"Размер: -/+ по 1 пикселю или введи число и нажми OK / Enter. В списке эффектов нажми «Угол», чтобы переместить иконку.")
    elseif listPage then
        setTxt(HUD.widgets.hint,(HUD.settingsContext=="target" and ROSTER_MODE_LABELS[settings.rosterMode] or "Свой рейд").."  /  Назначения из каталога")
        local items=pageItems()
        local maxPage=math.max(0,math.ceil(#items/9)-1)
        HUD.listPage=math.min(HUD.listPage,maxPage)
        local offset=HUD.listPage*9
        local flashSelected=flashPage and getSelectedFlashItem(items) or nil
        for i,w in ipairs(HUD.widgets.list) do
            local v=items[offset+i]
            local visible=v~=nil
            if flashPage then
                pos(w,78,213+(i-1)*26,230,22)
                setTxt(w,v and short(v.name,27) or "")
                HUD.show(HUD.widgets.effectSelectButtons[i],visible)
                HUD.show(HUD.widgets.effectSelectionMarks[i],visible and flashSelected~=nil
                    and flashSelected.name==v.name and flashSelected.kind==v.kind)
                local scope=HUD.effectScope or "ally"
                local itemPage=(v and settings[scopedEffectKey("Buffs",scope)][v.name]) and "Buffs" or "Debuffs"
                local audience=HUD.settingsContext=="target" and HUD.audienceForMode(HUD.overviewEditMode) or nil
                local side=v and HUD.configuredEffectSide(v.name,itemPage,scope,audience) or "right"
                local rule=v and getFlashRule(itemPage,v.name,false,scope) or nil
                local enabled=rule and rule.enabled or false
                local positionButton=HUD.widgets.effectSideUi[i]
                setBtn(positionButton,HUD.effectPositions[side].short)
                HUD.show(positionButton,visible)
                paintBlueCheck(HUD.widgets.effectFlashUi[i],enabled,visible)
                paintBlueCheck(HUD.widgets.effectFrameUi[i],rule and rule.frameBlink==true,visible)
                setBtn(HUD.widgets.flashColorButtons[i],v and "..." or "")
                HUD.show(HUD.widgets.flashColorButtons[i],visible)
                HUD.show(HUD.widgets.flashSwatches[i],visible)
                HUD.tint(HUD.widgets.flashSwatches[i],color(rule and rule.color or "#5DC8C0"))
                local tex=v and HUD.catalogTexture({name=v.name,iconName=(settings.encyclopediaEntries[v.name] or {}).iconName})
                local drawn=HUD.texture(HUD.widgets.effectMiniIcons[i],tex)
                HUD.show(HUD.widgets.effectMiniIcons[i],visible and drawn==true)
                setTxt(HUD.widgets.effectMiniFallbacks[i],v and "?" or "")
                HUD.show(HUD.widgets.effectMiniFallbacks[i],visible and drawn~=true)
            else
                pos(w,cooldownPage and 78 or 56,213+(i-1)*26,cooldownPage and 279 or 520,22)
                if cooldownPage and visible then
                    local entry=settings.encyclopediaEntries[v.name] or {}
                    local texture=HUD.catalogTexture({name=v.name,iconName=entry.iconName})
                    local drawn=HUD.texture(HUD.widgets.effectMiniIcons[i],texture)
                    HUD.show(HUD.widgets.effectMiniIcons[i],drawn==true)
                    setTxt(HUD.widgets.effectMiniFallbacks[i],"?")
                    HUD.show(HUD.widgets.effectMiniFallbacks[i],drawn~=true)
                end
                if cooldownPage and visible then
                    local key=profileCooldownKey()
                    local priorities=settings.cooldownPriority[key] or {}
                    local priority=clampNum(priorities[v.name],0,100,0)
                    local slider=HUD.widgets.cooldownSliders[i]
                    slider:SetPos(priority)
                    HUD.show(slider,true)
                    local value=HUD.widgets.cooldownPriorityValues[i]
                    setTxt(value,tostring(priority))
                    HUD.show(value,true)
                    HUD.widgets.cooldownSliderItems[i]={name=v.name,key=key}
                    local side=HUD.widgets.cooldownSideButtons[i]
                    local placement=HUD.cooldownSide(key,v.name)
                    setBtn(side,({left="Слева",right="Справа",bottom="Снизу"})[placement])
                    HUD.show(side,true)
                end
                setTxt(w,v and (tostring(offset+i)..". "..short(v.name,29)..v.extra) or "")
            end
            HUD.show(HUD.widgets.deleteButtons[i],visible)
        end
        HUD.show(HUD.widgets.prevPage,HUD.listPage>0)
        HUD.show(HUD.widgets.nextPage,HUD.listPage<maxPage)
        setTxt(HUD.widgets.count,"Записей: "..tostring(#items))
        if flashPage then
            setTxt(HUD.widgets.flashHint,"Для мигания отметь иконку, рамку или обе галочки.")
            setTxt(HUD.widgets.flashSelection,"Цвет эффекта: "..(flashSelected and short(flashSelected.name,38) or "не выбран").." (нажми имя)")
            local selectedScope=HUD.effectScope or "ally"
            local selectedPage=(flashSelected and settings[scopedEffectKey("Buffs",selectedScope)][flashSelected.name]) and "Buffs" or "Debuffs"
            local rule=flashSelected and getFlashRule(selectedPage,flashSelected.name,false,selectedScope) or nil
            if flashSelected then
                local audience=HUD.settingsContext=="target" and HUD.audienceForMode(HUD.overviewEditMode) or nil
                local currentSide=HUD.configuredEffectSide(flashSelected.name,selectedPage,selectedScope,audience)
                local blink=rule and rule.enabled and (rule.frameBlink and "иконка и рамка" or "иконка")
                    or rule and rule.frameBlink and "рамка" or "выкл"
                setTxt(HUD.widgets.effectSummary,
                    (selectedScope=="ally" and "Рейд" or "Цели").."   /   "..HUD.effectPositions[currentSide].label..
                    "   /   Мигание: "..blink)
            else
                setTxt(HUD.widgets.effectSummary,
                    "Выбери эффекты из списка способностей.")
            end
            -- The full-row blink is now a checkbox next to every effect,
            -- not a separate button requiring a prior selection.
            HUD.show(HUD.widgets.flashFrameToggle,false)
            local selectedColor=rule and rule.color or (flashSelected and flashSelected.kind=="debuff" and "#FF3860" or "#FFD43B")
            if HUD.flashHexDisplayedPage~=HUD.page or HUD.flashHexDisplayedName~=(flashSelected and flashSelected.name) or HUD.flashHexDisplayedKind~=(flashSelected and flashSelected.kind) then
                HUD.widgets.flashHex:SetText(ws(selectedColor))
                HUD.flashHexDisplayedName=flashSelected and flashSelected.name or nil
                HUD.flashHexDisplayedKind=flashSelected and flashSelected.kind or nil
                HUD.flashHexDisplayedPage=HUD.page
            end
            HUD.tint(HUD.widgets.flashSwatch,color(selectedColor))
            setTxt(HUD.widgets.flashSpeed,"Фаза мигания: "..string.format("%.1f",settings[flashPeriodKey(HUD.effectScope)]):gsub("%.",",").." с")
            HUD.show(HUD.widgets.flashApply,flashSelected~=nil)
            HUD.show(HUD.widgets.flashHex,flashSelected~=nil)
        end
    end
end

local function updateSetting(add)
    local key=HUD.page=="Cooldowns" and profileCooldownKey() or HUD.page=="Alerts" and profileAlertsKey() or dataText[HUD.page]
    local raw=clean(HUD.widgets.edit:GetText())
    if raw=="" then return end
    local name=raw
    local rule=true
    if HUD.page=="Effects" then
        if add then
            -- Buff or debuff is established by object.GetBuffsInfo, not a UI toggle.
            -- New rules start on allies; enemy checkbox can independently enable it.
            settings.effectCatalog[name]=true
            if HUD.settingsContext=="target" then
                local audience=HUD.audienceForMode(HUD.overviewEditMode)
                local existed=settings.enemyTrackedBuffs[name] or settings.enemyTrackedDebuffs[name]
                if not existed then
                    for mode,flags in pairs(settings.effectAudiences) do flags[name]=mode==audience end
                else
                    settings.effectAudiences[audience][name]=true
                end
            end
            for _,page in ipairs({"Buffs","Debuffs"}) do
                local listKey=scopedEffectKey(page,HUD.effectScope)
                local sideKey=effectSideKeyForPage(page,HUD.effectScope)
                settings[listKey][name]=true
                settings[sideKey][name]=settings[sideKey][name] or "right"
            end
        else
            for _,scope in ipairs({HUD.effectScope}) do
                for _,page in ipairs({"Buffs","Debuffs"}) do
                    settings[scopedEffectKey(page,scope)][name]=nil
                    settings[effectSideKeyForPage(page,scope)][name]=nil
                    settings[flashKeyForPage(page,scope)][name]=nil
                end
            end
            local hasOther=false
            for _,scope in ipairs({"ally","enemy","viewally","mob"}) do
                if settings[scopedEffectKey("Buffs",scope)][name] or
                    settings[scopedEffectKey("Debuffs",scope)][name] then hasOther=true;break end
            end
            if not hasOther then settings.effectCatalog[name]=nil end
        end
        HUD.widgets.edit:SetText(ws(""))
        saveCfg();renderSettings();drawRoster();renderEnemyRoster()
        return
    end
    if not key then return end
    if HUD.page=="Cooldowns" then
        local n,d=raw:match("^(.-)%s*=%s*(%d+)%s*$")
        if not add then
            name=clean(raw:match("^(.-)%s*=") or raw)
        elseif settings[profileCooldownModeKey()]=="auto" then
            if n then
                setTxt(HUD.widgets.hint,"Для AUTO введи только название без =секунд")
                return
            end
            rule="auto"
        else
            if not n or not d then
                setTxt(HUD.widgets.hint,"Для ручного КД: Название=60")
                return
            end
            name=clean(n)
            rule=tonumber(d)
            if not rule or rule<1 or rule>3600 then
                setTxt(HUD.widgets.hint,"Время КД: от 1 до 3600 секунд")
                return
            end
        end
    end
    if name=="" then return end
    if add then settings[key][name]=rule else
        settings[key][name]=nil
        if HUD.page=="Cooldowns" and not settings.cooldowns[name] and not settings.overviewCooldowns[name]
            and not settings.viewAllyCooldowns[name] and not settings.mobCooldowns[name] and not settings.targetCooldowns[name] then
            for _,casts in pairs(HUD.casts) do casts[name]=nil end
        end
    end
    HUD.widgets.edit:SetText(ws(""))
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
function HUD.removeListedAssignment(item)
    if not item then return end
    local itemPage=item.page or HUD.page
    if HUD.page=="Effects" and HUD.settingsContext=="target" then
        settings.effectAudiences[HUD.audienceForMode(HUD.overviewEditMode)][item.name]=false
        for _,kind in ipairs({"buff","debuff"}) do
            local used=false
            for _,audience in ipairs({"enemy","viewally","mob","spectator"}) do
                if HUD.Encyclopedia.EffectBinding(settings,item.name,audience,kind) then used=true;break end
            end
            if not used then
                local page=kind=="buff" and "Buffs" or "Debuffs"
                settings[scopedEffectKey(page,HUD.effectScope)][item.name]=nil
            end
        end
        return
    end
    local key=HUD.page=="Effects" and scopedEffectKey(itemPage,HUD.effectScope) or
        itemPage=="Cooldowns" and profileCooldownKey() or itemPage=="Alerts" and profileAlertsKey() or dataText[itemPage]
    if HUD.page=="Effects" then
        for _,scope in ipairs({HUD.effectScope}) do
            for _,page in ipairs({"Buffs","Debuffs"}) do
                settings[scopedEffectKey(page,scope)][item.name]=nil
                settings[effectSideKeyForPage(page,scope)][item.name]=nil
                settings[flashKeyForPage(page,scope)][item.name]=nil
            end
        end
        local hasOther=false
        for _,scope in ipairs({"ally","enemy","viewally","mob"}) do
            if settings[scopedEffectKey("Buffs",scope)][item.name] or
                settings[scopedEffectKey("Debuffs",scope)][item.name] then hasOther=true;break end
        end
        if not hasOther then settings.effectCatalog[item.name]=nil end
        return
    end
    if not key then return end
    settings[key][item.name]=nil
    if itemPage=="Cooldowns" then
        if settings.cooldownOrder[key] then settings.cooldownOrder[key][item.name]=nil end
        if settings.cooldownPriority[key] then settings.cooldownPriority[key][item.name]=nil end
    end
    local flashKey=flashKeyForPage(itemPage)
    if flashKey then settings[flashKey][item.name]=nil end
    local sideKey=effectSideKeyForPage(itemPage)
    if sideKey then settings[sideKey][item.name]=nil end
    if itemPage=="Cooldowns" and not settings.cooldowns[item.name] and not settings.overviewCooldowns[item.name]
        and not settings.viewAllyCooldowns[item.name] and not settings.mobCooldowns[item.name] then
        for _,casts in pairs(HUD.casts) do casts[item.name]=nil end
    end
end
local function flashRowItem(i)
    return pageItems()[(HUD.listPage*9)+i]
end
local function selectFlashItem(item)
    if not item then return end
    HUD.flashSelectedName=item.name
    HUD.flashSelectedKind=item.kind
    HUD.flashSelectedPage=HUD.page
    HUD.flashHexDisplayedName=nil
    HUD.flashHexDisplayedKind=nil
end
-- One name may be present in both positive/negative tables. Keep the
-- existing tables for compatibility with older configurations and APH1 codes.
local function effectEnabledFor(name,scope)
    return (settings[scopedEffectKey("Buffs",scope)][name] or
        settings[scopedEffectKey("Debuffs",scope)][name])==true
end
local function eachEffectBinding(name,fn)
    -- Apply side, flash and colour only to the currently selected panel.
    local scope=HUD.effectScope or "ally"
    for _,page in ipairs({"Buffs","Debuffs"}) do
        if settings[scopedEffectKey(page,scope)][name] then fn(page,scope) end
    end
end
local function toggleEffectAudience(i,scope)
    local item=flashRowItem(i)
    if not item then return end
    if HUD.settingsContext=="target" then
        local audience=HUD.audienceForMode(HUD.overviewEditMode)
        settings.effectAudiences[audience][item.name]=not HUD.Encyclopedia.Binding(settings,item.name,audience)
        selectFlashItem(item)
        saveCfg();renderSettings();renderEnemyRoster()
        return
    end
    local enable=not effectEnabledFor(item.name,scope)
    for _,page in ipairs({"Buffs","Debuffs"}) do
        local key=scopedEffectKey(page,scope)
        settings[key][item.name]=enable and true or nil
        if enable then
            local sideKey=effectSideKeyForPage(page,scope)
            if not settings[sideKey][item.name] then settings[sideKey][item.name]="right" end
            -- Newly enabled profiles start with their own flash rules.
            -- Do not copy data from party/enemies/other target categories.
        end
    end
    HUD.effectScope=scope
    selectFlashItem(item)
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local function primaryEffectRule(item,create)
    if not item then return nil end
    local scope=HUD.effectScope or "ally"
    if not effectEnabledFor(item.name,scope) then return nil end
    local page=settings[scopedEffectKey("Buffs",scope)][item.name] and "Buffs" or "Debuffs"
    return getFlashRule(page,item.name,create,scope)
end
local function updateAllEffectRules(name,field,value)
    eachEffectBinding(name,function(page,scope)
        local rule=getFlashRule(page,name,true,scope)
        rule[field]=value
    end)
end
local function toggleEffectSide(i)
    local item=flashRowItem(i)
    if not item then return end
    if not effectEnabledFor(item.name,HUD.effectScope) then return end
    local audience=HUD.settingsContext=="target" and HUD.audienceForMode(HUD.overviewEditMode) or nil
    local current=HUD.configuredEffectSide(item.name,item.page,HUD.effectScope,audience)
    local side=HUD.effectPositions[current].next
    eachEffectBinding(item.name,function(page,scope)
        HUD.setEffectSide(item.name,page,scope,audience,side)
    end)
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local function flashRowToggle(i)
    local item=flashRowItem(i)
    if not item then return end
    selectFlashItem(item)
    local rule=primaryEffectRule(item,true)
    if not rule then return end
    rule.enabled=not rule.enabled
    if rule.enabled then rule.frameBlink=false end
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local function flashRowFrameToggle(i)
    local item=flashRowItem(i)
    if not item then return end
    selectFlashItem(item)
    local rule=primaryEffectRule(item,true)
    if not rule then return end
    rule.frameBlink=not rule.frameBlink
    if rule.frameBlink then rule.enabled=false end
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local function flashRowColor(i)
    local item=flashRowItem(i)
    if not item then return end
    selectFlashItem(item)
    local rule=primaryEffectRule(item,true)
    if not rule then return end
    updateAllEffectRules(item.name,"color",nextPalette(rule.color))
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local function applyFlashHex()
    local name=HUD.flashSelectedName
    local kind=HUD.flashSelectedKind
    local page=kind=="debuff" and "Debuffs" or kind=="buff" and "Buffs" or nil
    if not page or not name or not flashKeyForPage(page) or not effectEnabledFor(name,HUD.effectScope) then return end
    local hex=normalizedHex(clean(HUD.widgets.flashHex:GetText()))
    if not hex then
        setTxt(HUD.widgets.flashHint,"Неверный HEX. Пример: #FF00CC")
        return
    end
    updateAllEffectRules(name,"color",hex)
    saveCfg();renderSettings();drawRoster();renderEnemyRoster()
end
local refreshDragPermission
-- A check is one native button. The label forwards clicks to the same action.
local function blueCheck(parent,name,caption,x,y,w)
    return {click=make(parent,"TM_Chk",name,x,y,w,23)}
end
function HUD.checkLabel(check,parent,x,y,width,h)
    check.hit=make(parent,"TM_RowBtn","hud_CheckHit_"..check.click:GetName(),x,y,width,h)
    return check.hit
end
paintBlueCheck=function(widget,enabled,visible)
    HUD.show(widget.click,visible)
    if widget.hit then HUD.show(widget.hit,visible) end
    if visible then HUD.variant(widget.click,enabled) end
end

-- Dragging changes only the PartyHUD display order, never the raid composition.
local function onRaidMemberDropped(row,placement)
    local function restore()
        HUD.raidReordering=true
        local ok,err=pcall(drawRoster)
        HUD.raidReordering=false
        if not ok then error(err) end
    end
    if HUD.isRaid~=true or inPreviewMode() or not settings.dragUnlocked or not row.currentlyVisible then
        restore();return
    end
    local source=HUD.roster[row.idx]
    if not source or not source.hudSlot then restore();return end
    local x=placement and placement.posX
    local y=placement and placement.posY
    if type(x)~="number" or type(y)~="number" then restore();return end
    local _,_,_,_,_,_,frameH=rowMetrics()
    local stride=rowMetrics()
    local colW=partyColumnWidth()
    local centerX=x+effectiveFrameWidth()/2
    local centerY=y+frameH/2
    local closest,bestDist=nil,nil
    for i,targetRow in ipairs(HUD.rows) do
        if targetRow~=row and targetRow.currentlyVisible then
            local m=HUD.roster[i]
            if m and m.hudSlot then
                local place=targetRow.root:GetPlacementPlain()
                local tx=place.posX+effectiveFrameWidth()/2
                local ty=place.posY+frameH/2
                local dx=math.abs(tx-centerX)
                local dy=math.abs(ty-centerY)
                if dx<colW*.65 and dy<stride*.72 then
                    local dist=dx*dx+dy*dy
                    if not bestDist or dist<bestDist then closest=m;bestDist=dist end
                end
            end
        end
    end
    if closest and closest.name~=source.name then
        local oldSlot,otherSlot=source.hudSlot,closest.hudSlot
        -- Never overwrite server subgroup fields: only client-side order.
        HUD.raidSessionOrder=HUD.raidSessionOrder or {}
        HUD.raidSessionOrder[source.name]=otherSlot
        HUD.raidSessionOrder[closest.name]=oldSlot
    end
    restore()
end

local function createUI()
    HUD.flashTimer=make(mainForm,"Timer","hud_FlashTimer",-9000,-9000,1,1)
    if HUD.flashTimer then HUD.flashTimer:Show(false) end
    HUD.launch=make(mainForm,"APHLaunchButton","hud_Launch",29,162,30,29)
    setBtn(HUD.launch,"HA")
    -- LibDnD registers in drag-only mode, leaving simple clicks to the button.
    DnD.Init(HUD.launch,HUD.launch,true,true)
    HUD.launch:Show(true)
    local outerW=effectiveFrameWidth()+4
    -- Transparent host. No opaque WndBg, heading or enormous backdrop around the bars.
    HUD.groupFrame=panel(mainForm,"hud_GroupWindow",21,205,outerW,
        28+settings.rowHeight*HUD.MAX_MEMBERS,{r=0,g=0,b=0,a=0})
    HUD.emptyHint=label(HUD.groupFrame,"hud_EmptyHint",
        "Нет данных группы — откройте настройки для предпросмотра.",5,10,outerW-10,24)
    HUD.emptyHint:Show(false)
    -- Visible only when an update fails. Unlike the 300-px roster hint,
    -- this label is wide enough to show the reason and Lua line number.
    HUD.errorDetail=label(mainForm,"hud_RosterDiagnostic","",20,130,1000,44)
    HUD.errorDetail:Show(false)
    for i=1,HUD.MAX_MEMBERS do HUD.rows[#HUD.rows+1]=createRow(i) end
    -- LibDnD moves a dragged member frame; on release we swap its visual
    -- slot with the frame under the cursor and save those positions.
    for _,row in ipairs(HUD.rows) do
        DnD.Init(row.root,row.dragGrip,false,false)
        local dragID=DnD.GetWidgetID(row.dragGrip)
        if dragID and DnD.Widgets and DnD.Widgets[dragID] then
            local activeRow=row
            DnD.Widgets[dragID].onDrop=function(place)
                onRaidMemberDropped(activeRow,place)
            end
            DnD.Widgets[dragID].isPartyMember=true
        end
        DnD.Enable(row.dragGrip,false)
    end
    -- Dedicated visible drag handle exists ONLY while the settings are open.
    -- The launch button remains independently draggable as before.
    HUD.groupDrag=panel(HUD.groupFrame,"hud_DragArea",2,1,outerW-4,22,
        {r=.12,g=.19,b=.25,a=.93})
    HUD.groupGrip=HUD.groupDrag
    HUD.groupDragText=label(HUD.groupGrip,"hud_DragText","",5,1,51,20)
    HUD.groupDragText:SetTransparentInput(true)
    HUD.raidButton1=button(HUD.groupDrag,"hud_RaidShow1","1",6,1,30,21)
    HUD.raidButton2=button(HUD.groupDrag,"hud_RaidShow2","2",40,1,30,21)
    -- Keep toolbar buttons beside the drag handle so clicks remain independent.
    HUD.groupMiniSettings=make(HUD.groupDrag,"HoshiGear","hud_GroupMiniSettings",outerW-60,1,27,21)
    HUD.groupMiniLock=make(HUD.groupDrag,"HoshiLock","hud_GroupMiniLock",outerW-30,1,27,21)
    HUD.groupCollapse=make(HUD.groupDrag,"HoshiFold","hud_CollapseGroup",outerW-91,1,27,21)
    HUD.groupGripSurfaces={HUD.groupGrip,HUD.raidButton1,HUD.raidButton2,HUD.groupCollapse,HUD.groupMiniSettings,HUD.groupMiniLock}
    for _,surface in ipairs(HUD.groupGripSurfaces) do
        DnD.Init(HUD.groupFrame,surface,true,false)
        DnD.Enable(surface,false)
    end
    HUD.groupDrag:Show(true)
    HUD.dragPreviewOn=true -- the permanent header always occupies the first 24 px
    reflowAll()
    HUD.groupFrame:Show(settings.showGroup)
    -- The overview stays independent of the game's current target.
    -- Transparent host: only the heading and colour bars are painted, never
    -- a solid rectangle behind the whole roster.
    HUD.enemyRosterFrame=panel(mainForm,"hud_VisibleEnemyRoster",1030,225,settings.overviewWidth,85,{r=0,g=0,b=0,a=0})
    HUD.enemyRosterHeader=panel(HUD.enemyRosterFrame,"hud_OverviewDrag",3,2,312,26,{r=.13,g=.20,b=.28,a=.98})
    HUD.overviewGrip=HUD.enemyRosterHeader
    HUD.enemyRosterTitle=label(HUD.overviewGrip,"hud_OverviewTitle","",7,3,121,21)
    HUD.enemyRosterTitle:SetTransparentInput(true)
    HUD.overviewModeButton=make(HUD.enemyRosterHeader,"HoshiMenu","hud_InspectModeOpen",190,1,38,24)
    HUD.overviewLock=make(HUD.enemyRosterHeader,"HoshiLock","hud_OverviewLock",208,1,25,24)
    HUD.overviewSettings=make(HUD.enemyRosterHeader,"HoshiGear","hud_OverviewGear",230,1,25,24)
    HUD.overviewCollapse=make(HUD.enemyRosterHeader,"HoshiFold","hud_CollapseOverview",258,1,25,24)
    HUD.enemyRosterEmpty=label(HUD.enemyRosterFrame,"hud_NoOverviewUnits","",8,34,294,23)
    HUD.enemyRosterRows={}
    for i=1,16 do
        local y=30+(i-1)*37
        local row={}
        row.bg=panel(HUD.enemyRosterFrame,"hud_OverviewUnit"..i,4,y,309,36,{r=0,g=0,b=0,a=0})
        row.class=make(row.bg,"TM_Icon","hud_OverviewClass"..i,5,17,18,18)
        row.class:SetTransparentInput(true)
        row.class:Show(false)
        row.aspectLabel=make(row.bg,"TM_TxtC","hud_OverviewAspectLabel"..i,0,20,30,16)
        row.aspectLabel:SetTransparentInput(true)
        row.aspectLabel:Show(false)
        row.armorFallback=make(row.bg,"IcoDef","hud_OverviewArmorFallback"..i,7,1,14,14)
        row.armorIcon=make(row.bg,"TM_Icon","hud_OverviewArmorIcon"..i,7,1,14,14)
        row.armorFallback:SetTransparentInput(true)
        row.armorIcon:SetTransparentInput(true)
        row.armorFallback:Show(false)
        row.armorIcon:Show(false)
        row.shieldBg=panel(row.bg,"hud_OverviewShieldBg"..i,30,1,259,6,COLORS.hidden)
        row.shieldFill=panel(row.shieldBg,"hud_OverviewShieldFill"..i,0,0,0,6,color(settings.shieldColor))
        row.shieldText=make(row.bg,"TM_TxtC","hud_OverviewShieldText"..i,30,1,259,7)
        row.shieldText:Show(false)
        row.hpBg=panel(row.bg,"hud_OverviewHpBg"..i,30,8,259,25,COLORS.hidden)
        row.hpFill=panel(row.hpBg,"hud_OverviewHpFill"..i,0,0,0,25,color(settings.hpColor),"PnlSolidNC")
        -- A single soft black-alpha gradient over the full class-coloured
        -- HP fill. Reverse fade: dark at the top, light at the bottom.
        row.hpGradient=panel(row.hpFill,"hud_OverviewHpGradient"..i,0,0,0,25,
            overviewGradientTint(settings.overviewGradient),"PnlBarGradTop")
        row.hpGradient:SetTransparentInput(true)
        row.invulnerabilityGlass=panel(row.hpBg,"hud_OverviewInvulnGlass"..i,
            0,0,0,25,HUD.INVULN_GLASS)
        pcall(function() row.invulnerabilityGlass:SetTransparentInput(true) end)
        if row.invulnerabilityGlass then cosmeticShow(row.invulnerabilityGlass,false) end
        row.name=make(row.bg,"TM_OverviewName","hud_OverviewName"..i,35,0,187,27)
        row.hpText=make(row.bg,"TM_TxtR","hud_OverviewHpPct"..i,224,0,62,26)
        row.effects,row.cds,row.diminishing={},{},{}
        row.click=make(row.bg,"TM_RowBtn","hud_SelectEnemy"..i,0,0,305,34)
        row.click:Show(false)
        -- Thin highlight on the currently selected unit. No target changes
        -- happen unless the user explicitly enables click-to-target.
        row.targetOutline={}
        for _,edge in ipairs({"Top","Bottom","Left","Right"}) do
            local w=panel(row.bg,"hud_OverviewTarget"..edge..i,0,0,2,2,
                {r=1,g=.84,b=.22,a=.95})
            w:SetTransparentInput(true)
            w:Show(false)
            w:SetPriority(4)
            row.targetOutline[edge]=w
        end
        -- Icy 2 px outline occupies only the HP area; target selection keeps
        -- its existing yellow outline around the entire row.
        row.invulnerabilityOutline=HUD.createInvulnerabilityOutline(row.bg,
            "hud_OverviewInvulnFrame"..i)
        row.bg:Show(false)
        HUD.enemyRosterRows[i]=row
    end
    HUD.overviewPrev=button(HUD.enemyRosterFrame,"hud_OverviewPrev","<",4,33,37,23)
    HUD.overviewPageText=label(HUD.enemyRosterFrame,"hud_OverviewPage","1/1",124,33,65,23)
    HUD.overviewNext=button(HUD.enemyRosterFrame,"hud_OverviewNext",">",267,33,45,23)
    HUD.enemyRosterDrag=HUD.enemyRosterHeader
    HUD.overviewGripSurfaces={HUD.overviewGrip,HUD.overviewModeButton,HUD.overviewLock,HUD.overviewSettings,HUD.overviewCollapse}
    for _,surface in ipairs(HUD.overviewGripSurfaces) do
        DnD.Init(HUD.enemyRosterFrame,surface,true,false)
        DnD.Enable(surface,false)
    end
    HUD.targetModeMenuOpen=false
    HUD.targetModeMenu=panel(mainForm,"hud_OverviewModePopup",1035,253,settings.overviewWidth-14,174,{r=.08,g=.10,b=.15,a=1})
    HUD.targetModeButtons={}
    for i,kind in ipairs(ROSTER_MODES) do
        HUD.targetModeButtons[kind]=button(HUD.targetModeMenu,"hud_InspectMode_"..kind,
            ROSTER_MODE_LABELS[kind],4,3+(i-1)*33,settings.overviewWidth-22,31)
    end
    HUD.targetBuffFilter=button(HUD.targetModeMenu,"hud_TargetShowBuffs","",4,137,100,31)
    HUD.targetDebuffFilter=button(HUD.targetModeMenu,"hud_TargetShowDebuffs","",108,137,100,31)
    HUD.show(HUD.targetModeMenu,false)
    renderEnemyRoster()
    layoutMiniBars()

end


local function createSettingsUI()
    HUD.settingsFrame=panel(mainForm,"hud_SettingsWindow",260,70,838,822,HUD.settingsColors.window)
    HUD.settingsFrame:Show(false)
    local theme=HUD.settingsColors
    HUD.settingsBody=panel(HUD.settingsFrame,"hud_SettingsBody",229,0,600,822,
        {r=0,g=0,b=0,a=0})
    HUD.disabledSettings=label(HUD.settingsFrame,"hud_SettingsDisabled","Модуль выключен. Включи его в меню слева.",246,57,565,30)
    HUD.disabledSettings:Show(false)
    -- The toolbar is above the settings body in the widget tree. Its buttons
    -- never share a drag surface, including on clients without SetPickChildrenOnly.
    local toolbar=panel(HUD.settingsFrame,"hud_SettingsToolbar",0,0,838,40,theme.window)
    HUD.settingsHeader=panel(toolbar,"hud_SettingsWindowHeader",6,5,463,30,theme.sidebar)
    label(HUD.settingsHeader,"hud_SettingsWindowTitle","Hoshi HUD   /   Настройки",12,4,425,23):SetTransparentInput(true)
    DnD.Init(HUD.settingsFrame,HUD.settingsHeader,true,true)
    HUD.previewButton=button(toolbar,"hud_ViewPreview","Просмотр",482,5,128,30)
    HUD.partyButton=button(toolbar,"hud_ViewParty","Игра",616,5,128,30)
    HUD.settingsToolbar=toolbar
    HUD.settingsClose=make(toolbar,"HoshiClose","hud_CloseSettings",782,5,44,30)
    local divider=panel(toolbar,"hud_SettingsDivider",7,39,823,1,theme.line)
    HUD.settingsDivider=divider
    divider:SetTransparentInput(true)
    HUD.sidebarPanel=panel(HUD.settingsFrame,"hud_SettingsSidebar",7,44,213,770,theme.sidebar)
    HUD.sidebarNav={}
    HUD.sidebarChecks={}
    for i,entry in ipairs(HUD.sidebarSections) do
        local y=10+(i-1)*45
        local hasToggle=HUD.sidebarModuleSettings[entry.key]~=nil
        HUD.sidebarNav[entry.key]=button(HUD.sidebarPanel,
            "hud_SideNav_"..entry.key,entry.text,hasToggle and 39 or 9,y,hasToggle and 165 or 195,37)
        if hasToggle then
            HUD.sidebarChecks[entry.key]=blueCheck(HUD.sidebarPanel,"hud_SideToggle_"..entry.key,"",10,y+7,23)
        end
    end
    HUD.sidebarPageTitle=label(HUD.settingsBody,"hud_SidebarPageTitle","Общее",17,44,568,26)
    HUD.widgets.tabs={}
    for _,t in ipairs(tabs) do
        HUD.widgets.tabs[t]=button(HUD.settingsBody,"hud_Tab_"..t,tabText[t],17,73,120,28)
    end
    HUD.widgets.overviewCategory={}
    for i,mode in ipairs(ROSTER_MODES) do
        HUD.widgets.overviewCategory[mode]=button(HUD.settingsBody,
            "hud_OverviewCategory_"..mode,ROSTER_MODE_LABELS[mode],17+(i-1)*144,106,134,28)
    end
    HUD.widgets.hint=label(HUD.settingsBody,"hud_Hint","",17,102,568,30)
    HUD.widgets.edit=make(HUD.settingsBody,"EdtShare","hud_Edit",17,135,391,27)
    HUD.widgets.edit:SetText(ws(""))
    -- The old buff/debuff choice has been retired: runtime buff positivity is
    -- detected automatically. Keep no interactive type selector in this slot.
    HUD.widgets.effectKindButton=button(HUD.settingsBody,"hud_EffectKind","",17,168,391,29)
    HUD.widgets.effectKindButton:Show(false)
    HUD.widgets.saveAssignments=button(HUD.settingsBody,"hud_SaveAssignments","",335,137,248,30)
    HUD.widgets.openEncyclopedia=button(HUD.settingsBody,"hud_OpenEncyclopedia","Выбрать из списка способностей",17,137,310,30)
    HUD.widgets.add=button(HUD.settingsBody,"hud_Add","ДОБАВИТЬ",423,134,160,29)
    HUD.widgets.remove=button(HUD.settingsBody,"hud_Remove","УДАЛИТЬ",423,168,160,29)
    HUD.widgets.list={}
    HUD.widgets.deleteButtons={}
    HUD.widgets.cooldownSliders={}
    HUD.widgets.cooldownPriorityValues={}
    HUD.widgets.cooldownSideButtons={}
    HUD.widgets.cooldownSliderItems={}
    HUD.widgets.flashColorButtons={}
    HUD.widgets.flashSwatches={}
    HUD.widgets.effectSideUi={}
    HUD.widgets.effectFlashUi={}
    HUD.widgets.effectFrameUi={}
    HUD.widgets.effectMiniIcons={}
    HUD.widgets.effectMiniFallbacks={}
    HUD.widgets.effectSelectButtons={}
    HUD.widgets.effectSelectionMarks={}
    HUD.widgets.effectColumnHeaders={}
    -- Headers above each compact toggle; shown only on the EFFECTS page.
    for i,def in ipairs({
        {"Эффект",78,210}, {"Угол",331,50},
        {"Иконка",379,64}, {"Рамка",449,60}, {"Цвет",521,58}
    }) do
        HUD.widgets.effectColumnHeaders[i]=label(HUD.settingsBody,
            "hud_EffectHeading"..i,def[1],def[2],181,def[3],23)
    end
    for i=1,9 do
        local y=211+(i-1)*26
        HUD.widgets.deleteButtons[i]=button(HUD.settingsBody,"hud_Delete"..i,"X",17,y,29,23)
        HUD.widgets.cooldownSliders[i]=make(HUD.settingsBody,"APHCDSlider","hud_CooldownPriority"..i,439,y+3,112,17)
        HUD.widgets.cooldownSideButtons[i]=button(HUD.settingsBody,"hud_CooldownSide"..i,"",362,y,71,23)
        HUD.widgets.cooldownPriorityValues[i]=label(HUD.settingsBody,"hud_CooldownPriorityValue"..i,"",554,y+2,29,21)
        HUD.widgets.effectMiniIcons[i]=make(HUD.settingsBody,"TM_Icon","hud_EffectMini"..i,49,y+1,22,22)
        HUD.widgets.effectMiniFallbacks[i]=label(HUD.settingsBody,"hud_EffectFallback"..i,"?",50,y+2,20,19)
        HUD.widgets.list[i]=label(HUD.settingsBody,"hud_List"..i,"",78,y+2,120,22)
        HUD.widgets.effectSelectButtons[i]=make(HUD.settingsBody,"TM_RowBtn",
            "hud_EffectSelect"..i,77,y,232,23)
        HUD.widgets.effectSelectionMarks[i]=panel(HUD.settingsBody,
            "hud_EffectChosen"..i,78,y+22,230,2,{r=.08,g=.66,b=.95,a=1})
        HUD.widgets.effectSideUi[i]=button(HUD.settingsBody,"hud_EffectSide"..i,"",315,y,70,23)
        HUD.widgets.effectFlashUi[i]=blueCheck(HUD.settingsBody,"hud_FlashToggle"..i,"",395,y,25)
        HUD.widgets.effectFrameUi[i]=blueCheck(HUD.settingsBody,"hud_FlashFrame"..i,"",463,y,25)
        HUD.widgets.flashColorButtons[i]=button(HUD.settingsBody,"hud_FlashColor"..i,"...",512,y,40,23)
        HUD.widgets.flashSwatches[i]=panel(HUD.settingsBody,"hud_FlashSwatch"..i,561,y+2,19,18,COLORS.warn)
    end
    HUD.widgets.cooldownPriorityTitle=label(HUD.settingsBody,"hud_PriorityTitle","Приоритет 0–100",420,181,163,23)
    HUD.widgets.count=label(HUD.settingsBody,"hud_Count","",94,451,410,23)
    HUD.widgets.prevPage=button(HUD.settingsBody,"hud_PrevPage","<",17,449,57,26)
    HUD.widgets.nextPage=button(HUD.settingsBody,"hud_NextPage",">",526,449,57,26)
    HUD.widgets.flashHint=label(HUD.settingsBody,"hud_FlashHint","",17,486,567,31)
    HUD.widgets.flashSelection=label(HUD.settingsBody,"hud_FlashSelection","",17,517,567,24)
    HUD.widgets.flashHex=make(HUD.settingsBody,"EdtShare","hud_FlashHex",17,550,153,28)
    HUD.widgets.flashApply=button(HUD.settingsBody,"hud_FlashApply","HEX OK",181,550,99,28)
    HUD.widgets.flashSwatch=panel(HUD.settingsBody,"hud_FlashCurrent",292,552,27,23,COLORS.warn)
    HUD.widgets.flashSpeedDec=button(HUD.settingsBody,"hud_FlashSpeedDec","-",17,588,50,29)
    HUD.widgets.flashSpeed=label(HUD.settingsBody,"hud_FlashSpeed","",82,591,275,26)
    HUD.widgets.flashSpeedInc=button(HUD.settingsBody,"hud_FlashSpeedInc","+",362,588,50,29)
    HUD.widgets.flashSpeedRange=label(HUD.settingsBody,"hud_FlashSpeedRange","0,1-1,0 с",426,591,160,26)
    HUD.widgets.effectSummary=label(HUD.settingsBody,"hud_EffectSummary","",17,635,565,55)
    HUD.widgets.contextEffectTune={}
    HUD.widgets.contextCdTune={}
    local function contextTune(key,code,x,y,width,collection)
        HUD.widgets[key.."Label"]=label(HUD.settingsBody,"hud_"..code.."Label","",x,y+4,width-80,25)
        table.insert(collection,HUD.widgets[key.."Label"])
        table.insert(collection,button(HUD.settingsBody,"hud_"..code.."Dec","-",x+width-75,y,32,30))
        table.insert(collection,button(HUD.settingsBody,"hud_"..code.."Inc","+",x+width-37,y,32,30))
    end
    contextTune("contextEffectSize","ContextEffectSize",17,713,274,HUD.widgets.contextEffectTune)
    contextTune("contextEffectGap","ContextEffectGap",305,713,277,HUD.widgets.contextEffectTune)
    contextTune("contextCdSize","ContextCdSize",17,693,275,HUD.widgets.contextCdTune)
    contextTune("contextCdGap","ContextCdGap",305,693,277,HUD.widgets.contextCdTune)
    HUD.widgets.effectScopeButton=button(HUD.settingsBody,"hud_EffectScope","",352,94,231,28)
    HUD.widgets.effectScopeButton:Show(false)
    HUD.widgets.flashFrameToggle=button(HUD.settingsBody,"hud_FlashFrameToggle","",17,631,566,31)
    HUD.widgets.cdEntryModeButton=button(HUD.settingsBody,"hud_CdEntryMode","",17,487,567,32)
    HUD.widgets.cdEntryHelp=label(HUD.settingsBody,"hud_CdEntryHelp","",19,528,555,52)
    HUD.widgets.cdScopeButton=button(HUD.settingsBody,"hud_CdScope","",17,594,567,32)
    HUD.widgets.alertControlsButton=button(HUD.settingsBody,"hud_AlertControls","",17,490,278,32)
    HUD.widgets.alertDispellableButton=button(HUD.settingsBody,"hud_AlertDispellable","",305,490,278,32)
    HUD.widgets.alertColorButton=button(HUD.settingsBody,"hud_AlertNext","",17,536,277,30)
    HUD.widgets.alertHex=make(HUD.settingsBody,"EdtShare","hud_AlertHex",305,536,129,29)
    HUD.widgets.alertHex:SetText(ws(settings.alertColor))
    HUD.widgets.alertApply=button(HUD.settingsBody,"hud_AlertApply","HEX OK",445,536,109,29)
    HUD.widgets.alertSwatch=panel(HUD.settingsBody,"hud_AlertSwatch",564,540,18,18,color(settings.alertColor))
    HUD.widgets.alertHelp=label(HUD.settingsBody,"hud_AlertHelp","",19,582,565,96)
    HUD.raidSettingsScroll=make(HUD.settingsBody,"Scr","hud_RaidSettingsScroll",5,110,590,684)
    local raidContent=panel(HUD.settingsBody,"hud_RaidSettingsContent",0,0,574,795,theme.surface)
    HUD.raidContent=raidContent
    HUD.raidSettingsScroll:PushBack(raidContent)
    local function section(parent,name,title,y,indent)
        local text=label(parent,"hud_"..name.."Title",title,14,y,indent-16,24)
        local rule=panel(parent,"hud_"..name.."Line",indent,y+12,560-indent,1,{r=.19,g=.34,b=.39,a=1})
        rule:SetTransparentInput(true)
        return text,rule
    end
    section(raidContent,"RaidComposition","Состав рейда",11,141)
    section(raidContent,"RaidLooks","Вид рамки",125,123)
    section(raidContent,"RaidCooldownStyle","Откаты и эффекты",295,178)
    HUD.raidSettingsToggle=button(raidContent,"hud_RaidSettingsToggle","",14,426,546,34)
    HUD.raidSizePanel=panel(raidContent,"hud_RaidSizes",0,472,574,321,theme.surface)
    HUD.raidSettingsExpanded=false
    local function settingButton(key,name,x,y,w)
        HUD.widgets[key]=button(raidContent,name,"",x,y,w or 246,32)
    end
    settingButton("posButton","hud_Position",14,334,267)
    settingButton("autoButton","hud_Auto",293,334,267)
    settingButton("classButton","hud_ShowClass",14,164,203)
    HUD.widgets.partyClassBuffInput=make(raidContent,"EdtShare","hud_PartyClassBuffInput",226,165,204,30)
    HUD.widgets.partyClassBuffApply=button(raidContent,"hud_PartyClassBuffApply","Сохранить баф",438,164,122,32)
    local function colorControl(key,y,labelName)
        settingButton(key.."Button","hud_"..labelName.."Next",14,y,267)
        HUD.widgets[key.."Hex"]=make(raidContent,"EdtShare",
            "hud_"..labelName.."Hex",293,y,132,32)
        HUD.widgets[key.."Hex"]:SetText(ws(settings[key=="hp" and "hpColor" or key=="shield" and "shieldColor" or "frameColor"]))
        HUD.widgets[key.."Apply"]=button(raidContent,"hud_"..labelName.."Apply","Применить",433,y,96,32)
        HUD.widgets[key.."Swatch"]=panel(raidContent,
            "hud_"..labelName.."Swatch",538,y+5,22,22,COLORS.hidden)
    end
    colorControl("hp",178,"Hp")
    colorControl("shield",246,"Shield")
    colorControl("frame",268,"Frame")
    -- Full live size controls. Buttons preserve all 6 rows and do not reset DnD.
    local function sizeControl(key,text,y,code)
        HUD.widgets[key.."Label"]=label(HUD.raidSizePanel,"hud_"..code.."Label",text,14,y+3,267,24)
        HUD.widgets[key.."Dec"]=button(HUD.raidSizePanel,"hud_"..code.."Dec","-",293,y,43,28)
        HUD.widgets[key.."Value"]=make(HUD.raidSizePanel,"EdtShare","hud_"..code.."Value",344,y,82,28)
        HUD.widgets[key.."Value"]:SetText(ws("0"))
        HUD.widgets[key.."Inc"]=button(HUD.raidSizePanel,"hud_"..code.."Inc","+",434,y,43,28)
        HUD.widgets[key.."Apply"]=button(HUD.raidSizePanel,"hud_"..code.."Apply","OK",485,y,75,28)
    end
    sizeControl("sizeWidth","Ширина рамки",0,"Width")
    sizeControl("sizeHeight","Высота строки",35,"Height")
    sizeControl("sizeIcon","Размер иконок откатов",70,"Icon")
    sizeControl("sizeBuff","Размер иконок бафов",105,"Buff")
    sizeControl("sizeBuffCount","Лимит видимых бафов",140,"BuffCount")
    sizeControl("sizeGap","Отступ между строками",175,"Gap")
    sizeControl("sizePartyClass","Размер иконки класса",210,"PartyClass")
    sizeControl("sizePartyArmor","Размер иконки брони",245,"PartyArmor")
    sizeControl("sizePartyShield","Толщина полосы щита (px)",280,"PartyShield")
    HUD.widgets.previewTip=label(HUD.settingsBody,"hud_PreviewTip","",19,702,496,23)
    HUD.widgets.previewTip:Show(false)
    HUD.widgets.groupHpPercent=button(raidContent,"hud_GroupHpPercent","",293,205,267,32)
    -- Party icon gaps: independent of the enemy/overview panel. 0 px = flush.
    local function partyGapControl(key,code,x)
        HUD.widgets[key.."Label"]=label(raidContent,"hud_"..code.."Label","",x,380,188,25)
        HUD.widgets[key.."Dec"]=button(raidContent,"hud_"..code.."Dec","-",x+192,377,33,29)
        HUD.widgets[key.."Inc"]=button(raidContent,"hud_"..code.."Inc","+",x+234,377,33,29)
    end
    partyGapControl("partyBuffGap","PartyBuffGap",14)
    partyGapControl("partyCdGap","PartyCdGap",293)
    HUD.widgets.raidControls={
        button(raidContent,"hud_RaidTabGroup1","",14,80,267,32),
        button(raidContent,"hud_RaidTabGroup2","",293,80,267,32)
    }
    HUD.widgets.nativeRaidCheck=blueCheck(raidContent,"hud_NativeRaid","",14,44,23)
    HUD.widgets.nativeRaidLabel=label(raidContent,"hud_NativeRaidLabel","Показывать стандартный интерфейс рейда и группы",47,44,513,23)
    HUD.checkLabel(HUD.widgets.nativeRaidCheck,raidContent,37,43,523,25)
    HUD.acceptPanel=panel(HUD.settingsBody,"hud_AcceptPanel",17,44,566,720,theme.surface)
    local function acceptCheck(parent,key,caption,x,y,width)
        local name="hud_Accept"..key
        local check=blueCheck(parent,name,caption,x,y,23)
        if caption~="" then label(parent,name.."Text",caption,x+34,y, width-34,25) end
        make(parent,"TM_RowBtn",name.."Row",x+23,y,width-23,25)
        return check
    end
    local accept=HUD.acceptPanel
    label(accept,"hud_AcceptTitle","Автопринятие",12,12,542,25)
    HUD.acceptRaidStatus=label(accept,"hud_AcceptRaidStatus","",12,673,542,34)
    panel(accept,"hud_AcceptHeaderLine",0,46,566,2,theme.line):SetTransparentInput(true)
    HUD.acceptMisc=panel(accept,"hud_AcceptMiscPanel",0,51,566,248,theme.surface)
    label(HUD.acceptMisc,"hud_AcceptMisc","Разное",12,10,542,25)
    HUD.acceptButtons={}
    local y=42
    for _,option in ipairs(HUD.acceptOptions) do
        if not option.section then
            HUD.acceptButtons[option.key]=acceptCheck(HUD.acceptMisc,option.key,option.text,12,y,542)
            y=y+33
        end
    end
    HUD.acceptFields={}
    for _,section in ipairs(HUD.acceptSections) do
        section.height=44+#section.fields*39
        section.button=button(accept,"hud_AcceptSection"..section.key,"",12,332,542,33)
        section.body=panel(accept,"hud_AcceptBody"..section.key,12,370,542,section.height,theme.window)
        section.toggle=acceptCheck(section.body,"Gate"..section.key,"Включено",8,8,525)
        for i,field in ipairs(section.fields) do
            local kind,key,caption=unpack(field)
            local y=8+i*39
            HUD.acceptFields[key]=field
            if kind=="check" then HUD.acceptButtons[key]=acceptCheck(section.body,key,caption,8,y,525)
            elseif kind=="edit" then
                label(section.body,"hud_AcceptLabel"..key,caption,8,y,210,26)
                field.widget=make(section.body,"EdtShare","hud_AcceptInput"..key,220,y,210,28)
                field.widget:SetText(ws(HUD.acceptPref(key) or ""))
                button(section.body,"hud_AcceptStore"..key,"Сохранить",435,y,102,28)
            else field.widget=button(section.body,"hud_AcceptField"..key,caption,8,y,525,31) end
        end
    end
    HUD.acceptEditor=panel(accept,"hud_AcceptEditor",0,82,566,617,theme.window)
    HUD.acceptEditorTitle=label(HUD.acceptEditor,"hud_AcceptEditorTitle","",12,16,535,30)
    label(HUD.acceptEditor,"hud_AcceptEditorHelp","Через запятую. Нажми на запись ниже, чтобы включить или отключить.",12,58,540,28)
    HUD.acceptEditorInput=make(HUD.acceptEditor,"EdtShare","hud_AcceptEditorInput",12,100,535,32)
    button(HUD.acceptEditor,"hud_AcceptEditorSave","Сохранить",12,149,249,32)
    button(HUD.acceptEditor,"hud_AcceptEditorClose","Отмена",275,149,272,32)
    HUD.acceptEntryRows={}
    for i=1,8 do
        HUD.acceptEntryRows[i]=button(HUD.acceptEditor,"hud_AcceptEntry"..i,"",12,200+(i-1)*36,535,30)
    end
    HUD.acceptListPrev=button(HUD.acceptEditor,"hud_AcceptListPrev","<",12,500,65,30)
    HUD.acceptListNext=button(HUD.acceptEditor,"hud_AcceptListNext",">",482,500,65,30)
    HUD.screenPanel=panel(HUD.settingsBody,"hud_ScreenSettings",17,86,768,726,theme.surface)
    do
        local sp=HUD.screenPanel
        local w={rows={}}
        HUD.screenControls=w
        local function btn(key,text,x,y,width)
            w[key]=button(sp,"hud_SB"..key,text,x,y,width,31)
        end
        btn("Enable","",10,10,260);btn("Arrange","",280,10,476)
        btn("Precise","",299,50,463)
        label(sp,"hud_SBProfile","Основной профиль",10,56,175,25)
        btn("Container","",10,86,178);btn("Form","",20,126,168)
        w.treeScroll=make(sp,"Scr","hud_SBTreeScroll",6,90,286,446)
        w.treeRows=panel(sp,"hud_SBTreeRows",0,0,265,400,theme.window)
        w.treeScroll:PushBack(w.treeRows)
        function w.newRow(i)
            local y=(i-1)*38
            local row={button(w.treeRows,"hud_SBRow"..i,"",0,y,161,33),button(w.treeRows,"hud_SBDel"..i,"X",237,y,27,33)}
            row.icon=make(row[1],"TM_Icon","hud_SBTreeArt"..i,2,5,21,21)
            row.icon:SetTransparentInput(true)
            return row
        end
        btn("Add","Добавить",10,550,178)
        btn("NewContainer","Создать контейнер",10,586,178)
        btn("NewForm","Создать панель",10,622,178)
        btn("NewBuff","Добавить эффект",10,658,178)
        w.containerInfo=label(sp,"hud_SBContainerInfo","",305,100,452,100)
        w.formBody=panel(sp,"hud_SBFormBody",299,88,463,624,theme.surface)
        w.effectBody=panel(sp,"hud_SBEffectBody",299,88,463,624,theme.surface)
        sp=w.formBody
        label(sp,"hud_SBPanelTitle","Параметры панели",5,4,350,25)
        w.panelName=make(sp,"EdtShare","hud_SBPanelName",5,35,212,31)
        btn("Rename","Имя панели",223,35,135)
        btn("PanelOn","",5,75,165);btn("Direction","",178,75,180)
        for i,item in ipairs({{"size","Размер"},{"gap","Отступ"},{"columns","В строке"}}) do
            local x=5+(i-1)*118
            label(sp,"hud_SBTitle"..i,item[2],x,116,110,22)
            btn(item[1].."Dec","-",x,144,29)
            w[item[1]]=label(sp,"hud_SBVal"..i,"",x+38,148,41,22)
            btn(item[1].."Inc","+",x+77,144,29)
        end
        for i,v in ipairs({{"gapY","Отступ по вертикали"},{"opacity","Непрозрачность иконки, %"},{"coolOpacity","На перезарядке, %"}}) do
            local y=188+(i-1)*40
            label(sp,"hud_SBPanelLabel"..i,v[2],5,y,208,27)
            btn(v[1].."Dec","-",212,y,32)
            w[v[1]]=label(sp,"hud_SBPanelValue"..i,"",251,y,45,27)
            btn(v[1].."Inc","+",310,y,40)
        end
        btn("Reset","Сбросить отсчёты",5,335,175)
        btn("MapReset","",185,335,173)
        local scroll=make(w.effectBody,"Scr","hud_SBEditorScroll",0,0,463,572)
        sp=panel(w.effectBody,"hud_SBEditorContent",0,0,437,1880,theme.surface)
        scroll:PushBack(sp)
        local function title(key,text,y)
            label(sp,"hud_SBHeading"..key,text,8,y,320,26)
            panel(sp,"hud_SBDivider"..key,8,y+28,413,1,theme.line)
        end
        local function input(key,id,text,y)
            label(sp,"hud_SBField"..id,text,8,y+3,204,26)
            w[key]=make(sp,"EdtShare","hud_SB"..id,244,y,178,30)
        end
        local function check(key,text,y,x,width)
            x=x or 8
            width=width or 414
            w.checks[key]=blueCheck(sp,"hud_SB"..key,text,x,y,23)
            label(sp,"hud_SBText"..key,text,x+33,y,width-33,25)
            make(sp,"TM_RowBtn","hud_SB"..key.."Row",x+23,y,width-23,25)
        end
        w.checks={}
        local captions={}
        for _,entry in ipairs(HUD.filterLabels) do captions[entry[1]]=entry[2] end
        local function group(id,caption,y,keys)
            title(id,caption,y)
            for i,key in ipairs(keys) do check(key,captions[key],y+42+(i-1)*33) end
        end
        title("Buff","Отслеживание эффекта",5)
        check("Active","Эффект включён",46)
        check("Named","Название бафа",88,8,148)
        w.input=make(sp,"EdtShare","hud_SBName",8,123,414,31)
        btn("Catalog","Из каталога",285,84,137)
        group("Creator","Кто наложил эффект",180,{"OwnCaster","OtherCaster","AllyCaster","EnemyCaster"})
        group("Host","На ком эффект",373,{"Self","TargetUnit","AllyHost","EnemyHost"})
        group("Type","Свойства эффекта",566,{"Positive","Negative","Clean","NoLimit"})
        title("Duration","Исходная длительность, сек.",759)
        check("Shorter","Меньше чем",803,8,208)
        check("Longer","Больше чем",845,8,208)
        w.short=make(sp,"EdtShare","hud_SBshort",244,799,178,30)
        w.long=make(sp,"EdtShare","hud_SBlong",244,841,178,30)
        group("Classes","Тип персонажа и классы",909,{"NonPlayer","Classes"})
        local classes={"BARD","DRUID","ENGINEER","MAGE","NECROMANCER","PALADIN","PRIEST","PSIONIC","WARRIOR","STALKER","WARLOCK"}
        for i,key in ipairs(classes) do
            check(key,captions[key],1035+math.floor((i-1)/2)*34,25+((i-1)%2)*205,195)
        end
        title("Appearance","Внешний вид",1267)
        check("Timer","Показывать время",1311)
        btn("Precision","",8,1346,314)
        check("Stacks","Показывать стаки",1391)
        check("Blink","Мигание иконки",1428)
        input("blinkMs","BlinkMs","Длительность мигания, мс",1471)
        for i,v in ipairs({{"red","Красный"},{"green","Зелёный"},{"blue","Синий"},{"alpha","Непрозрачность, %"}}) do
            input(v[1],"Tint"..i,v[2],1476+i*36)
        end
        w.rgb={}
        for i,field in ipairs({"red","green","blue"}) do
            local y=1476+i*36
            pos(w[field],354,y,68,30)
            w.rgb[field]=make(sp,"APHCDSlider","hud_SBRGB"..field,142,y+7,200,18)
        end
        title("Cooldown","Перезарядка",1732)
        check("Recovery",captions.Recovery,1778)
        input("cooldown","Cooldown","Время отката, сек.",1822)
        sp=w.effectBody
        btn("Save","Сохранить эффект",5,579,448)
    end
    do
        local root=panel(HUD.settingsBody,"hud_Builds",17,85,566,720,theme.surface)
        local w={root=root,classes={},tiles={},ranks={}}
        HUD.buildWidgets=w
        for i,key in ipairs(HUD.buildClasses) do
            w.classes[key]=button(root,"hud_BuildClass_"..key,CLASS_NAMES[key],8+(i-1)%4*138,8+math.floor((i-1)/4)*34,134,30)
            local texture=classTextures[key]
            if texture then
                local icon=make(w.classes[key],"TM_Icon","hud_BuildClassIcon_"..key,5,6,18,18)
                icon:SetBackgroundTexture(texture)
                icon:SetTransparentInput(true)
            end
        end
        w.input=make(root,"EdtShare","hud_BuildName",8,121,294,31)
        button(root,"hud_BuildSave","Сохранить текущий билд",310,121,248,31)
        w.selected=button(root,"hud_BuildSelect","",8,168,550,30)
        button(root,"hud_BuildApply","Установить билд",8,213,240,33)
        button(root,"hud_BuildBars","Восстановить порядок кнопок",255,213,303,33)
        w.status=label(root,"hud_BuildStatus","",8,246,548,23)
        w.preview=button(root,"hud_BuildPreview","",8,304,205,31)
        w.delete=button(root,"hud_BuildDelete","Удалить билд",219,304,158,31)
        w.export=button(root,"hud_BuildExport","Alloder.pro",384,304,172,31)
        w.undo=button(root,"hud_BuildUndoBars","Отменить восстановление кнопок",8,269,550,28)
        w.undo:Show(false)
        w.exportBox=make(root,"EdtShare","hud_BuildExportBox",8,269,550,28)
        w.exportBox:Show(false)
        w.selectMenu=panel(root,"hud_BuildSelectMenu",8,201,550,290,theme.window)
        w.selectMenu:Show(false)
        w.selectRows={}
        for i=1,8 do
            w.selectRows[i]=button(w.selectMenu,"hud_BuildSelectRow"..i,"",6,4+(i-1)*31,538,28)
        end
        w.selectPrev=button(w.selectMenu,"hud_BuildSelectPrev","<",6,252,44,28)
        w.selectNext=button(w.selectMenu,"hud_BuildSelectNext",">",500,252,44,28)
    end
    do
        local root=panel(HUD.settingsBody,"hud_Stats",17,85,566,720,theme.surface)
        local w={root=root,classes={},index=1}
        HUD.statWidgets=w
        for i,key in ipairs(HUD.buildClasses) do
            w.classes[key]=button(root,"hud_StatClass_"..key,CLASS_NAMES[key],8+(i-1)%4*138,8+math.floor((i-1)/4)*34,134,30)
            local texture=classTextures[key]
            if texture then
                local icon=make(w.classes[key],"TM_Icon","hud_StatClassIcon_"..key,5,6,18,18)
                icon:SetBackgroundTexture(texture)
                icon:SetTransparentInput(true)
            end
        end
        w.input=make(root,"EdtShare","hud_StatName",8,121,294,31)
        button(root,"hud_StatSave","Сохранить текущие статы",310,121,248,31)
        w.selected=button(root,"hud_StatSelect","",8,168,550,30)
        w.apply=button(root,"hud_StatApply","Применить набор",8,213,175,33)
        w.delete=button(root,"hud_StatDelete","Удалить набор",195,213,175,33)
        w.overwrite=button(root,"hud_StatOverwrite","Перезаписать статы",382,213,176,33)
        w.status=label(root,"hud_StatStatus","",8,253,550,40)
        w.preview=button(root,"hud_StatPreview","",8,304,267,31)
        w.quickToggle=button(root,"hud_StatQuick","Быстрые плашки",287,304,271,31)
        w.quickPanel=panel(root,"hud_StatQuickPanel",8,345,550,300,theme.surface)
        w.quickRows={}
        for i=1,7 do
            local y=47+(i-1)*31
            w.quickRows[i]={
                check=blueCheck(w.quickPanel,"hud_StatScreen"..i,"",8,y,23),
                label=label(w.quickPanel,"hud_StatScreenLabel"..i,"",42,y,500,23)
            }
            HUD.checkLabel(w.quickRows[i].check,w.quickPanel,31,y,512,24)
        end
        w.quickWidth=label(w.quickPanel,"hud_StatWidth","",8,5,128,27)
        button(w.quickPanel,"hud_StatNarrow","-",139,3,32,28)
        button(w.quickPanel,"hud_StatWiden","+",177,3,32,28)
        w.quickPrev=button(w.quickPanel,"hud_StatQuickPrev","<",451,3,43,28)
        w.quickNext=button(w.quickPanel,"hud_StatQuickNext",">",500,3,43,28)
        w.quickButtons={}
        w.quickHud=panel(mainForm,"hud_StatQuickHUD",29,195,130,86,{r=0,g=0,b=0,a=0},"PnlSolidNC")
        local grip=panel(w.quickHud,"hud_StatQuickGrip",0,0,130,21,theme.surface)
        label(grip,"hud_StatQuickGripText","Профили статов",6,0,118,20):SetTransparentInput(true)
        DnD.Init(w.quickHud,grip,true,true)
        w.quickNotice=label(w.quickHud,"hud_StatQuickNotice","",0,52,130,34)
        w.quickNotice:Show(false)
        w.details=panel(root,"hud_StatDetails",12,350,550,350,theme.surface)
        w.detailRows={}
        w.selectMenu=panel(root,"hud_StatSelectMenu",8,201,550,290,theme.window)
        w.selectRows={}
        for i=1,8 do
            w.selectRows[i]=button(w.selectMenu,"hud_StatSelectRow"..i,"",6,4+(i-1)*31,538,28)
        end
        w.selectPrev=button(w.selectMenu,"hud_StatSelectPrev","<",6,252,44,28)
        w.selectNext=button(w.selectMenu,"hud_StatSelectNext",">",500,252,44,28)
        w.selectMenu:Show(false)

    end
    HUD.refreshStatQuick()
    HUD.petPanel=panel(HUD.settingsBody,"hud_PetSettings",17,90,566,155,theme.surface)
    label(HUD.petPanel,"hud_PetCaption","Блокировать выбор петов отмеченных классов",12,12,536,26)
    HUD.petChecks={}
    for i,entry in ipairs({{"DRUID","Язычник (шаман)"},{"NECROMANCER","Некромант"},{"ENGINEER","Инженер"}}) do
        local y=43+(i-1)*32
        HUD.petChecks[entry[1]]=blueCheck(HUD.petPanel,"hud_PetClass_"..entry[1],"",12,y,23)
        label(HUD.petPanel,"hud_PetClassLabel"..i,entry[2],45,y,495,24)
        HUD.checkLabel(HUD.petChecks[entry[1]],HUD.petPanel,35,y,510,25)
    end
    HUD.createNotices(theme)
    HUD.soundPanel=panel(HUD.settingsBody,"hud_SoundPanel",17,90,566,610,theme.surface)
    local sp=HUD.soundPanel
    label(sp,"hud_SoundCaption","Название способности или эффекта",12,10,530,25)
    HUD.soundInput=make(sp,"EdtShare","hud_SoundName",12,40,542,31)
    HUD.soundTrigger=button(sp,"hud_SoundTrigger","",12,82,266,32)
    HUD.soundChoice=button(sp,"hud_SoundChoice","",286,82,268,32)
    HUD.soundSide=button(sp,"hud_SoundSide","",12,124,172,32)
    button(sp,"hud_SoundSave","Сохранить правило",195,124,172,32)
    button(sp,"hud_SoundTest","Прослушать",378,124,176,32)
    HUD.soundMessage=label(sp,"hud_SoundMessage","",12,168,540,35)
    HUD.soundRows={}
    for i=1,8 do
        local y=215+(i-1)*39
        HUD.soundRows[i]={button(sp,"hud_SoundRow"..i,"",12,y,495,33),
            button(sp,"hud_SoundRemove"..i,"X",515,y,39,33)}
    end
    HUD.soundPrev=button(sp,"hud_SoundPrev","<",12,540,60,30)
    HUD.soundNext=button(sp,"hud_SoundNext",">",494,540,60,30)
    HUD.soundDropdown=panel(sp,"hud_SoundDropdown",286,115,268,348,theme.window)
    local cueScroll=make(HUD.soundDropdown,"Scr","hud_SoundScroll",3,3,262,342)
    for i,sound in ipairs(HUD.soundNames) do
        local row=button(HUD.soundDropdown,"hud_SoundPick"..i,sound,0,0,241,32)
        cueScroll:PushBack(row)
    end
    -- Dedicated profile exchange tab, styled like the other settings.
    HUD.widgets.shareControls={}
    local function addShare(w) table.insert(HUD.widgets.shareControls,w);return w end
    HUD.widgets.shareScopeButton=addShare(button(HUD.settingsBody,"hud_ShareScope","",17,128,270,32))
    HUD.widgets.shareExportButton=addShare(button(HUD.settingsBody,"hud_ShareExport","СФОРМИРОВАТЬ КОД",298,128,285,32))
    HUD.widgets.shareExportHelp=addShare(label(HUD.settingsBody,"hud_ShareExportHelp",
        "Выбери раздел, сформируй код. В верхнем поле: Ctrl+A и Ctrl+C.",17,168,563,36))
    HUD.widgets.shareExportBg=addShare(panel(HUD.settingsBody,"hud_ShareExportBg",17,206,566,122,COLORS.row,"PnlSolidNC"))
    HUD.widgets.shareExportBox=addShare(make(HUD.settingsBody,"APHCodeBox","hud_ShareExportBox",19,209,560,116))
    HUD.widgets.shareImportHelp=addShare(label(HUD.settingsBody,"hud_ShareImportHelp",
        "Вставь код в поле ниже (Ctrl+V), проверь его и только затем примени.",17,339,563,36))
    HUD.widgets.shareImportBg=addShare(panel(HUD.settingsBody,"hud_ShareImportBg",17,378,566,125,COLORS.row,"PnlSolidNC"))
    HUD.widgets.shareImportBox=addShare(make(HUD.settingsBody,"APHCodeBox","hud_ShareImportBox",19,381,560,119))
    HUD.widgets.shareVerifyButton=addShare(button(HUD.settingsBody,"hud_ShareVerify","ПРОВЕРИТЬ КОД",17,517,270,33))
    HUD.widgets.shareModeButton=addShare(button(HUD.settingsBody,"hud_ShareMode","",298,517,285,33))
    HUD.widgets.shareApplyButton=addShare(button(HUD.settingsBody,"hud_ShareApply","ПРИМЕНИТЬ ИМПОРТ",17,560,566,34))
    HUD.widgets.shareStatus=addShare(label(HUD.settingsBody,"hud_ShareStatus","",17,606,567,78))

    -- BuffAnnounce-style selected-category editor: two independent toggles.
    HUD.widgets.markControls={}
    local function addMark(w) table.insert(HUD.widgets.markControls,w);return w end
    addMark(label(HUD.settingsBody,"hud_OneMarkForAll",
        "ЕДИНАЯ МЕТКА ДЛЯ ВРАГОВ, СОЮЗНИКОВ И МОБОВ",17,132,566,24))
    HUD.widgets.markEnabled=addMark(button(HUD.settingsBody,"hud_MarkEnabled","",17,170,566,31))
    HUD.widgets.markStyle=addMark(button(HUD.settingsBody,"hud_MarkStyle","",17,208,270,31))
    HUD.widgets.markPulse=addMark(button(HUD.settingsBody,"hud_MarkPulse","",302,208,281,31))
    HUD.widgets.markColorMode=addMark(button(HUD.settingsBody,"hud_MarkColorMode","",17,247,270,31))
    HUD.widgets.markHex=addMark(make(HUD.settingsBody,"EdtShare","hud_MarkHex",17,285,158,29))
    HUD.widgets.markHex:SetText(ws(selectedMarkProfile().color))
    HUD.widgets.markHexApply=addMark(button(HUD.settingsBody,"hud_MarkHexApply","ПРИМЕНИТЬ HEX",186,285,160,29))
    HUD.widgets.markSwatch=addMark(panel(HUD.settingsBody,"hud_MarkColorSwatch",362,288,26,24,color(selectedMarkProfile().color)))
    HUD.widgets.markScaleLabel=addMark(label(HUD.settingsBody,"hud_MarkScaleLabel","",17,327,280,27))
    addMark(button(HUD.settingsBody,"hud_MarkSizeDec","-",313,325,60,29))
    addMark(button(HUD.settingsBody,"hud_MarkSizeInc","+",387,325,60,29))
    HUD.widgets.markXLabel=addMark(label(HUD.settingsBody,"hud_MarkXLabel","",17,368,280,27))
    addMark(button(HUD.settingsBody,"hud_MarkXDec","-",313,367,60,29))
    addMark(button(HUD.settingsBody,"hud_MarkXInc","+",387,367,60,29))
    HUD.widgets.markYLabel=addMark(label(HUD.settingsBody,"hud_MarkYLabel","",17,409,280,27))
    addMark(button(HUD.settingsBody,"hud_MarkYDec","-",313,409,60,29))
    addMark(button(HUD.settingsBody,"hud_MarkYInc","+",387,409,60,29))
    addMark(label(HUD.settingsBody,"hud_MarkPreviewTitle","ВЫБРАННЫЙ СТИЛЬ",17,520,510,24))
    HUD.widgets.markPreview=addMark(label(HUD.settingsBody,"hud_MarkPreviewInfo","",17,555,560,63))
    local itemPanel=panel(HUD.settingsBody,"hud_ItemOverlaySettings",17,92,566,270,theme.surface)
    HUD.itemOverlaySettings=itemPanel
    HUD.inspectLabel=label(itemPanel,"hud_InspectEquipmentStatus","",12,230,542,26)
    HUD.itemOverlaySwitch=button(itemPanel,"hud_ItemOverlayToggle","",12,10,542,32)
    for i,field in ipairs(HUD.itemOverlayFields) do
        local y=55+(i-1)*35
        field.check=blueCheck(itemPanel,"hud_ItemOverlay_"..field.key,"",12,y,23)
        field.label=label(itemPanel,"hud_ItemOverlayLabel"..i,field.text,44,y,507,25)
        HUD.checkLabel(field.check,itemPanel,35,y,516,25)
    end
    local legend=panel(HUD.settingsBody,"hud_ItemLegend",17,377,566,251,theme.surface)
    HUD.itemLegend=legend
    section(legend,"ItemSet","Драконий Облик",10,176)
    for i,entry in ipairs({
        {"1 предмет",color("#FF4545")},{"2–5 предметов",color("#FFFF35")},{"6 и больше",color("#55FF55")}
    }) do
        local x=16+(i-1)*181
        panel(legend,"hud_ItemLegendColor"..i,x,53,14,14,entry[2]):SetTransparentInput(true)
        label(legend,"hud_ItemLegendCount"..i,entry[1],x+22,48,143,24)
    end
    section(legend,"ItemTime","Срок действия",91,163)
    panel(legend,"hud_ItemLegendTimer",16,132,14,14,color("#FF5555")):SetTransparentInput(true)
    label(legend,"hud_ItemLegendHelp","Красный таймер означает, что осталось меньше суток.",38,127,514,24)
    section(legend,"ItemAuction","Аукцион",170,108)
    label(legend,"hud_ItemLegendLot","Под лотом видны процент улучшения и название набора,",14,197,537,23)
    label(legend,"hud_ItemLegendLimit","если игра передала эти данные.",14,220,537,23)
    HUD.minimapSettings=panel(HUD.settingsBody,"hud_MinimapSettings",17,92,566,180,theme.surface)
    HUD.widgets.minimapToggle=button(HUD.minimapSettings,"hud_MinimapAlliesToggle","",12,10,542,32)
    label(HUD.minimapSettings,"hud_MinimapAlliesHelp","Иконки классов и имена участников группы и рейда.",12,54,542,26)
    HUD.widgets.dominationMapToggle=button(HUD.minimapSettings,"hud_MinimapDominationToggle","",12,88,542,32)
    label(HUD.minimapSettings,"hud_MinimapDominationHelp","Значки бафов и расчётное время их повторного появления.",12,132,542,26)
    local manualSettings=panel(HUD.settingsBody,"hud_ManualMarkSettings",17,92,566,623,theme.surface)
    HUD.manualMarkSettings=manualSettings
    HUD.widgets.manualMarksToggle=button(manualSettings,"hud_ManualMarksToggle","",12,10,260,32)
    HUD.widgets.manualMarksVertical=button(manualSettings,"hud_ManualMarksVertical","",284,10,270,32)
    label(manualSettings,"hud_ManualMarksHelp","Выбери цель и нажми значок. /marks показывает и скрывает панель.",12,52,540,27)
    HUD.manualMarkFields={
        {key="manualMarkWidth",caption="Ширина значка",step=5,min=20,max=300,divisor=1},
        {key="manualMarkHeight",caption="Высота значка",step=5,min=20,max=300,divisor=1},
        {key="manualMarkOffset",caption="Высота над целью",step=1,min=-50,max=50,divisor=10},
    }
    for i,field in ipairs(HUD.manualMarkFields) do
        local y=90+(i-1)*38
        field.label=label(manualSettings,"hud_ManualMarkField"..i,"",12,y,420,28)
        button(manualSettings,"hud_ManualMarkLess"..i,"-",441,y,49,28)
        button(manualSettings,"hud_ManualMarkMore"..i,"+",503,y,49,28)
    end
    button(manualSettings,"hud_ManualMarkReset","Снять все метки",12,215,260,32)
    HUD.manualMarkStatus=label(manualSettings,"hud_ManualMarkStatus","",12,260,542,36)
    HUD.manualMarkListTitle=label(manualSettings,"hud_ManualMarkListTitle","",12,309,420,28)
    HUD.manualMarkListPrev=button(manualSettings,"hud_ManualMarkPrev","<",441,309,49,28)
    HUD.manualMarkListNext=button(manualSettings,"hud_ManualMarkNext",">",503,309,49,28)
    HUD.manualMarkListRows={}
    for i=1,8 do
        local y=345+(i-1)*32
        HUD.manualMarkListRows[i]={
            label=label(manualSettings,"hud_ManualMarkEntry"..i,"",12,y,420,26),
            remove=button(manualSettings,"hud_ManualMarkDelete"..i,"Удалить",441,y,111,27)
        }
    end
    local manual=panel(mainForm,"hud_ManualMarksPanel",29,250,350,52,theme.window)
    HUD.manualMarkPanel=manual
    local grip=panel(manual,"hud_ManualMarksGrip",0,0,350,19,theme.surface)
    HUD.manualMarkGrip=grip
    label(grip,"hud_ManualMarksTitle","Метки",6,0,100,19):SetTransparentInput(true)
    HUD.manualMarkButtons={}
    for i,key in ipairs(HUD.raidMarkKeys) do
        local style=HUD.manualMarkStyle(key)
        local chip=button(manual,"hud_ManualMark_"..key,style.classIcon and "Кл" or "",4+(i-1)*34,22,32,27)
        HUD.manualMarkButtons[i]=chip
        if not style.classIcon then
            local icon=make(chip,"TM_Icon","hud_ManualMarkIcon_"..key,3,1,26,25)
            icon:SetTransparentInput(true)
            local texture=HUD.markTextures[style.texture]
            if texture then icon:SetBackgroundTexture(texture) end
            icon:SetBackgroundColor(color(style.color))
        end
    end
    HUD.manualMarkButtons[#HUD.manualMarkButtons+1]=button(manual,"hud_ManualMarkClear","X",0,22,32,27)
    HUD.manualMarkButtons[#HUD.manualMarkButtons+1]=button(manual,"hud_ManualMarkReset","XX",0,22,32,27)
    HUD.renderManualMarkPanel()
    -- Restore the saved position using the final dimensions for this orientation.
    DnD.Init(manual,grip,true,true)
    local markMenu=panel(HUD.settingsBody,"hud_MarkMenu",17,242,564,math.ceil(#HUD.markStyleOrder/2)*39+10,theme.window)
    markMenu:SetPriority(100)
    HUD.widgets.markMenu=markMenu
    HUD.widgets.markChoices={}
    for i,key in ipairs(HUD.markStyleOrder) do
        local style=MARK_STYLES[key]
        local x=6+((i-1)%2)*277
        local y=5+math.floor((i-1)/2)*39
        local row=button(markMenu,"hud_MarkChoice_"..key,style.label,x,y,272,36)
        local icon=make(row,"TM_Icon","hud_MarkSample_"..key,7,2,32,32)
        icon:SetTransparentInput(true)
        local texture=HUD.markTextures[style.texture]
        if texture then icon:SetBackgroundTexture(texture) end
        icon:SetBackgroundColor(color(style.color or "#FFE533"))
        HUD.widgets.markChoices[key]=row
    end
    markMenu:Show(false)

    HUD.widgets.markStatus=addMark(label(HUD.settingsBody,"hud_MarkStatus","",17,635,560,59))
    HUD.widgets.drControls={}
    HUD.widgets.drKinds={}
    local function addDR(w) table.insert(HUD.widgets.drControls,w);return w end
    HUD.widgets.drToggle=addDR(button(HUD.settingsBody,"hud_DRToggle","",17,129,566,34))
    HUD.widgets.drSize=addDR(label(HUD.settingsBody,"hud_DRSize","",17,180,360,27))
    addDR(button(HUD.settingsBody,"hud_DRQuickMinus","-",439,178,60,30))
    addDR(button(HUD.settingsBody,"hud_DRQuickPlus","+",511,178,60,30))
    HUD.widgets.drTimerToggle=addDR(button(HUD.settingsBody,"hud_DRTimer","",17,224,272,33))
    HUD.widgets.drBlinkToggle=addDR(button(HUD.settingsBody,"hud_DRBlink","",304,224,279,33))
    addDR(label(HUD.settingsBody,"hud_DRTypes","Типы контроля",17,274,566,24))
    for i,kind in ipairs(DR_TYPES) do
        HUD.widgets.drKinds[kind]=addDR(button(HUD.settingsBody,"hud_DRKind_"..kind,"",17,308+(i-1)*42,566,34))
    end
    HUD.widgets.overviewControls={}
    local function addOverview(w) table.insert(HUD.widgets.overviewControls,w);return w end
    local function overviewGroup(key,title,y,width)
        local heading,line=section(HUD.settingsBody,key,title,y,width)
        addOverview(heading)
        addOverview(line)
    end
    overviewGroup("TargetInteraction","Выбор и отображение",113,204)
    overviewGroup("TargetDimensions","Размеры панели",229,167)
    overviewGroup("TargetSpacing","Эффекты и откаты",740,184)
    HUD.widgets.overviewClass=addOverview(button(HUD.settingsBody,"hud_OverviewClass","",17,187,207,32))
    HUD.widgets.overviewClassBuffInput=make(HUD.settingsBody,"EdtShare","hud_OverviewClassBuffInput",233,188,218,30)
    HUD.widgets.overviewClassBuffApply=button(HUD.settingsBody,"hud_OverviewClassBuffApply","Сохранить баф",460,187,123,32)
    HUD.widgets.overviewClick=addOverview(button(HUD.settingsBody,"hud_OverviewClick","",17,144,566,34))
    HUD.widgets.overviewPercent=addOverview(button(HUD.settingsBody,"hud_OverviewPercent","",17,449,276,32))
    HUD.widgets.overviewPetsCheck=blueCheck(HUD.settingsBody,"hud_OverviewPets","",311,454,25)
    addOverview(HUD.widgets.overviewPetsCheck.click)
    HUD.widgets.overviewPetsLabel=addOverview(label(HUD.settingsBody,
        "hud_OverviewPetsLabel","Показывать питомцев",344,455,231,22))
    addOverview(HUD.checkLabel(HUD.widgets.overviewPetsCheck,HUD.settingsBody,336,453,239,25))
    local function overviewSize(code,caption,y)
        HUD.widgets["overview"..code.."Label"]=addOverview(label(HUD.settingsBody,
            "hud_Overview"..code.."Label",caption,17,y+4,275,24))
        addOverview(button(HUD.settingsBody,"hud_Overview"..code.."Dec","-",307,y,45,28))
        HUD.widgets["overview"..code.."Value"]=addOverview(make(HUD.settingsBody,
            "EdtShare","hud_Overview"..code.."Value",360,y,90,28))
        addOverview(button(HUD.settingsBody,"hud_Overview"..code.."Inc","+",458,y,45,28))
        addOverview(button(HUD.settingsBody,"hud_Overview"..code.."Apply","OK",511,y,72,28))
    end
    overviewSize("Width","Ширина панели (px)",276)
    overviewSize("Height","Высота строки (px)",318)
    overviewSize("Gap","Промежуток (px)",360)
    overviewSize("Count","Строк на странице",402)
    overviewSize("Gradient", "Градиент HP (%)", 489)
    HUD.widgets.overviewArmor=addOverview(button(HUD.settingsBody,"hud_OverviewArmor","",17,527,566,30))
    HUD.widgets.partyArmorButton=button(raidContent,"hud_PartyArmor","",14,205,267,32)
    overviewSize("ClassIcon", "Размер значка цели (px)",565)
    overviewSize("ArmorIcon", "Размер иконки брони (px)",604)
    addOverview(label(HUD.settingsBody,"hud_OverviewArmorNameLabel","Эффекты брони:",19,653,145,26))
    HUD.widgets.overviewArmorValue=addOverview(make(HUD.settingsBody,"EdtShare","hud_OverviewArmorValue",165,651,323,27))
    HUD.widgets.overviewArmorValue:SetText(ws(settings.overviewArmorBuffName))
    addOverview(button(HUD.settingsBody,"hud_OverviewArmorApply","OK",497,651,85,27))
    overviewSize("Darken", "Пустая часть HP (%)", 692)
    -- Compact +/- controls for the overview; all three fit on one line.
    local function overviewTune(key,code,x)
        HUD.widgets[key.."Label"]=addOverview(label(HUD.settingsBody,
            "hud_"..code.."Label","",x,783,115,23))
        addOverview(button(HUD.settingsBody,"hud_"..code.."Dec","-",x+117,779,28,29))
        addOverview(button(HUD.settingsBody,"hud_"..code.."Inc","+",x+149,779,28,29))
    end
    overviewTune("overviewBuffSize","OverviewBuffSize",17)
    overviewTune("overviewBuffGap","OverviewBuffGap",208)
    overviewTune("overviewCdGap","OverviewCdGap",399)
    -- Show just the two parent panels when navigating, not every child.
    HUD.widgets.layoutValues={}
    HUD.widgets.layoutPanels={}
    for n,title in ipairs({"Рейд","Цели"}) do
        local group=panel(HUD.settingsBody,"hud_LayoutGroup"..n,17,82+(n-1)*273,566,258,theme.surface)
        local box=panel(group,"hud_LayoutControls"..n,0,0,566,258,{r=0,g=0,b=0,a=0})
        section(group,"Layout"..n,title,12,78)
        local disabled=label(group,"hud_LayoutDisabled"..n,"Модуль выключен. Включите его в меню слева.",14,47,536,24)
        HUD.widgets.layoutPanels[n]={group=group,box=box,disabled=disabled}
        local lock=button(box,n==1 and "hud_LayoutLock" or "hud_LayoutTargetLock","",14,48,538,32)
        if n==1 then HUD.widgets.layoutLock=lock else HUD.widgets.layoutTargetLock=lock end
        for row=1,4 do
            local key=HUD.layoutEditorKeys[(n-1)*4+row]
            local y=92+(row-1)*40
            label(box,"hud_LayoutCaption"..key,HUD.layoutEditor[key].caption,14,y+3,316,24)
            HUD.widgets.layoutValues[key]=label(box,"hud_LayoutLabel"..key,"",418,y+3,74,24)
            button(box,"hud_Layout"..key.."Dec","-",338,y,54,30)
            button(box,"hud_Layout"..key.."Inc","+",498,y,54,30)
        end
    end
    HUD.widgets.layoutGuide=panel(HUD.settingsBody,"hud_LayoutGuide",22,631,553,58,{r=0,g=0,b=0,a=0})
    label(HUD.widgets.layoutGuide,"hud_LayoutGuideDemo","Включите «Просмотр», чтобы увидеть пример отряда.",0,2,553,24)
    label(HUD.widgets.layoutGuide,"hud_LayoutGuideDrag","Откройте замок и потяните панель за заголовок.",0,28,553,24)
    local body=HUD.settingsBody
    local colors=HUD.settingsColors
    HUD.widgets.targetFilterControls={}
    HUD.widgets.targetFilters={}
    local function addFilter(widget) table.insert(HUD.widgets.targetFilterControls,widget);return widget end
    addFilter(label(body,"hud_FilterHelp","Имена персонажей и существ через точку с запятой.",17,123,566,28))
    for i,entry in ipairs({{"Only","Только из списка"},{"Exclude","Скрыть из списка"}}) do
        local y=177+(i-1)*57
        addFilter(label(body,"hud_TargetFilterLabel"..entry[1],entry[2],17,y+3,154,24))
        HUD.widgets.targetFilters[entry[1]]=addFilter(make(body,"EdtShare","hud_TargetFilterInput"..entry[1],172,y,330,29))
        addFilter(button(body,"hud_TargetFilterApply"..entry[1],"OK",512,y,71,29))
    end
    local e={rows={}}
    HUD.widgets.encyclopedia=e
    e.root=panel(body,"hud_EncyRoot",13,83,574,719,colors.sidebar)
    e.list=panel(e.root,"hud_EncyList",0,0,574,671,colors.sidebar)
    e.addButton=button(e.list,"hud_EncyOpenAdd","+ Запись",7,10,99,31)
    e.search=make(e.list,"EdtShare","hud_EncySearchInput",7,51,473,29)
    e.search:SetText(ws(""))
    e.clear=button(e.list,"hud_EncyClear","Сброс",486,51,81,29)
    e.filter=button(e.list,"hud_EncyFilter","",471,10,96,31)
    e.scroll=make(e.list,"Scr","hud_EncyScroll",7,101,560,540)
    e.stats=label(e.list,"hud_EncyStats","",7,646,183,21)
    e.empty=label(e.list,"hud_EncyEmpty","Записей не найдено",12,108,192,24)
    e.details=panel(e.root,"hud_EncyDetails",217,0,357,366,colors.window)
    local details=e.details
    label(details,"hud_EncyOriginalLabel","Название записи",12,14,280,23)
    button(details,"hud_EncyCloseDetails","X",309,11,34,26)
    e.name=label(details,"hud_EncyName","",12,39,333,45)
    label(details,"hud_EncyAliasLabel","Отображаемое имя",12,91,315,23)
    e.alias=make(details,"EdtShare","hud_EncyAliasInput",12,116,331,29)
    label(details,"hud_EncyIconLabel","Иконка • название эффекта-источника",12,155,331,23)
    e.iconName=make(details,"EdtShare","hud_EncyIconInput",12,181,287,29)
    e.icon=make(details,"TM_Icon","hud_EncyDetailIcon",310,181,31,29)
    button(details,"hud_EncySave","Сохранить имя и иконку",12,221,331,30)
    e.favorite=button(details,"hud_EncyFavorite","",12,270,146,30)
    button(details,"hud_EncyForget","Удалить из списка",12,317,331,30)
    e.status=label(e.root,"hud_EncyStatus","",12,675,550,40)
    e.modal=panel(e.root,"hud_EncyAddModal",0,0,574,719,{r=.02,g=.02,b=.03,a=.80})
    local dialog=panel(e.modal,"hud_EncyAddDialog",68,146,438,220,colors.window)
    label(dialog,"hud_EncyAddTitle","Новый эффект",15,11,318,27)
    label(dialog,"hud_EncyAddLabel","Название заклинания или эффекта",15,48,402,24)
    e.add=make(dialog,"EdtShare","hud_EncyAddInput",15,78,408,31)
    button(dialog,"hud_EncyAdd","Добавить",15,128,187,33)
    button(dialog,"hud_EncyCancel","Отмена",235,128,188,33)
    e.addError=label(dialog,"hud_EncyAddError","",15,175,408,32)
    e.modal:Show(false)
    e.root:Show(false)
    local picker={rows={}}
    HUD.widgets.assignmentPicker=picker
    picker.root=panel(body,"hud_AssignmentModal",0,102,600,709,{r=.02,g=.02,b=.035,a=.94})
    local card=panel(picker.root,"hud_AssignmentCard",23,18,554,640,colors.window)
    picker.title=label(card,"hud_AssignmentTitle","",16,11,452,29)
    button(card,"hud_AssignmentClose","X",496,10,40,29)
    picker.search=make(card,"EdtShare","hud_AssignmentInput",16,56,380,31)
    button(card,"hud_AssignmentSearch","Найти",410,56,126,31)
    for i=1,10 do
        local line=panel(card,"hud_AssignmentEntry"..i,16,104+(i-1)*43,520,37,colors.surface)
        local check=blueCheck(line,"hud_AssignmentPick"..i,"",6,7,24)
        local icon=make(line,"TM_Icon","hud_AssignmentIcon"..i,39,7,23,23)
        picker.rows[i]={line=line,check=check,label=label(line,"hud_AssignmentName"..i,"",73,8,430,24),icon=icon}
        HUD.checkLabel(check,line,30,1,488,35)
    end
    picker.empty=label(card,"hud_AssignmentEmpty","Нет подходящих записей. Добавьте их в списке способностей.",16,129,520,32)
    button(card,"hud_AssignmentPrev","<",16,559,44,31)
    picker.count=label(card,"hud_AssignmentCount","",74,564,210,24)
    button(card,"hud_AssignmentNext",">",492,559,44,31)
    button(card,"hud_AssignmentOpenCatalog","Открыть список способностей",16,601,520,28)
    picker.root:Show(false)
    HUD.settingsFrame:Show(false)
    return true
end
local function applyHex(key,edit)
    local raw=clean(edit:GetText())
    local c=normalizedHex(raw)
    if not c then
        setTxt(HUD.widgets.hint,"Некорректный HEX. Пример: #30BC59")
        return
    end
    settings[key]=c
    saveCfg();renderSettings();drawRoster()
end
local function applySizeInput(code)
    local spec=SIZE_SPECS[code]
    if not spec then return end
    local widget=HUD.widgets["size"..code.."Value"]
    if not widget then return end
    local raw=clean(widget:GetText())
    local number=tonumber(raw)
    -- Only positive integer pixels/counts, not fractional values or expressions.
    if not raw:match("^%d+$") or not number then
        widget:SetText(ws(tostring(settings[spec.key])))
        return
    end
    settings[spec.key]=clampNum(number,spec.low,spec.high,DEFAULT[spec.key])
    saveCfg();reflowAll();renderSettings();drawRoster()
end
local function syncHexFields()
    HUD.widgets.hpHex:SetText(ws(settings.hpColor))
    HUD.widgets.shieldHex:SetText(ws(settings.shieldColor))
    HUD.widgets.frameHex:SetText(ws(settings.frameColor))
end
local function reportError(section,err)
    HUD.lastError=tostring(section)..": "..tostring(err)
    -- Long /Mods/Addons/... paths are unreadable on a 300 px party frame.
    -- Keep complete text internally and show the Lua line and reason.
    local line=tostring(err):match("Main%.lua:(%d+)") or "?"
    local reason=tostring(err):match("Main%.lua:%d+:%s*(.*)") or tostring(err)
    reason=reason:gsub("^/Mods/Addons/[^:]+:%s*","")
    local concise="APH "..tostring(section).." L"..line..": "..reason
    if common.LogInfo and HUD.loggedError~=HUD.lastError then
        HUD.loggedError=HUD.lastError
        pcall(common.LogInfo,common.GetAddonName(),HUD.lastError)
    end
    if HUD.emptyHint and HUD.emptyHint:IsValid() then
        setTxt(HUD.emptyHint,concise)
        HUD.emptyHint:Show(true)
    end
    if HUD.errorDetail and HUD.errorDetail:IsValid() then
        setTxt(HUD.errorDetail,concise)
        HUD.errorDetail:Show(true)
    end
end
refreshDragPermission=function()
    local unlocked=(settings.dragUnlocked==true)
    local settingsOpen=HUD.settingsFrame~=nil and HUD.settingsFrame:IsVisibleEx()
    local allowed=unlocked
    if HUD.settingsHeader then DnD.Enable(HUD.settingsHeader,settingsOpen==true) end
    if HUD.launch then HUD.launch:Show(true) end
    if HUD.groupMiniLock then HUD.variant(HUD.groupMiniLock,unlocked) end
    if HUD.overviewLock then HUD.variant(HUD.overviewLock,settings.overviewDragUnlocked) end
    for _,surface in ipairs(HUD.overviewGripSurfaces or {}) do
        DnD.Enable(surface,settings.overviewDragUnlocked)
    end
    for _,surface in ipairs(HUD.groupGripSurfaces or {}) do DnD.Enable(surface,allowed) end
    for _,row in ipairs(HUD.rows) do
        if row.dragGrip then
            local gripEnabled=unlocked and HUD.isRaid==true and not inPreviewMode()
            DnD.Enable(row.dragGrip,gripEnabled and row.currentlyVisible==true)
        end
    end
    if HUD.groupDrag then HUD.groupDrag:Show(true) end
    HUD.dragPreviewOn=true
    reflowAll()
end

local function setSettingsVisible(open)
    if not HUD.settingsReady then
        reportError("settings_ui",HUD.settingsInitError or "settingsFrame not created")
        return
    end
    local wasOpen=HUD.settingsFrame:IsVisibleEx()
    if open then
        if not wasOpen then HUD.viewMode="preview" end
        local ok,err=pcall(renderSettings)
        if not ok then
            reportError("settings",err)
            return
        end
    else
        HUD.encyclopediaAddOpen=false
        HUD.assignmentPicker=nil
        HUD.stopScreenArrange()
    end
    if not open and HUD.noticeUI then HUD.noticeUI.menu:Show(false) end
    HUD.settingsFrame:Show(open)
    HUD.drawNotices()
    HUD.dragPreviewOn=true
    refreshDragPermission()
    if HUD.groupFrame then
        HUD.groupFrame:Show(settings.showGroup==true)
    end
    local ok2,err2=pcall(drawRoster)
    if not ok2 then reportError("preview",err2) end
    local ok5,err5=pcall(renderEnemyRoster)
    if not ok5 then reportError("enemy_roster",err5) end
end
local function openSettingsContext(key)
    local frame=HUD.settingsFrame
    if frame and frame:IsVisibleEx() and (not key or key==HUD.selectedSidebar) then
        setSettingsVisible(false)
        return
    end
    if key then HUD.selectSettingsPage(key) end
    setSettingsVisible(true)
end
local function onMarkButton(name)
    local prof=selectedMarkProfile()
    if name=="hud_MarkEnabled" then
        settings.showTargetMark=not settings.showTargetMark
    elseif name=="hud_MarkStyle" then
        HUD.markMenuOpen=not HUD.markMenuOpen
        renderSettings()
        return true
    elseif name:match("^hud_MarkChoice_") then
        local key=name:match("^hud_MarkChoice_(%a+)$")
        local style=key and MARK_STYLES[key]
        if not (HUD.markMenuOpen and style) then return true end
        prof.style=key
        if style.color and prof.colorMode=="custom" then prof.color=style.color end
        HUD.markMenuOpen=false
    elseif name=="hud_MarkColorMode" then
        prof.colorMode=prof.colorMode=="class" and "custom" or "class"
    elseif name=="hud_MarkPulse" then
        prof.pulse=not prof.pulse
    elseif name=="hud_MarkHexApply" then
        local value=normalizedHex(clean(HUD.widgets.markHex:GetText()))
        if not value then setTxt(HUD.widgets.markStatus,"Неверный HEX, пример: #FFE533");return true end
        prof.color=value
    elseif name=="hud_MarkSizeDec" then
        prof.size=clampNum(prof.size-10,50,300,100)
    elseif name=="hud_MarkSizeInc" then
        prof.size=clampNum(prof.size+10,50,300,100)
    elseif name=="hud_MarkXDec" then
        prof.offsetX=clampNum(prof.offsetX-5,-60,60,0)
    elseif name=="hud_MarkXInc" then
        prof.offsetX=clampNum(prof.offsetX+5,-60,60,0)
    elseif name=="hud_MarkYDec" then
        prof.offsetY=clampNum(prof.offsetY-1,-30,80,0)
    elseif name=="hud_MarkYInc" then
        prof.offsetY=clampNum(prof.offsetY+1,-30,80,0)
    else return false end
    saveCfg();refreshTargetMark()
    if renderEnemyRoster then renderEnemyRoster() end
    renderSettings()
    return true
end
local function onButton(p)
    local name=p and p.sender
    if type(name)~="string" or name=="" then name=p and p.widget and p.widget:GetName() or "" end
    if p and p.widget and not p.widget:IsVisibleEx() then return end
    name=name:match("^hud_CheckHit_(hud_.+)$") or name
    if HUD.page=="Items" and name:match("^hud_ItemOverlay") then
        if name=="hud_ItemOverlayToggle" then settings.itemOverlayEnabled=not settings.itemOverlayEnabled
        else
            local key=name:match("^hud_ItemOverlay_(%a+)$")
            if not key or not settings.itemOverlayEnabled then return end
            settings.itemOverlayHidden[key]=not settings.itemOverlayHidden[key]
        end
        saveCfg()
        HUD.itemsDirty=true
        HUD.refreshItemOverlays()
        renderSettings()
        return
    end
    if HUD.page=="Minimap" and (name=="hud_MinimapAlliesToggle" or name=="hud_MinimapDominationToggle") then
        local key=name=="hud_MinimapAlliesToggle" and "minimapAllies" or "minimapDomination"
        settings[key]=not settings[key]
        saveCfg()
        safeCall(HUD.updateMinimapAllies)
        renderSettings()
        return
    end
    local deleteIndex=tonumber(name:match("^hud_ManualMarkDelete(%d+)$"))
    if deleteIndex and HUD.manualMarkListRows[deleteIndex] then
        local targetName=HUD.manualMarkListRows[deleteIndex].name
        if targetName then
            settings.manualMarkNames[targetName]=nil
            for id in pairs(HUD.manualMarks) do
                if str(safeCall(object.GetName,id))==targetName then HUD.removeManualMark(id) end
            end
            saveCfg()
            HUD.renderManualMarkList()
        end
        return
    elseif name=="hud_ManualMarkPrev" or name=="hud_ManualMarkNext" then
        HUD.manualMarkPage=(HUD.manualMarkPage or 0)+(name=="hud_ManualMarkNext" and 1 or -1)
        HUD.renderManualMarkList()
        return
    end
    local direction,fieldIndex=name:match("^hud_ManualMark(%a+)(%d)$")
    local field=fieldIndex and HUD.manualMarkFields[tonumber(fieldIndex)]
    if field and (direction=="Less" or direction=="More") then
        local step=direction=="More" and field.step or -field.step
        settings[field.key]=math.max(field.min,math.min(field.max,settings[field.key]+step))
        for id in pairs(HUD.manualMarks) do HUD.removeManualMark(id) end
        HUD.updateManualMarks()
        saveCfg()
        renderSettings()
        return
    elseif name=="hud_ManualMarksVertical" then
        settings.manualMarkVertical=not settings.manualMarkVertical
        saveCfg()
        renderSettings()
        return
    elseif name=="hud_ManualMarkReset" then
        for id in pairs(HUD.manualMarks) do HUD.removeManualMark(id) end
        settings.manualMarkNames={}
        saveCfg()
        HUD.renderManualMarkList()
        return
    end
    if name=="hud_ManualMarksToggle" then
        local visible=settings.manualMarksEnabled and settings.manualMarkPanelVisible
        settings.manualMarksEnabled=true
        settings.manualMarkPanelVisible=not visible
        HUD.updateManualMarks()
        saveCfg()
        renderSettings()
        return
    elseif name=="hud_ManualMarkClear" then
        HUD.placeManualMark(nil)
        HUD.renderManualMarkList()
        return
    end
    local manualKey=name:match("^hud_ManualMark_(%a+)$")
    if manualKey and HUD.manualMarkStyle(manualKey) then
        HUD.placeManualMark(manualKey)
        HUD.renderManualMarkList()
        return
    end
    local use=tonumber(name:match("^hud_StatUse(%d+)$"))
    if use and HUD.statWidgets and HUD.statWidgets.quickButtons[use] then
        local w=HUD.statWidgets
        HUD.refreshStatQuick()
        local preset=w.quickButtons[use].active
        if preset then
            local message=HUD.statAction("Apply",preset)
            setTxt(w.status,message)
            local notice=w.quickNotice
            setTxt(notice,message)
            notice:Show(true)
            w.quickNoticeUntil=HUD.tick+6
        end
        return
    end
    if HUD.page=="Stats" and name:match("^hud_Stat") then
        local class=name:match("^hud_StatClass_(%u+)$")
        local w=HUD.statWidgets
        local message=""
        if class and CLASS_NAMES[class] then w.class=class;w.index=1;w.confirm=nil;w.quickPage=0;w.selectOpen=false;w.selectPage=0
        elseif name=="hud_StatSelect" then
            w.selectOpen=not w.selectOpen
            w.selectPage=math.floor((w.index-1)/8)
        elseif name=="hud_StatSelectPrev" or name=="hud_StatSelectNext" then
            w.selectPage=w.selectPage+(name=="hud_StatSelectNext" and 1 or -1)
        elseif name:match("^hud_StatSelectRow%d+$") then
            local index=w.selectPage*8+tonumber(name:match("%d+$"))
            if (HUD.statLibrary()[w.class] or {})[index] then w.index=index;w.confirm=nil end
            w.selectOpen=false
        elseif name=="hud_StatQuick" then
            w.selectOpen=false
            w.quickOpen=not w.quickOpen
        elseif name=="hud_StatQuickPrev" or name=="hud_StatQuickNext" then
            local list=HUD.statLibrary()[w.class] or {}
            local delta=name=="hud_StatQuickNext" and 1 or -1
            w.quickPage=math.max(0,math.min(math.ceil(#list/7)-1,(w.quickPage or 0)+delta))
        elseif name=="hud_StatNarrow" or name=="hud_StatWiden" then
            local data,section=HUD.statLibrary()
            local delta=name=="hud_StatWiden" and 5 or -5
            data.quickWidth=math.max(60,math.min(180,(tonumber(data.quickWidth) or 107)+delta))
            userMods.SetGlobalConfigSection(section,data)
        elseif name:match("^hud_StatScreen%d+$") then
            local data,section=HUD.statLibrary()
            local index=tonumber(name:match("%d+$"))+(w.quickPage or 0)*7
            local preset=(data[w.class] or {})[index]
            if preset and preset.equipment then
                preset.onScreen=not HUD.statOnScreen(data,w.class,preset)
                userMods.SetGlobalConfigSection(section,data)
            end
        else
            w.quickOpen=false
            message=HUD.statAction(name:match("^hud_Stat(%a+)$"))
        end
        setTxt(w.status,message)
        HUD.renderStats()
        return
    end
    if HUD.page=="Builds" and name:match("^hud_Build") then
        local class=name:match("^hud_BuildClass_(%u+)$")
        local message=""
        local w=HUD.buildWidgets
        if class and CLASS_NAMES[class] then
            HUD.buildDeleteClass=nil
            HUD.buildClass=class
            HUD.buildIndex=1
            w.selectOpen=false
            w.exportBox:Show(false)
        elseif name=="hud_BuildSelect" then
            w.selectOpen=not w.selectOpen
            w.selectPage=math.floor((HUD.buildIndex-1)/8)
        elseif name=="hud_BuildSelectPrev" or name=="hud_BuildSelectNext" then
            w.selectPage=w.selectPage+(name=="hud_BuildSelectNext" and 1 or -1)
        elseif name:match("^hud_BuildSelectRow%d+$") then
            local index=w.selectPage*8+tonumber(name:match("%d+$"))
            if (HUD.buildData()[HUD.buildClass] or {})[index] then HUD.buildIndex=index end
            HUD.buildDeleteClass=nil
            w.selectOpen=false
            w.exportBox:Show(false)
        else
            w.selectOpen=false
            message=HUD.buildAction(name:match("^hud_Build(%a+)$")) or ""
        end
        setTxt(HUD.buildWidgets.status,message)
        HUD.renderBuilds()
        return
    end
    local petClass=name:match("^hud_PetClass_(%u+)$")
    if petClass and HUD.petChecks[petClass] then
        settings.petBlockedClasses[petClass]=not settings.petBlockedClasses[petClass]
        saveCfg()
        HUD.checkPetTarget()
        renderSettings()
        return
    end
    local module=name:match("^hud_SideToggle_(%a+)$")
    local setting=module and HUD.sidebarModuleSettings[module]
    if setting then
        settings[setting]=not settings[setting]
        saveCfg()
        if module=="pets" then HUD.checkPetTarget()
        elseif module=="party" then
            HUD.groupFrame:Show(settings.showGroup)
            if settings.showGroup then drawRoster() else HUD.syncPersonalEvents() end
        elseif module=="overview" or module=="dr" then
            HUD.targetModeMenuOpen=false
            renderEnemyRoster()
        elseif module=="mark" then
            refreshTargetMark()
        elseif module=="notices" then
            HUD.noticeQueue={};HUD.noticeSeen={}
            HUD.syncNoticeUnits()
        elseif module=="sounds" then
            HUD.syncNoticeUnits()
        elseif module=="screen" then
            HUD.drawScreenBuffs()
        end
        if module=="party" or module=="overview" then HUD.syncCooldownCombatEvents() end
        renderSettings()
        return
    end
    local sb=name:match("^hud_SB(%w+)$")
    if sb and HUD.page=="ScreenBuffs" then
        sb=sb:match("^(%a+)Row$") or sb
        local d=HUD.screenDraft
        local w=HUD.screenControls
        local index=tonumber(sb:match("^Row(%d+)$") or sb:match("^Del(%d+)$"))
        local node=index and HUD.screenNodes[HUD.screenPage*10+index]
        local key=node and node.buff
        local dirty=false
        if sb=="Add" then HUD.screenMenu=not HUD.screenMenu
        elseif node and not key and sb:match("^Del") then
            local removed={}
            for _,i in ipairs(HUD.screenPanelIds) do
                local form=HUD.screenForm(i)
                if i==node.form or (form.container or 1)==node.container then
                    removed[i]=true
                    settings.screenForms["form"..i]={deleted=true,container=form.container or 1}
                end
            end
            for id,rule in pairs(settings.screenBuffRules) do
                if removed[rule.form] then settings.screenBuffRules[id]=nil;HUD.screenCooldowns[id]=nil end
            end
            local selected=removed[HUD.screenIndex] or node.container==HUD.screenContainer
            HUD.reindexScreenTree(node.container)
            if selected then
                HUD.selectScreenContainer(node.container and math.min(node.container,settings.screenContainers)
                    or HUD.screenContainer)
            end
            dirty=true
        elseif node and node.form then HUD.screenIndex=node.form;HUD.screenMode="panel";HUD.screenSelection=nil
        elseif node and node.container then
            HUD.selectScreenContainer(node.container)
            HUD.screenMode="container";HUD.screenSelection=nil
        elseif key and sb:match("^Del") then settings.screenBuffRules[key]=nil;HUD.screenCooldowns[key]=nil
            if HUD.screenSelection==key then HUD.screenSelection=nil;HUD.screenMode="panel" end
            dirty=true
        elseif key then
            HUD.screenMode="effect";HUD.screenSelection=key
            local rule=settings.screenBuffRules[key]
            d.filters={}
            for k,v in pairs(HUD.ruleFilters(rule)) do d.filters[k]=v end
            d.precision=rule.precision
            for field,value in pairs({cooldown=0,blinkMs=300,red=255,green=255,blue=255,alpha=40}) do w[field]:SetText(ws(tostring(rule[field] or value))) end
            d.host=rule.host;d.npc=rule.npc;d.blink=rule.blink;d.infinite=rule.infinite
            for _,field in ipairs({"long","short"}) do w[field]:SetText(ws(tostring(rule[field] or ""))) end
            d.enabled=rule.enabled;d.kind=rule.kind;d.source=rule.source
            w.input:SetText(ws(rule.name or key));d.target=rule.target;d.timer=rule.timer;d.stacks=rule.stacks
        elseif sb=="Enable" then settings.screenEnabled=not settings.screenEnabled;dirty=true
        elseif sb=="Precise" then settings.screenPreciseNames=not settings.screenPreciseNames;dirty=true
        elseif sb=="Arrange" then HUD.screenArrange=not HUD.screenArrange
        elseif sb=="NewContainer" or sb=="NewForm" then
            local container=HUD.screenContainer
            if sb=="NewContainer" then
                settings.screenContainers=settings.screenContainers+1
                container=settings.screenContainers
            elseif not container or container==0 then return end
            repeat
                settings.screenFormCount=settings.screenFormCount+1
            until not settings.screenForms["form"..settings.screenFormCount]
            HUD.screenMenu=false;HUD.screenMode=sb=="NewContainer" and "container" or "panel"
            HUD.screenIndex=settings.screenFormCount
            HUD.screenSelection=nil
            local f=HUD.screenForm(HUD.screenIndex)
            f.container=container;settings.screenForms["form"..HUD.screenIndex]=f
            HUD.reindexScreenTree()
            HUD.screenPage=0;dirty=true
        elseif sb=="Form" or sb=="Container" then
            if settings.screenContainers==0 then return end
            local c=HUD.screenContainer
            if sb=="Container" then c=c%settings.screenContainers+1 end
            local index=HUD.screenPanelNumbers[HUD.screenIndex] or 0
            for n=1,#HUD.screenPanelIds do
                local i=HUD.screenPanelIds[(index+n-1)%#HUD.screenPanelIds+1]
                if (HUD.screenForm(i).container or 1)==c then HUD.screenIndex=i;break end
            end
            HUD.screenPage=0
        elseif sb=="NewBuff" then
            if not HUD.screenPanelNumbers[HUD.screenIndex] then return end
            HUD.screenMenu=false;HUD.screenMode="effect";HUD.screenSelection=nil
            HUD.screenDraft={timer=true,stacks=true}
            for field,value in pairs({cooldown=0,blinkMs=300,red=255,green=255,blue=255,alpha=40}) do w[field]:SetText(ws(tostring(value))) end
            for _,key in ipairs({"input","long","short"}) do w[key]:SetText(ws("")) end
        elseif w.checks[sb] and not ({Active=true,Timer=true,Stacks=true,Blink=true})[sb] then
            d.filters=HUD.ruleFilters(d);d.filters[sb]=not d.filters[sb]
        elseif sb=="Catalog" then
            HUD.assignmentPicker={screen=true,page=1,query=""}
            HUD.widgets.assignmentPicker.search:SetText(ws(""))
            HUD.renderAssignmentPicker()
        elseif sb=="Reset" then HUD.screenCooldowns={}
        elseif sb=="MapReset" then settings.screenResetMap=not settings.screenResetMap;dirty=true
        elseif sb=="Precision" then d.precision=(d.precision or 1)%3+1
        elseif sb=="Host" then d.host=(d.host or 1)%3+1
        elseif sb=="Infinite" then d.infinite=not d.infinite
        elseif sb=="Blink" then d.blink=not d.blink
        elseif sb=="Npc" then d.npc=not d.npc
        elseif sb=="Target" then d.target=not d.target
        elseif sb=="Source" then d.source=(d.source or 1)%#HUD.screenSources+1
        elseif sb=="Kind" then d.kind=(d.kind or 1)%#HUD.screenKinds+1
        elseif sb=="Active" then d.enabled=d.enabled==false
        elseif sb=="PanelOn" or sb=="Direction" or sb=="Rename" then
            local f=HUD.screenForm(HUD.screenIndex)
            if sb=="Direction" then f.direction=(f.direction or 1)%4+1
            elseif sb=="Rename" then f.name=HUD.Encyclopedia.PlainName(clean(w.panelName:GetText()))
            else f.enabled=f.enabled==false end
            settings.screenForms["form"..HUD.screenIndex]=f;dirty=true
        elseif sb=="Timer" then d.timer=not d.timer
        elseif sb=="Stacks" then d.stacks=not d.stacks
        elseif sb=="Prev" then HUD.screenPage=math.max(0,HUD.screenPage-1)
        elseif sb=="Next" then HUD.screenPage=HUD.screenPage+1
        elseif sb=="Save" then
            if not HUD.screenPanelNumbers[HUD.screenIndex] then return end
            local buff=settings.screenPreciseNames and HUD.screenPlainName(w.input:GetText()) or HUD.Encyclopedia.PlainName(clean(w.input:GetText()))
            if not buff and not HUD.ruleFilters(d).Named then buff="Любой эффект" end
            if buff then
                local key=HUD.screenSelection
                local old=key and settings.screenBuffRules[key]
                local order=0
                for _,rule in pairs(settings.screenBuffRules) do order=math.max(order,rule.order or 0) end
                if not old then
                    repeat
                        order=order+1
                        key="screenRule"..order
                    until not settings.screenBuffRules[key]
                end
                HUD.screenSelection=key
                local function bounded(field,default,low,high)
                    return math.min(high,math.max(low,tonumber(clean(w[field]:GetText())) or default))
                end
                HUD.screenCooldowns[key]=nil
                local filters={}
                for k,v in pairs(HUD.ruleFilters(d)) do filters[k]=v end
                settings.screenBuffRules[key]={filters=filters,cooldown=bounded("cooldown",0,0,86400),precision=d.precision,blinkMs=bounded("blinkMs",300,100,10000),red=bounded("red",255,0,255),green=bounded("green",255,0,255),blue=bounded("blue",255,0,255),alpha=bounded("alpha",40,0,100),name=buff,host=d.host,npc=d.npc,infinite=d.infinite,blink=d.blink,long=tonumber(clean(w.long:GetText())),short=tonumber(clean(w.short:GetText())),kind=d.kind,enabled=d.enabled,source=d.source,form=HUD.screenIndex,target=d.target,timer=d.timer,stacks=d.stacks,order=old and old.order or order}
                dirty=true
            end
        else
            local field=sb:match("^(%a-)[ID][ne][cc]$")
            local limits=({size={20,96,2},gap={0,24,1},columns={1,30,1},gapY={0,64,1},opacity={0,100,5},coolOpacity={0,100,5}})[field]
            if limits then
                local f=HUD.screenForm(HUD.screenIndex)
                f[field]=math.max(limits[1],math.min(limits[2],(f[field] or (field=="gapY" and f.gap or field=="coolOpacity" and 60 or 100))+(sb:match("Inc$") and 1 or -1)*limits[3]))
                settings.screenForms["form"..HUD.screenIndex]=f
                dirty=true
            end
        end
        if key or sb=="NewBuff" then
            HUD.loadingRGB=true
            for field,slider in pairs(w.rgb) do slider:SetPos(math.floor((tonumber(clean(w[field]:GetText())) or 255)*100/255+.5)) end
            HUD.loadingRGB=false
        end
        if dirty then saveCfg() end
        HUD.renderScreenSettings();HUD.drawScreenBuffs();return
    end
    if HUD.page=="Accept" then
        local key=name:match("^hud_Accept(%a+)$")
        local section=name:match("^hud_AcceptSection(%a+)$")
        if section then
            HUD.acceptOpenSection=HUD.acceptOpenSection~=section and section or nil
            HUD.renderAccept()
            return
        end
        if HUD.acceptEditing then
            local index=tonumber(name:match("^hud_AcceptEntry(%d+)$"))
            if index then
                local items=HUD.acceptItems(HUD.acceptEditing,clean(HUD.acceptEditorInput:GetText()))
                index=index+HUD.acceptListOffset
                local value=items[index]
                if value then
                    items[index]=value:sub(1,1)=="~" and value:sub(2) or "~"..value
                    HUD.acceptEditorInput:SetText(ws(table.concat(items,", ")))
                end
                HUD.renderAcceptEntries();return
            elseif key=="ListPrev" or key=="ListNext" then
                HUD.acceptListOffset=math.max(0,HUD.acceptListOffset+(key=="ListNext" and 8 or -8))
                HUD.renderAcceptEntries();return
            end
        end
        local gate=name:match("^hud_AcceptGate(%a+)$")
        if gate then
            gate=gate:gsub("Row$","")
            settings.acceptPrefs[gate.."Enabled"]=not HUD.sectionEnabled(gate)
            saveCfg();HUD.renderAccept();return
        end
        local id=name:match("^hud_AcceptField(%a+)$") or name:match("^hud_AcceptStore(%a+)$")
        local field=HUD.acceptFields[id]
        if field then
            local kind=field[1]
            if kind=="list" then
                HUD.acceptEditing=id
                setTxt(HUD.acceptEditorTitle,field[3])
                HUD.acceptEditorInput:SetText(ws(HUD.acceptPref(id) or ""))
                HUD.acceptListOffset=0
                HUD.renderAcceptEntries()
            elseif kind=="edit" then settings.acceptPrefs[id]=clean(field.widget:GetText());saveCfg()
            else
                local modes=kind=="map" and HUD.mapModes or HUD.peopleModes
                settings.acceptPrefs[id]=(HUD.acceptPref(id) or 1)%#modes+1
                saveCfg()
            end
            HUD.renderAccept();return
        end
        if key=="EditorSave" or key=="EditorClose" then
            if key=="EditorSave" and HUD.acceptEditing then
                settings.acceptPrefs[HUD.acceptEditing]=clean(HUD.acceptEditorInput:GetText())
                saveCfg()
            end
            HUD.acceptEditing=nil;HUD.renderAccept();return
        end
        if key then key=key:gsub("Row$","") end
        if key and HUD.acceptButtons[key] then
            settings.autoAcceptTypes[key]=not settings.autoAcceptTypes[key]
            saveCfg()
            HUD.renderAccept()
            return
        end
    end
    if HUD.page=="Notices" and name:match("^hud_Notice") then
        HUD.noticeClick(name:sub(11));return
    end
    if HUD.page=="Sounds" and name:match("^hud_Sound") then
        HUD.soundStatus=nil
        local pick=tonumber(name:match("^hud_SoundPick(%d+)$"))
        if pick and HUD.soundDropdownOpen and HUD.soundNames[pick] then HUD.soundIndex=pick end
        HUD.soundDropdownOpen=name=="hud_SoundChoice" and not HUD.soundDropdownOpen
        local index=tonumber(name:match("^hud_SoundRow(%d+)$") or name:match("^hud_SoundRemove(%d+)$"))
        local key=index and HUD.soundKeys[HUD.soundOffset+index]
        if key and name:match("Remove") then
            settings.soundRules[key]=nil
            saveCfg()
        elseif key then
            local rule=settings.soundRules[key]
            HUD.soundInput:SetText(ws(rule.name))
            HUD.soundEventIndex=rule.event
            HUD.soundIndex=rule.sound
            HUD.soundSideIndex=rule.side or 1
        elseif name=="hud_SoundTrigger" then HUD.soundEventIndex=HUD.soundEventIndex%#HUD.soundEvents+1
        elseif name=="hud_SoundSide" then HUD.soundSideIndex=HUD.soundSideIndex%#HUD.soundSides+1
        elseif name=="hud_SoundTest" then
            HUD.soundStatus=HUD.playCue(HUD.soundIndex) and "Прослушивание" or "Звук недоступен"
        elseif name=="hud_SoundPrev" then HUD.soundOffset=HUD.soundOffset-8
        elseif name=="hud_SoundNext" then HUD.soundOffset=HUD.soundOffset+8
        elseif name=="hud_SoundSave" then
            local plain=HUD.Encyclopedia.PlainName(clean(HUD.soundInput:GetText()))
            if HUD.soundEventIndex==2 and HUD.soundSideIndex==3 then
                HUD.soundStatus="Начало своего КД доступно только для своих способностей."
            elseif plain then
                settings.soundRules[HUD.Encyclopedia.NormalizeName(plain)]={name=plain,event=HUD.soundEventIndex,sound=HUD.soundIndex,side=HUD.soundSideIndex}
                saveCfg()
                HUD.soundStatus="Сохранено"
            else HUD.soundStatus="Введи название способности или эффекта." end
        end
        if name=="hud_SoundSave" or name:match("^hud_SoundRemove") then HUD.syncNoticeUnits() end
        HUD.renderSounds()
        return
    end
    local filter=tostring(name):match("^hud_TargetFilterApply(%a+)$")
    local input=filter and HUD.widgets.targetFilters[filter]
    if input then
        local names={}
        for item in clean(input:GetText()):gmatch("[^;]+") do
            local plain=HUD.Encyclopedia.PlainName(item)
            if plain then names[plain]=true end
        end
        settings["target"..filter]=names
        HUD.overviewPage=1
        saveCfg();renderEnemyRoster()
        return
    end
    if name=="hud_SaveAssignments" then
        setBtn(HUD.widgets.saveAssignments,"Ошибка сохранения")
        local expected=saveCfg()
        local current=userMods.GetGlobalConfigSection(common.GetAddonName())
        if current and tonumber(current.assignmentSchema)==2
            and HUD.equalAssignments(HUD.persistedAssignments(current),expected) then
            setBtn(HUD.widgets.saveAssignments,"Назначения сохранены")
        end
        return
    end
    if name=="hud_OpenEncyclopedia" then
        HUD.assignmentPicker={page=1,query=""}
        HUD.widgets.assignmentPicker.search:SetText(ws(""))
        HUD.renderAssignmentPicker()
        return
    end
    if name=="hud_AssignmentClose" then
        HUD.assignmentPicker=nil
        HUD.renderAssignmentPicker()
        return
    end
    local picker=HUD.assignmentPicker
    if picker then
        if name=="hud_AssignmentSearch" then
            picker.query=clean(HUD.widgets.assignmentPicker.search:GetText())
            picker.page=1
        elseif name=="hud_AssignmentPrev" or name=="hud_AssignmentNext" then
            picker.page=picker.page+(name=="hud_AssignmentNext" and 1 or -1)
        else
            local index=tonumber(tostring(name):match("^hud_AssignmentPick(%d+)$"))
            local row=index and HUD.widgets.assignmentPicker.rows[index]
            if row and row.item then
                if picker.screen then
                    HUD.screenControls.input:SetText(ws(row.item.name))
                    HUD.assignmentPicker=nil
                    HUD.renderAssignmentPicker()
                    return
                end
                HUD.toggleCatalogAssignment(row.item)
                saveCfg();drawRoster();renderEnemyRoster();renderSettings()
                return
            end
        end
        HUD.renderAssignmentPicker()
    end
    if name=="hud_AssignmentOpenCatalog" then
        HUD.selectSettingsPage("encyclopedia")
        renderSettings();return
    end
    if name=="hud_EncyOpenAdd" or name=="hud_EncyCancel" then
        HUD.encyclopediaAddOpen=name=="hud_EncyOpenAdd"
        HUD.encyclopediaAddError=nil
        HUD.widgets.encyclopedia.add:SetText(ws(""))
        HUD.renderEncyclopedia();return
    end
    if name=="hud_EncySave" then
        local meta=settings.encyclopediaEntries[HUD.encyclopediaSelected]
        local e=HUD.widgets.encyclopedia
        if meta then
            local alias=clean(e.alias:GetText())
            local iconName=clean(e.iconName:GetText())
            if (alias~="" and not HUD.Encyclopedia.PlainName(alias))
                or (iconName~="" and not HUD.Encyclopedia.PlainName(iconName)) then
                HUD.encyclopediaMessage="Допустимая длина имени и источника иконки — до 120 символов."
            else
                meta.label=HUD.Encyclopedia.PlainName(alias)
                meta.iconName=HUD.Encyclopedia.PlainName(iconName)
                HUD.encyclopediaJump=true
                HUD.encyclopediaMessage=meta.iconName and not HUD.catalogTexture({name=meta.iconName})
                    and "Иконка появится, когда аддон получит её от клиента." or "Сохранено"
                saveCfg()
            end
            HUD.renderEncyclopedia()
        end
        return
    end
    if name=="hud_EncySearch" or name=="hud_EncyClear" then
        local search=HUD.widgets.encyclopedia.search
        local query=name=="hud_EncyClear" and "" or clean(search:GetText())
        if query~=HUD.encyclopediaSearch then
            HUD.encyclopediaSearch=query
            HUD.encyclopediaResetScroll=true
            HUD.encyclopediaSelected=nil
            HUD.renderEncyclopedia()
        end
        if name=="hud_EncyClear" then search:SetText(ws("")) end
        return
    end
    if name=="hud_EncyFilter" then
        HUD.encyclopediaFilter=HUD.encyclopediaFilter=="favorite" and "all" or "favorite"
        HUD.encyclopediaResetScroll=true
        HUD.encyclopediaSelected=nil
        HUD.renderEncyclopedia()
        return
    end
    if name=="hud_EncyCloseDetails" then
        HUD.encyclopediaSelected=nil
        HUD.renderEncyclopedia()
        return
    end
    local pick=tonumber(tostring(name):match("^hud_EncyPick(%d+)$"))
    if pick then
        local item=HUD.encyclopediaResults and HUD.encyclopediaResults[pick]
        if item then
            if HUD.encyclopediaSelected==item.name then
                HUD.encyclopediaSelected=nil
            else
                HUD.encyclopediaSelected=item.name
            end
            HUD.renderEncyclopedia()
        end
        return
    end
    if name=="hud_EncyAdd" then
        if not HUD.encyclopediaAddOpen then return end
        local added=HUD.Encyclopedia.Add(settings,clean(HUD.widgets.encyclopedia.add:GetText()),"unknown")
        if added then
            HUD.loadCatalogBookIcons()
            HUD.encyclopediaAddOpen=false
            HUD.encyclopediaSelected=added
            HUD.encyclopediaJump=true
            HUD.encyclopediaSearch=""
            HUD.widgets.encyclopedia.search:SetText(ws(""))
            HUD.encyclopediaFilter="all"
            HUD.encyclopediaMessage="Запись добавлена."
            saveCfg()
        else
            HUD.encyclopediaAddError="Введите название длиной до 120 символов."
        end
        HUD.renderEncyclopedia();return
    end
    if name=="hud_EncyFavorite" then
        local selected=HUD.encyclopediaSelected
        if selected then
            local kind=settings.encyclopediaEntries[selected] and settings.encyclopediaEntries[selected].kind or "unknown"
            local favorite=HUD.Encyclopedia.ToggleFavorite(settings,selected,kind)
            HUD.encyclopediaMessage=favorite and "Запись добавлена в избранное." or "Запись удалена из избранного."
            saveCfg();HUD.renderEncyclopedia()
        end
        return
    end
    if name=="hud_EncyForget" then
        local selected=HUD.encyclopediaSelected
        if selected then
            local ok=HUD.Encyclopedia.Forget(settings,selected)
            HUD.encyclopediaMessage=ok and "Запись удалена." or "Сначала отключите назначения эффекта."
            if ok then
                HUD.encyclopediaSelected=nil
                saveCfg()
            end
            HUD.renderEncyclopedia()
        end
        return
    end
    local sidebarNav=tostring(name):match("^hud_SideNav_(%a+)$")
    if sidebarNav and HUD.sectionsByKey[sidebarNav] then
        HUD.selectSettingsPage(sidebarNav)
        renderSettings()
        return
    end
    local category=tostring(name):match("^hud_OverviewCategory_(%a+)$")
    if category and ROSTER_MODE_LABELS[category] then
        if HUD.page=="Cooldowns" and HUD.settingsContext=="target" and (category=="enemy" or category=="mob") then
            HUD.overviewEditMode=category
            HUD.targetProfile=overviewProfile(category)
            HUD.listPage=0
            HUD.assignmentPicker=nil
        elseif HUD.page=="Overview" then
            local enabled=settings.overviewModesEnabled
            enabled[category]=not enabled[category]
            if enabled[category] then
                settings.rosterMode=category
            elseif settings.rosterMode==category then
                for _,mode in ipairs(ROSTER_MODES) do
                    if enabled[mode] then settings.rosterMode=mode;break end
                end
            end
            HUD.overviewPage=1
            saveCfg()
            renderEnemyRoster()
        elseif category~="spectator" or HUD.page=="Effects" then
            if HUD.page=="Effects" then
                for i,mode in ipairs(ROSTER_MODES) do if mode==category then settings.targetEffectsTab=i;break end end
                saveCfg()
            end
            HUD.overviewEditMode=category
            HUD.selectSettingsPage("overview",HUD.page)
        end
        renderSettings()
        return
    end
    local drOption=({hud_DRTimer="drShowTimers",hud_DRBlink="drBlink"})[name]
    if drOption then
        settings[drOption]=not settings[drOption]
        saveCfg();renderEnemyRoster();renderSettings()
        return
    end
    local drKind=tostring(name):match("^hud_DRKind_(%a+)$")
    if drKind and HUD.drLabels[drKind] then
        settings.drKinds[drKind]=(settings.drKinds[drKind]==false)
        saveCfg();renderEnemyRoster();renderSettings()
        return
    end
    if name=="hud_RaidSettingsToggle" then
        HUD.raidSettingsExpanded=not HUD.raidSettingsExpanded
        renderSettings()
        return
    end
    if name=="hud_NativeRaid" then
        settings.showNativeRaid=settings.showNativeRaid==false
        HUD.syncNativeRaid()
        saveCfg()
        renderSettings()
        return
    end
    if tostring(name):match("^hud_Mark") then
        if onMarkButton(name) then return end
    end
    local sideIndex=tonumber(tostring(name):match("^hud_CooldownSide(%d+)$"))
    if sideIndex then
        local item=HUD.widgets.cooldownSliderItems[sideIndex]
        if HUD.page=="Cooldowns" and item then
            settings[item.key.."Sides"][item.name]=HUD.cooldownSide(item.key,item.name)=="left" and "right" or "left"
            saveCfg();drawRoster();renderEnemyRoster();renderSettings()
        end
        return
    end
    local contextCode,contextDelta=tostring(name):match("^hud_Context(%a+)Dec$") , -1
    if not contextCode then
        contextCode=tostring(name):match("^hud_Context(%a+)Inc$")
        contextDelta=1
    end
    if contextCode then
        local isParty=(HUD.settingsContext=="party")
        local key,low,high
        if contextCode=="EffectSize" then
            key=isParty and "buffIconSize" or "overviewBuffIconSize"
            low=12;high=isParty and 72 or 56
        elseif contextCode=="EffectGap" then
            key=isParty and "partyBuffIconGap" or "overviewBuffIconGap"
            low=0;high=16
        elseif contextCode=="CdSize" then
            key=isParty and "iconSize" or "overviewCooldownIconSize"
            low=12;high=64
        elseif contextCode=="CdGap" then
            key=isParty and "partyCooldownIconGap" or "overviewCooldownIconGap"
            low=0;high=16
        end
        if key then
            settings[key]=clampNum((settings[key] or 0)+contextDelta,low,high,DEFAULT[key])
            saveCfg();reflowAll();drawRoster();renderEnemyRoster();renderSettings()
            return
        end
    end
    local tuning={
        hud_PartyClassDec={"partyClassSize",-1,10,48},hud_PartyClassInc={"partyClassSize",1,10,48},
        hud_PartyShieldDec={"partyShieldHeight",-1,2,10},hud_PartyShieldInc={"partyShieldHeight",1,2,10},
        hud_PartyArmorDec={"partyArmorSize",-1,10,48},hud_PartyArmorInc={"partyArmorSize",1,10,48},
        hud_OverviewBuffSizeDec={"overviewBuffIconSize",-1,12,56},
        hud_OverviewBuffSizeInc={"overviewBuffIconSize",1,12,56},
        hud_OverviewBuffGapDec={"overviewBuffIconGap",-1,0,16},
        hud_OverviewBuffGapInc={"overviewBuffIconGap",1,0,16},
        hud_OverviewCdGapDec={"overviewCooldownIconGap",-1,0,16},
        hud_OverviewCdGapInc={"overviewCooldownIconGap",1,0,16},
        hud_PartyBuffGapDec={"partyBuffIconGap",-1,0,16},
        hud_PartyBuffGapInc={"partyBuffIconGap",1,0,16},
        hud_PartyCdGapDec={"partyCooldownIconGap",-1,0,16},
        hud_PartyCdGapInc={"partyCooldownIconGap",1,0,16}
    }
    local tune=tuning[name]
    if tune then
        settings[tune[1]]=clampNum((settings[tune[1]] or 0)+tune[2],tune[3],tune[4],DEFAULT[tune[1]])
        saveCfg();reflowAll();drawRoster();renderEnemyRoster();renderSettings()
        return
    end
    local raidVisibility=({hud_RaidShow1="raidShow1",hud_RaidShow2="raidShow2",
        hud_RaidTabGroup1="raidShow1",hud_RaidTabGroup2="raidShow2"})[name]
    if raidVisibility then
        local key=raidVisibility
        settings[key]=not settings[key]
        saveCfg();drawRoster();renderSettings();return
    end
    if name=="hud_DRSizeMinus" or name=="hud_DRSizePlus"
        or name=="hud_DRQuickMinus" or name=="hud_DRQuickPlus" then
        local change=(name=="hud_DRSizePlus" or name=="hud_DRQuickPlus") and 1 or -1
        settings.overviewDiminishingIconSize=clampNum(
            (settings.overviewDiminishingIconSize or 20)+change,14,40,20)
        saveCfg()
        renderEnemyRoster()
        renderSettings()
        return
    end
    if name=="hud_ToggleDiminishing" or name=="hud_DRToggle" then
        settings.overviewShowDiminishing=not settings.overviewShowDiminishing
        saveCfg()
        renderEnemyRoster()
        renderSettings()
        return
    end
    if name=="hud_CollapseGroup" or name=="hud_CollapseOverview" then
        local isGroup=name=="hud_CollapseGroup"
        local key=isGroup and "groupCollapsed" or "overviewCollapsed"
        settings[key]=not settings[key]
        saveCfg()
        if isGroup then drawRoster() else renderEnemyRoster() end
        return
    end
    if name=="hud_OverviewGear" then
        HUD.overviewEditMode=settings.rosterMode
        openSettingsContext("overview")
        return
    end
    if name=="hud_TargetShowBuffs" or name=="hud_TargetShowDebuffs" then
        local key=name=="hud_TargetShowBuffs" and "targetShowBuffs" or "targetShowDebuffs"
        settings[key]=settings[key]==false
        saveCfg();renderEnemyRoster();return
    end
    if name=="hud_InspectModeOpen" then
        HUD.targetModeMenuOpen=not HUD.targetModeMenuOpen
        renderEnemyRoster()
        return
    end
    if name=="hud_OverviewPrev" then
        HUD.overviewPage=math.max(1,(HUD.overviewPage or 1)-1)
        renderEnemyRoster();return
    end
    if name=="hud_OverviewNext" then
        HUD.overviewPage=(HUD.overviewPage or 1)+1
        renderEnemyRoster();return
    end
    if name=="hud_OverviewClassBuffApply" then
        local value=clean(HUD.widgets.overviewClassBuffInput:GetText())
        local buffName=HUD.Encyclopedia.PlainName(value)
        if buffName or value=="" then
            settings.overviewClassBuffName=buffName or ""
            HUD.displayedOverviewClassBuff=nil
            saveCfg();renderEnemyRoster();renderSettings()
        end
        return
    end
    if name=="hud_OverviewClass" then
        if settings.overviewShowAspect then
            settings.overviewShowAspect=false
            settings.overviewShowClass=true
            settings.overviewClassBuffMode=true
        elseif settings.overviewClassBuffMode then
            settings.overviewClassBuffMode=false
            settings.overviewShowClass=false
        elseif settings.overviewShowClass then
            settings.overviewShowAspect=true
            settings.overviewShowClass=false
        else
            settings.overviewShowClass=true
        end
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    if name=="hud_OverviewArmor" then
        settings.overviewShowArmor=not settings.overviewShowArmor
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    if name=="hud_PartyArmor" then
        settings.showPartyArmor=not settings.showPartyArmor
        saveCfg();reflowAll();drawRoster();renderSettings();return
    end
    if name=="hud_OverviewArmorApply" then
        local widget=HUD.widgets.overviewArmorValue
        local value=widget and clean(widget:GetText()) or ""
        if value~="" and #value<=200 then
            settings.overviewArmorBuffName=value
            saveCfg();renderEnemyRoster();drawRoster();renderSettings()
        end
        return
    end
    if name=="hud_OverviewPets" then
        settings.overviewShowPets=not settings.overviewShowPets
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    if name=="hud_OverviewPercent" then
        settings.overviewShowHpPercent=not settings.overviewShowHpPercent
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    if name=="hud_GroupHpPercent" then
        settings.showHpPercent=not settings.showHpPercent
        saveCfg();drawRoster();renderSettings();return
    end
    if name=="hud_OverviewClick" then
        settings.overviewClickTarget=not settings.overviewClickTarget
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    local ovCode,ovOp=tostring(name):match("^hud_Overview([A-Za-z]+)(Dec)$")
    if not ovCode then ovCode,ovOp=tostring(name):match("^hud_Overview([A-Za-z]+)(Inc)$") end
    if not ovCode then ovCode,ovOp=tostring(name):match("^hud_Overview([A-Za-z]+)(Apply)$") end
    local limits={Width={"overviewWidth",220,720},Height={"overviewRowHeight",24,80},
        Gap={"overviewRowGap",0,25},Count={"overviewPageSize",3,16},
        ClassIcon={"overviewClassIconSize",12,64},ArmorIcon={"overviewArmorIconSize",12,64},
        Darken={"overviewDarken",0,100},Gradient={"overviewGradient",0,100},
        DiminishingIcon={"overviewDiminishingIconSize",14,40}}
    local spec=limits[ovCode]
    if spec and ovOp then
        if ovOp=="Apply" then
            local edit=HUD.widgets["overview"..ovCode.."Value"]
            local raw=clean(edit:GetText())
            if raw:match("^%d+$") then
                settings[spec[1]]=clampNum(tonumber(raw),spec[2],spec[3],settings[spec[1]])
            end
        else
            settings[spec[1]]=clampNum(settings[spec[1]]+(ovOp=="Inc" and 1 or -1),
                spec[2],spec[3],settings[spec[1]])
        end
        HUD.overviewPage=1
        saveCfg();renderEnemyRoster();renderSettings();return
    end
    local mode=tostring(name):match("^hud_InspectMode_(%a+)$")
    if mode and ROSTER_MODE_LABELS[mode] then
        settings.rosterMode=mode
        if HUD.selectedSidebar=="overview" then HUD.selectSettingsPage("overview",HUD.page);renderSettings() end
        HUD.targetModeMenuOpen=false
        saveCfg()
        HUD.overviewPage=1
        renderEnemyRoster()
        return
    end
    local enemyIndex=tonumber(tostring(name):match("^hud_SelectEnemy(%d+)$"))
    if enemyIndex then
        local id=HUD.enemyRosterIDs and HUD.enemyRosterIDs[enemyIndex]
        if settings.overviewClickTarget and id and not inPreviewMode() then safeCall(avatar.SelectTarget,id) end
        return
    end
    local targetIndex=tonumber(tostring(name):match("^hud_Target(%d+)$"))
    if targetIndex then
        -- Selection is legal only inside mouse reaction handler. Preview cannot target.
        if not inPreviewMode() then
            local ally=HUD.roster[targetIndex]
            if ally and ally.id then safeCall(avatar.SelectTarget,ally.id) end
        end
        return
    end
    if name=="hud_OverviewLock" or name=="hud_LayoutTargetLock" then
        if not settings.showEnemyRoster then return end
        settings.overviewDragUnlocked=not settings.overviewDragUnlocked
        saveCfg();refreshDragPermission()
        if HUD.page=="Layout" then renderSettings() end
        return
    end
    if name=="hud_LayoutLock" or name=="hud_GroupMiniLock" then
        if not settings.showGroup then return end
        settings.dragUnlocked=not settings.dragUnlocked
        saveCfg();refreshDragPermission();drawRoster()
        if HUD.page=="Layout" then renderSettings() end
        return
    end
    if name=="hud_Launch" then
        if not DnD.IsDragging() then openSettingsContext() end
    elseif name=="hud_GroupMiniSettings" then
        openSettingsContext("party")
    elseif name=="hud_CloseSettings" then
        setSettingsVisible(false)
    elseif name=="hud_ViewPreview" or name=="hud_ViewParty" then
        HUD.viewMode=(name=="hud_ViewParty") and "party" or "preview"
        renderSettings();drawRoster();renderEnemyRoster()
    elseif name=="hud_LayoutArena" or name=="hud_LayoutRaid" or
        name=="hud_LayoutChd" or name=="hud_LayoutCustom" then
        local key=({hud_LayoutArena="arena",hud_LayoutRaid="raid",
            hud_LayoutChd="chd",hud_LayoutCustom="custom"})[name]
        if HUD.switchLayout(key) then
            saveCfg();reflowAll();drawRoster();renderEnemyRoster();renderSettings()
        end
    elseif name=="hud_LayoutSave" then
        HUD.saveLayoutPreset();saveCfg();renderSettings()
    elseif name=="hud_LayoutReset" then
        if HUD.resetLayoutPreset() then
            saveCfg();reflowAll();drawRoster();renderEnemyRoster();renderSettings()
        end
    elseif tostring(name):match("^hud_Layout[A-Za-z]+Dec$") or
        tostring(name):match("^hud_Layout[A-Za-z]+Inc$") then
        local key=tostring(name):match("^hud_Layout([A-Za-z]+)Dec$") or
            tostring(name):match("^hud_Layout([A-Za-z]+)Inc$")
        local direction=tostring(name):sub(-3)=="Inc" and "Inc" or "Dec"
        local spec=key and HUD.layoutEditor[key]
        if spec and HUD.page=="Layout" and ((key:match("^Party") and settings.showGroup) or
            (key:match("^Overview") and settings.showEnemyRoster)) then
            local delta=(direction=="Inc" and 1 or -1)*spec.step
            settings[spec.setting]=clampNum(settings[spec.setting]+delta,spec.low,spec.high,DEFAULT[spec.setting])
            saveCfg();reflowAll();drawRoster();renderEnemyRoster();renderSettings()
        end
    elseif string.sub(name,1,8)=="hud_Tab_" then
        local tab=string.sub(name,9)
        for _,allowed in ipairs(HUD.sectionsByKey[HUD.selectedSidebar].pages) do
            if allowed==tab then HUD.selectSettingsPage(HUD.selectedSidebar,tab);renderSettings();break end
        end
    elseif name=="hud_ShareScope" then
        local nextScope={all="effects",effects="cooldowns",cooldowns="all"}
        HUD.shareExportScope=nextScope[HUD.shareExportScope] or "all"
        renderSettings()
    elseif name=="hud_ShareMode" then
        HUD.shareImportMode=(HUD.shareImportMode=="merge") and "replace" or "merge"
        renderSettings()
    elseif name=="hud_ShareExport" then
        -- No export failure may escape the button handler. Engine edit-boxes can
        -- throw when SetText receives a large text or a widget is not ready.
        local generated,code,err=pcall(function()
            if not APH_CodeExchange or type(APH_CodeExchange.Encode)~="function" then
                return nil,"Модуль CodeExchange не загружен"
            end
            return APH_CodeExchange.Encode(HUD.shareExportScope,exportSnapshot(HUD.shareExportScope))
        end)
        if not generated then
            HUD.shareStatus="Ошибка сборки профиля: "..tostring(code)
        elseif not code then
            HUD.shareStatus="Ошибка экспорта: "..tostring(err)
        else
            local w=HUD.widgets.shareExportBox
            local setOK,setErr=pcall(function() w:SetText(ws(code)) end)
            if not setOK then
                -- Some client builds expose the text value via SetVal instead.
                local success,fallbackErr=pcall(function() w:SetVal("value",ws(code)) end)
                if success then setOK=true else setErr=fallbackErr end
            end
            if setOK then
                HUD.shareStatus="Код готов ("..tostring(#code).." символов). Выдели Ctrl+A и скопируй Ctrl+C."
            else
                HUD.shareStatus="Ошибка поля экспорта: "..tostring(setErr)
            end
        end
        renderSettings()
    elseif name=="hud_ShareVerify" then
        local readOK,packet,err=pcall(checkSharedCode)
        if not readOK then err=packet;packet=nil end
        if packet then
            HUD.shareStatus="Код проверен: "..shareLabel(packet.scope)..". "..profileCount(packet.data)
        else HUD.shareStatus="Ошибка: "..tostring(err) end
        renderSettings()
    elseif name=="hud_ShareApply" then
        local packet=HUD.shareValidated
        if not packet or HUD.shareValidatedText~=currentShareCode() then
            HUD.shareStatus="Сначала нажми ПРОВЕРИТЬ КОД (или проверь изменённый код)."
        else
            local ok,err=verifyShareData(packet)
            if not ok then HUD.shareStatus="Ошибка проверки: "..tostring(err)
            else
                local applied,saved=pcall(applySharedData,packet,HUD.shareImportMode)
                if applied then
                    HUD.shareStatus="Импорт выполнен ("..(HUD.shareImportMode=="merge" and "объединение" or "замена").."). "..profileCount(packet.data)
                    HUD.shareValidated=nil;HUD.shareValidatedText=nil
                    reflowAll();drawRoster();refreshTargetMark()
                else HUD.shareStatus="Ошибка импорта: "..tostring(saved) end
            end
        end
        renderSettings()
    elseif name=="hud_PrevPage" then
        HUD.listPage=math.max(0,HUD.listPage-1);renderSettings()
    elseif name=="hud_NextPage" then
        HUD.listPage=HUD.listPage+1;renderSettings()
    elseif name=="hud_FlashFrameToggle" then
        local item=getSelectedFlashItem(pageItems())
        if item then
            local rule=getFlashRule(item.page,item.name,true)
            rule.frameBlink=not (rule.frameBlink==true)
            saveCfg();renderSettings();drawRoster();renderEnemyRoster()
        end
    elseif name=="hud_Add" then updateSetting(true)
    elseif name=="hud_Remove" then updateSetting(false)
    elseif tostring(name):match("^hud_EffectSelect%d+$") then
        local i=tonumber(tostring(name):match("^hud_EffectSelect(%d+)$"))
        local item=flashRowItem(i)
        if item then
            selectFlashItem(item)
            renderSettings()
        end
    elseif tostring(name):match("^hud_EffectAlly%d+$") then
        toggleEffectAudience(tonumber(tostring(name):match("^hud_EffectAlly(%d+)$")),HUD.effectScope)
    elseif tostring(name):match("^hud_EffectEnemy%d+$") then
        toggleEffectAudience(tonumber(tostring(name):match("^hud_EffectEnemy(%d+)$")),HUD.effectScope)
    elseif tostring(name):match("^hud_EffectSide%d+$") then
        toggleEffectSide(tonumber(tostring(name):match("^hud_EffectSide(%d+)$")))
    elseif tostring(name):match("^hud_FlashToggle%d+$") then
        flashRowToggle(tonumber(tostring(name):match("^hud_FlashToggle(%d+)$")))
    elseif tostring(name):match("^hud_FlashFrame%d+$") then
        flashRowFrameToggle(tonumber(tostring(name):match("^hud_FlashFrame(%d+)$")))
    elseif tostring(name):match("^hud_FlashColor%d+$") then
        flashRowColor(tonumber(tostring(name):match("^hud_FlashColor(%d+)$")))
    elseif name=="hud_FlashApply" then
        applyFlashHex()
    elseif name=="hud_FlashSpeedDec" or name=="hud_FlashSpeedInc" then
        local step=name=="hud_FlashSpeedInc" and 1 or -1
        local key=flashPeriodKey(HUD.effectScope)
        settings[key]=normalizeFlashPeriod(settings[key]+step*0.1)
        -- Do not reset the shared 100ms clock: changing one panel's period
        -- must not restart blinking in the other three panels.
        saveCfg();renderSettings();refreshFlashVisibility()
    elseif tostring(name):match("^hud_Delete%d+$") then
        local index=tonumber(name:match("^hud_Delete(%d+)$"))
        HUD.removeListedAssignment(pageItems()[HUD.listPage*9+index])
        saveCfg();drawRoster();renderEnemyRoster();renderSettings()
    elseif name=="hud_AlertControls" then
        local key=profileAlertOption("Controls")
        settings[key]=not settings[key]
        saveCfg();renderSettings();drawRoster();renderEnemyRoster()
    elseif name=="hud_AlertDispellable" then
        local key=profileAlertOption("Dispellable")
        settings[key]=not settings[key]
        saveCfg();renderSettings();drawRoster();renderEnemyRoster()
    elseif name=="hud_AlertNext" then
        local key=profileAlertOption("Color")
        settings[key]=nextPalette(settings[key])
        HUD.widgets.alertHex:SetText(ws(settings[key]))
        saveCfg();renderSettings();drawRoster();renderEnemyRoster()
    elseif name=="hud_AlertApply" then
        applyHex(profileAlertOption("Color"),HUD.widgets.alertHex)
    elseif name=="hud_Position" then
        settings.cooldownPosition=({right="left",left="bottom",bottom="right"})[settings.cooldownPosition] or "right"
        saveCfg();reflowAll();renderSettings();drawRoster()
    elseif name=="hud_MarkGeneral" then
        settings.showTargetMark=not settings.showTargetMark
        saveCfg();refreshTargetMark();renderSettings()
    elseif name=="hud_ToggleOverviewGeneral" then
        settings.showEnemyRoster=not settings.showEnemyRoster
        HUD.targetModeMenuOpen=false
        saveCfg();renderEnemyRoster();renderSettings()
    elseif name=="hud_Auto" then
        settings.showCooldowns=not settings.showCooldowns
        saveCfg();reflowAll();renderSettings();drawRoster()
    elseif name=="hud_CdScope" or name=="hud_EffectScope" then
        -- Scope is determined by the panel's own settings gear.
        return
    elseif name=="hud_CdEntryMode" then
        local key=profileCooldownModeKey()
        settings[key]=settings[key]=="auto" and "manual" or "auto"
        saveCfg();renderSettings()
    elseif name=="hud_PartyClassBuffApply" then
        local value=clean(HUD.widgets.partyClassBuffInput:GetText())
        local buffName=HUD.Encyclopedia.PlainName(value)
        if buffName or value=="" then
            settings.partyClassBuffName=buffName or ""
            HUD.displayedPartyClassBuff=nil
            saveCfg();drawRoster();renderSettings()
        end
        return
    elseif name=="hud_ShowClass" then
        if not settings.showClass then
            settings.showClass=true
            settings.partyClassBuffMode=false
        elseif settings.partyClassBuffMode then
            settings.showClass=false
            settings.partyClassBuffMode=false
        else
            settings.partyClassBuffMode=true
        end
        saveCfg();reflowAll();drawRoster();renderSettings()
        return
    elseif name=="hud_HpNext" then
        settings.hpColor=nextPalette(settings.hpColor)
        syncHexFields();saveCfg();renderSettings();drawRoster()
    elseif name=="hud_ShieldNext" then
        settings.shieldColor=nextPalette(settings.shieldColor)
        syncHexFields();saveCfg();renderSettings();drawRoster()
    elseif name=="hud_FrameNext" then
        settings.frameColor=nextPalette(settings.frameColor)
        syncHexFields();saveCfg();renderSettings();drawRoster()
    elseif name=="hud_HpApply" then applyHex("hpColor",HUD.widgets.hpHex)
    elseif name=="hud_ShieldApply" then applyHex("shieldColor",HUD.widgets.shieldHex)
    elseif name=="hud_FrameApply" then applyHex("frameColor",HUD.widgets.frameHex)
    elseif name:match("^hud_([%a]+)Apply$") and SIZE_SPECS[name:match("^hud_([%a]+)Apply$")] then
        applySizeInput(name:match("^hud_([%a]+)Apply$"))
    elseif name=="hud_WidthDec" or name=="hud_WidthInc" or
        name=="hud_HeightDec" or name=="hud_HeightInc" or
        name=="hud_IconDec" or name=="hud_IconInc" or
        name=="hud_BuffDec" or name=="hud_BuffInc" or
        name=="hud_BuffCountDec" or name=="hud_BuffCountInc" or
        name=="hud_GapDec" or name=="hud_GapInc" then
        local changes={
            hud_WidthDec={"frameWidth",-1,240,720},
            hud_WidthInc={"frameWidth",1,240,720},
            hud_HeightDec={"rowHeight",-1,58,120},
            hud_HeightInc={"rowHeight",1,58,120},
            hud_IconDec={"iconSize",-1,12,64},
            hud_IconInc={"iconSize",1,12,64},
            hud_BuffDec={"buffIconSize",-1,12,72},
            hud_BuffInc={"buffIconSize",1,12,72},
            hud_BuffCountDec={"buffIconCount",-1,1,10},
            hud_BuffCountInc={"buffIconCount",1,1,10},
            hud_GapDec={"rowSpacing",-1,0,60},
            hud_GapInc={"rowSpacing",1,0,60}
        }
        local spec=changes[name]
        if spec then
            settings[spec[1]]=clampNum(settings[spec[1]]+spec[2],spec[3],spec[4],DEFAULT[spec[1]])
            saveCfg();reflowAll();renderSettings();drawRoster()
        end
    end
end

local function onEnter(p)
    if HUD.settingsModuleDisabled() then return end
    local name=p and p.sender
    if type(name)~="string" or name=="" then name=p and p.widget and p.widget:GetName() or "" end
    if tostring(name):match("^hud_TargetFilterInput(%a+)$") then
        onButton({sender=name:gsub("Input","Apply")})
    elseif name=="hud_AssignmentInput" then
        onButton({sender="hud_AssignmentSearch"})
    elseif name=="hud_OverviewClassBuffInput" then
        onButton({sender="hud_OverviewClassBuffApply"})
    elseif name=="hud_PartyClassBuffInput" then
        onButton({sender="hud_PartyClassBuffApply"})
    elseif name=="hud_EncySearchInput" then
        onButton({sender="hud_EncySearch"})
    elseif name=="hud_EncyAddInput" then
        onButton({sender="hud_EncyAdd"})
    elseif name=="hud_EncyAliasInput" or name=="hud_EncyIconInput" then
        onButton({sender="hud_EncySave"})
    elseif name=="hud_Edit" then
        updateSetting(true)
    elseif tostring(name):match("^hud_Overview([A-Za-z]+)Value$") then
        local code=tostring(name):match("^hud_Overview([A-Za-z]+)Value$")
        onButton({sender="hud_Overview"..code.."Apply"})
    else
        local code=tostring(name):match("^hud_([%a]+)Value$")
        if code and SIZE_SPECS[code] then applySizeInput(code) end
    end
end

local function safeUI(fn,section)
    return function(params)
        local ok,err=pcall(fn,params)
        if not ok then
            if section=="timer" or section=="flash_timer" or section=="units" then
                HUD.worldList,HUD.inWorldBatch=nil,false
            end
            local source=section
            if section=="click" then
                local sender=params and params.sender
                if not sender and params and params.widget then
                    local okName,value=pcall(function() return params.widget:GetName() end)
                    if okName then sender=value end
                end
                source="click/"..tostring(sender or "?")
            end
            if section=="click" and HUD.page=="Share" then
                HUD.shareStatus="Ошибка кнопки: "..tostring(err)
                if HUD.widgets.shareStatus then
                    pcall(function() setTxt(HUD.widgets.shareStatus,HUD.shareStatus) end)
                end
            end
            reportError(source,err)
        elseif section=="click" and HUD.lastError and HUD.lastError:match("^click/") then
            -- Clear a stale click error after a later successful action.
            HUD.lastError=nil
            if HUD.errorDetail then pcall(function() HUD.errorDetail:Show(false) end) end
            if HUD.emptyHint and #HUD.roster>0 then
                pcall(function() HUD.emptyHint:Show(false) end)
            end
        end
    end
end

local function onCombatUnitChanged(event,onlyVital)
    local id=event and (event.objectId or event.unitId or event.id)
    if not id or inPreviewMode() then return end
    local overview=HUD.overviewById and HUD.overviewById[id]
    queueCombatRefresh(id,onlyVital,HUD.byId[id]~=nil,overview)
end

function HUD.highlightSelectedUnit()
    if settings.screenEnabled then HUD.screenDirty=true end
    if inPreviewMode() then return end
    local selected=safeCall(avatar.GetTarget)
    local function highlight(row,id,outline)
        local on=id~=nil and id==selected
        if row.selected~=on then
            row.selected=on
            if outline then HUD.widgetCache(outline).on=on end
            for _,edge in pairs(outline or {}) do cosmeticShow(edge,on) end
        end
    end
    for id,row in pairs(HUD.overviewById or {}) do highlight(row,id,row.targetOutline) end
    if settings.showGroup then
        for index,m in ipairs(HUD.roster) do
            local row=HUD.rows[index]
            if row and row.currentlyVisible then highlight(row,m.id,row.selectedOutline) end
        end
    end
end

local function onHealthChanged(event)
    onCombatUnitChanged(event,true)
end

local function onBuffChanged(event,resetTimer)
    local id=event and (event.objectId or event.unitId or event.id)
    if id then
        HUD.buffSnapshots[id]=nil
        if event.buffId and resetTimer then
            if HUD.buffTimerCache[id] then HUD.buffTimerCache[id][event.buffId]=nil end
            -- Removal and a new cast with the same ID can fall in one 100 ms batch.
            if HUD.screenSeen[id] and HUD.screenSeen[id][event.buffId] then
                HUD.screenSeen[id][event.buffId]=nil
                for _,cd in pairs(HUD.screenCooldowns) do
                    if cd.owner==id and cd.buffId==event.buffId then cd.present=false end
                end
            end
        end
        if settings.screenEnabled and HUD.screenUnits and HUD.screenUnits[id] then HUD.screenDirty=true end
    end
    onCombatUnitChanged(event,false)
end
common.RegisterEventHandler(function() if settings and settings.screenResetMap then HUD.screenCooldowns={} end end,"EVENT_AVATAR_MAP_CHANGED")
local initialized=false
local function init()
    if initialized then return end
    initialized=true
    initializeClassTextures()
    HUD.loadCatalogBookIcons()
    initializeMarkTextures()
    common.RegisterReactionHandler(safeUI(function(p)
        local w=HUD.buildWidgets
        local n=tonumber((p.sender or ""):match("^hud_BuildTile(%d+)$"))
        if n and HUD.page=="Builds" and HUD.buildExpanded and w.detail then
            setTxt(w.detail,p.active and w.tips[n] or "Наведите на ячейку, чтобы увидеть название и ранг.")
        end
    end,"build_hover"),"TM_SkillHover")
    common.RegisterReactionHandler(safeUI(onButton,"click"),"button_click")
    common.RegisterReactionHandler(safeUI(onEnter,"edit"),"TM_EdtEnter")
    common.RegisterReactionHandler(safeUI(function(p)
        if HUD.settingsModuleDisabled() then return end
        local name=p and p.sender
        if type(name)~="string" or name=="" then name=p and p.widget and p.widget:GetName() or "" end
        local field=name:match("^hud_SBRGB(%a+)$")
        if field and HUD.page=="ScreenBuffs" and not HUD.loadingRGB then
            local w=HUD.screenControls
            w[field]:SetText(ws(tostring(math.floor(w.rgb[field]:GetPos()*2.55+.5))))
            return
        end
        local index=tonumber(name:match("^hud_CooldownPriority(%d+)$"))
        local item=index and HUD.widgets.cooldownSliderItems and HUD.widgets.cooldownSliderItems[index]
        if HUD.page~="Cooldowns" or not item then return end
        local priority=HUD.widgets.cooldownSliders[index]:GetPos()
        local priorities=settings.cooldownPriority[item.key] or {}
        if priority==(priorities[item.name] or 0) then return end
        priorities[item.name]=priority
        settings.cooldownPriority[item.key]=priorities
        saveCfg()
        setTxt(HUD.widgets.cooldownPriorityValues[index],tostring(priority))
        drawRoster()
        renderEnemyRoster()
    end,"cooldown_priority"),"APH_CD_PRIORITY_CHANGED")
    common.RegisterReactionHandler(safeUI(function(p)
        if HUD.settingsModuleDisabled() then return end
        local name=p and p.sender
        if type(name)~="string" or name=="" then name=p and p.widget and p.widget:GetName() or "" end
        if name=="hud_AcceptEditorInput" and HUD.acceptEditing then
            HUD.renderAcceptEntries()
        elseif name=="hud_AssignmentInput" and HUD.assignmentPicker then
            onButton({sender="hud_AssignmentSearch"})
        elseif name=="hud_EncySearchInput" and HUD.page=="Encyclopedia" and HUD.widgets.encyclopedia then
            onButton({sender="hud_EncySearch"})
        end
    end,"search"),"TM_EdtChanged")
    common.RegisterReactionHandler(safeUI(function(p)
        local name=p and p.sender
        if name=="hud_EncyAddInput" and HUD.encyclopediaAddOpen then
            onButton({sender="hud_EncyCancel"})
        end
    end,"edit_escape"),"TM_EdtEsc")
    for _,event in ipairs({"EVENT_SPELLBOOK_CHANGED","EVENT_SPELLBOOK_ELEMENT_ADDED","EVENT_SPELLBOOK_ELEMENT_CHANGED","EVENT_ABILITIES_ELEMENT_ADDED"}) do
        common.RegisterEventHandler(safeUI(HUD.refreshBookIcons,"catalog_icons"),event)
    end
    local addonSysName=safeCall(function() return common.GetAddonSysName() end)
    if addonSysName then
        common.RegisterEventHandler(safeUI(function(p)
            if p.state==ADDON_STATE_UNLOADING then HUD.syncNativeRaid(true) end
        end,"native_raid_unload"),"EVENT_ADDON_LOAD_STATE_CHANGED",{name=addonSysName})
    end
    common.RegisterEventHandler(safeUI(function(event)
        local job=HUD.statRestore
        if job and job.pending[event.itemId] then
            job.pending[event.itemId]=nil
            HUD.advanceStatRestore()
        end
    end,"stat_restore"),"EVENT_GAME_ITEM_CHANGED")
    HUD.refreshItemOverlays=safeUI(HUD.updateItemOverlays,"item_overlay")
    common.RegisterEventHandler(safeUI(function(event)
        local window=event and event.widget
        if settings.itemOverlayEnabled and window and HUD.itemOverlayWindows
            and window:IsValid() and HUD.itemOverlayWindows[window:GetInstanceId()] then
            HUD.itemsDirty=true
            HUD.updateItemOverlays()
        end
    end,"item_overlay"),"EVENT_WIDGET_SHOW_CHANGED")
    local refreshInspectedItems=safeUI(function()
        if not settings.itemOverlayEnabled then return end
        HUD.itemsDirty=true
        if not HUD.fastTimerRunning then HUD.updateItemOverlays() end
    end,"item_overlay")
    for _,event in ipairs({"EVENT_INSPECT_STARTED","EVENT_INSPECT_FINISHED","EVENT_UNIT_EQUIPMENT_CHANGED",
        "EVENT_EQUIPMENT_ACTIVE_PRESET_CHANGED","EVENT_DEPOSITE_BOX_CHANGED","EVENT_AUCTION_SEARCH_RESULT",
        "EVENT_AUCTION_UPDATE_RESULT","EVENT_ITEMS_EXCHANGE_OFFER_ITEMS_CHANGED",
        "EVENT_INVENTORY_CHANGED","EVENT_INVENTORY_OVERFLOW_CHANGED","EVENT_CONTAINER_CHANGED"}) do
        common.RegisterEventHandler(refreshInspectedItems,event)
    end
    if settings.itemOverlayEnabled then HUD.refreshItemOverlays() end
    common.RegisterEventHandler(safeUI(tick,"timer"),"EVENT_SECOND_TIMER")
    common.RegisterEventHandler(safeUI(onFlashTimerStep,"flash_timer"),"EVENT_EFFECT_SEQUENCE_STEP")
    common.RegisterEventHandler(safeUI(onHealthChanged,"health"),"EVENT_OBJECT_HEALTH_CHANGED")
    for _,eventName in ipairs({"EVENT_OBJECT_BUFF_ADDED","EVENT_OBJECT_BUFF_REMOVED",
        "EVENT_OBJECT_BUFF_CHANGED"}) do
        local resetTimer=eventName~="EVENT_OBJECT_BUFF_CHANGED"
        common.RegisterEventHandler(safeUI(function(e) onBuffChanged(e,resetTimer) end,"effect"),eventName)
        local removed=eventName=="EVENT_OBJECT_BUFF_REMOVED"
        common.RegisterEventHandler(safeUI(function(e) HUD.noticeEvent(e,removed) end,"notice"),eventName)
    end
    for _,e in ipairs({ "EVENT_GROUP_APPEARED", "EVENT_GROUP_DISAPPEARED",
        "EVENT_GROUP_MEMBER_ADDED", "EVENT_GROUP_MEMBER_REMOVED", "EVENT_GROUP_MEMBER_CHANGED",
        "EVENT_RAID_APPEARED", "EVENT_RAID_DISAPPEARED", "EVENT_RAID_CHANGED",
        "EVENT_RAID_MEMBER_ADDED", "EVENT_RAID_MEMBER_REMOVED", "EVENT_RAID_MEMBER_CHANGED" }) do
        common.RegisterEventHandler(safeUI(drawRoster,"roster"),e)
    end
    common.RegisterEventHandler(safeUI(function()
        HUD.noticeQueue={};HUD.noticeSeen={}
        HUD.buffSnapshots={};HUD.buffVisited={};HUD.buffOrder={};HUD.buffTimerCache={}
        HUD.diminishingTrack={};HUD.screenSeen={}
        HUD.worldList,HUD.inWorldBatch=nil,false
        HUD.worldDirty=true
        HUD.itemsDirty=settings.itemOverlayEnabled
        HUD.spellWatch=nil
        HUD.drawNotices()
        HUD.syncNoticeUnits()
    end,"notice_map"),"EVENT_AVATAR_MAP_CHANGED")
    HUD.syncNoticeUnits()
    -- This event may fire every frame. Snapshot the unit list once per batch.
    local rosterRefresh=safeUI(drawRoster,"roster")
    local targetsRefresh=safeUI(renderEnemyRoster,"enemy_roster")
    local markRefresh=safeUI(refreshTargetMark,"mark_unit_list")
    local noticeRefresh=safeUI(HUD.syncNoticeUnits,"notice_units")
    local combatRefresh=safeUI(HUD.syncCooldownCombatEvents,"cooldown_combat_subscriptions")
    local screensRefresh=safeUI(HUD.drawScreenBuffs,"screen_buffs")
    HUD.refreshWorld=function()
        HUD.worldDirty=false
        HUD.worldList,HUD.inWorldBatch=nil,true
        if not inPreviewMode() then
            rosterRefresh()
            if settings.showEnemyRoster then targetsRefresh() end
        end
        if settings.showTargetMark then markRefresh() end
        if settings.noticeEnabled or HUD.soundWorld then noticeRefresh() end
        combatRefresh()
        if settings.screenEnabled and next(settings.screenBuffRules) then screensRefresh() end
        HUD.worldList,HUD.inWorldBatch=nil,false
    end
    common.RegisterEventHandler(safeUI(function(e)
        if e and e.despawned then
            for _,id in pairs(e.despawned) do
                HUD.buffSnapshots[id],HUD.buffVisited[id],HUD.buffOrder[id],HUD.buffTimerCache[id]=nil,nil,nil,nil
                HUD.screenSeen[id]=nil
                HUD.diminishingTrack[id]=nil
                dirtyParty[id],HUD.dirtyOverview[id]=nil,nil
            end
        end
        if HUD.fastTimerRunning then HUD.worldDirty=true else HUD.refreshWorld() end
    end,"units"),"EVENT_UNITS_CHANGED")
    common.RegisterEventHandler(safeUI(HUD.checkPetTarget,"pet_target"),"EVENT_AVATAR_TARGET_CHANGED")
    HUD.checkPetTarget()
    common.RegisterEventHandler(safeUI(onTargetMarkChanged,"world_mark"),"EVENT_AVATAR_TARGET_CHANGED")
    common.RegisterEventHandler(safeUI(HUD.highlightSelectedUnit,"target_highlight"),"EVENT_AVATAR_TARGET_CHANGED")
    common.RegisterEventHandler(safeUI(onTargetMarkAttachFailed,"mark_attach"),"EVENT_CANNOT_ATTACH_WIDGET_3D")
    -- The selected player may enter the loaded 3D scene after target selection.
    common.RegisterEventHandler(safeUI(function(event)
        local cmd=clean(event and event.text):lower()
        if cmd~="/marks" and cmd~="\\marks" then return end
        if not settings.manualMarksEnabled then
            settings.manualMarksEnabled=true
            settings.manualMarkPanelVisible=true
        else
            settings.manualMarkPanelVisible=not settings.manualMarkPanelVisible
        end
        HUD.updateManualMarks()
        saveCfg()
        renderSettings()
    end,"manual_marks_command"),"EVENT_UNKNOWN_SLASH_COMMAND")
    common.RegisterEventHandler(safeUI(function(e)
        if settings.autoAcceptEnabled and HUD.sectionEnabled("Queue") and (settings.autoAcceptTypes.Roles or settings.autoAcceptTypes.Match or settings.autoAcceptTypes.RaidRegistration) then HUD.answerQueue(e) end
    end,"accept_question"),"EVENT_QUESTION_ADDED")
    common.RegisterEventHandler(safeUI(function(event)
        if settings.autoAcceptEnabled and HUD.sectionEnabled("Queue") and settings.autoAcceptTypes.RaidRegistration then
            HUD.answerRaidVote(event)
        end
    end,"accept_raid_vote"),"EVENT_LFG_VOTE")
    common.RegisterEventHandler(safeUI(function(event)
        local sent=HUD.raidRegistrationSent
        if not sent or HUD.tick-sent>10 then return end
        HUD.raidRegistrationSent=nil
        if event and (event.cause=="ENUM_LfgActionFail_InvalidRole"
            or event.cause~=nil and event.cause==rawget(_G,"ENUM_LfgActionFail_InvalidRole")) then
            HUD.raidRegistrationStatus("Игра отклонила выбранную роль для этого персонажа.")
        else
            HUD.raidRegistrationStatus("Регистрация отклонена игрой. Код: "..str(event and event.cause))
        end
    end,"accept_raid_fail"),"EVENT_LFG_ACTION_FAIL")
    common.RegisterEventHandler(safeUI(function()
        local sent=HUD.raidRegistrationSent
        if sent and HUD.tick-sent<=10 then
            HUD.raidRegistrationSent=nil
            HUD.raidRegistrationStatus("Регистрация подтверждена игрой.")
        end
    end,"accept_raid_join"),"EVENT_LFG_JOIN")
    for _,option in ipairs(HUD.acceptOptions) do
        local rule=option
        if rule.event then
            common.RegisterEventHandler(safeUI(function(e)
                if settings.autoAcceptEnabled and settings.autoAcceptTypes[rule.key] and (not rule.section or HUD.sectionEnabled(rule.section)) then rule.run(e) end
            end,"auto_accept"),rule.event)
        end
    end
    common.RegisterEventHandler(safeUI(function(e)
        local rules=settings.autoAcceptTypes
        if settings.autoAcceptEnabled then HUD.runAcceptCommand(e) end
    end,"auto_accept_chat"),"EVENT_CHAT_MESSAGE")
    common.RegisterEventHandler(safeUI(function()
        if settings.autoAcceptEnabled and settings.autoAcceptTypes.Purgatory and
            avatar.IsInRespawn() and avatar.GetSparkCost()==0 then avatar.CallSpark() end
    end,"auto_accept_respawn"),"EVENT_RESPAWN_STARTED")
    common.RegisterEventHandler(safeUI(function()
        if settings.autoAcceptEnabled and settings.autoAcceptTypes.MatchEnd and HUD.sectionEnabled("Queue") and matchMaking.ListenEventProgress then
            matchMaking.ListenEventProgress(true)
            HUD.leaveFinishedMatch()
        end
    end,"auto_accept_match"),"EVENT_MATCH_MAKING_EVENT_PROGRESS_ADDED")
    for event,kind in pairs({EVENT_ACTION_PROGRESS_START=1,EVENT_MOB_ACTION_PROGRESS_START=1,
        EVENT_SPELLBOOK_ELEMENT_EFFECT=2,EVENT_OBJECT_BUFF_ADDED=3}) do
        local trigger=kind
        local ownCast=event=="EVENT_ACTION_PROGRESS_START"
        common.RegisterEventHandler(safeUI(function(e) HUD.soundEvent(e,trigger,ownCast) end,"sound"),event)
    end
    common.RegisterEventHandler(safeUI(buffCast,"buff"),"EVENT_OBJECT_BUFF_ADDED")
    common.RegisterEventHandler(safeUI(damageCast,"damage"),"EVENT_UNIT_DAMAGE_RECEIVED")
    HUD.modernCombatEvents=safeCall(function() return type(common.GetIntIdFromResource)=="function" end)
    common.RegisterEventHandler(safeUI(healCast,"heal"),HUD.modernCombatEvents and "EVENT_UNIT_HEAL_RECEIVED" or "EVENT_HEALING_RECEIVED")
    if HUD.modernCombatEvents then
        local refresh=safeUI(HUD.syncCooldownCombatEvents,"cooldown_combat_subscriptions")
        refresh()
    end
    local okPanels,errPanels=pcall(createUI)
    local okSettings,errSettings=pcall(createSettingsUI)
    if not okPanels then HUD.mainInitError=tostring(errPanels) end
    HUD.settingsReady=okSettings
    if not okSettings then
        HUD.settingsInitError=tostring(errSettings)
        if HUD.settingsFrame then HUD.settingsFrame:Show(false) end
    end
    -- A partial failure must not hide the original initialization error behind
    -- the follow-up click on an otherwise visible settings button.
    if not okPanels then reportError("init/panels",errPanels) end
    if not okSettings then reportError("init/settings",errSettings) end
    if okSettings and HUD.settingsFrame then
        local okRefresh,errRefresh=pcall(refreshDragPermission)
        if not okRefresh then reportError("init/drag",errRefresh) end
        local okRender,errRender=pcall(renderSettings)
        if not okRender then
            HUD.settingsReady=false
            HUD.settingsInitError=tostring(errRender)
            reportError("init/menu",errRender)
        end
    end
    if HUD.groupFrame then
        local okRoster,errRoster=pcall(drawRoster)
        if not okRoster then reportError("init/roster",errRoster) end
    end
    if okPanels then
        startFlashTimer()
        pcall(refreshTargetMark)
        pcall(renderEnemyRoster)
    end
    -- Prefer the root cause over secondary failures in dependent UI code.
    if HUD.mainInitError then
        reportError("init/panels",HUD.mainInitError)
    elseif HUD.settingsInitError then
        reportError("init/settings",HUD.settingsInitError)
    end
end
HUD.assignmentKeySet={}
for _,key in ipairs(assignmentKeys) do HUD.assignmentKeySet[key]=true end
HUD.savedAssignmentState=HUD.assignmentSnapshot(settings)
init()
if HUD.assignmentMigrationNeeded then
    local ok,err=pcall(saveCfg)
    if not ok then reportError("assignments/migration",err) end
end
end

-- At login the script can be loaded before the character's config is available.
-- A hot reload in the world can use the active config immediately.
local avatarReady,exists=pcall(avatar.IsExist)
if avatarReady and exists then
    loadCharacterSettingsAndUI()
else
    local function onAvatarReady()
        common.UnRegisterEventHandler(onAvatarReady,"EVENT_AVATAR_CREATED")
        loadCharacterSettingsAndUI()
    end
    common.RegisterEventHandler(onAvatarReady,"EVENT_AVATAR_CREATED")
end
