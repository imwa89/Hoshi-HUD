-- AllodsPartyHUD encyclopedia data layer (v2.0.3).
-- Only plain Lua values are persisted; game texture userdata stays in RAM.
APH_Encyclopedia = (function()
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
