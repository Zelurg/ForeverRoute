local addonName, ns = ...

-- Окно маршрута: анализ персонажа, настройки, полный список шагов с прокруткой.
-- ЛКМ по шагу — сделать текущим, ПКМ — исключить квест из маршрута.

local RouteWindow = {}
ns.RouteWindow = RouteWindow

local L = ns.L
local W = ns.Widgets
local frame, analysisText, summaryText, rows = nil, nil, nil, {}
local offset = 0
local ROWS = 16
local ROW_H = 20
local availableCount

local function TotalSteps()
    return #ns.Route.Steps()
end

local function ClampOffset()
    local maxOffset = math.max(0, TotalSteps() - ROWS)
    offset = ns.Clamp(offset, 0, maxOffset)
end

function RouteWindow.UpdateAnalysis()
    if not frame then return end
    local ctx = ns.Player.Snapshot()
    analysisText:SetText(ns.Player.Describe(ctx, availableCount))
end

local function CountAvailableAsync()
    if not ns.Data.IsAvailable() then return end
    local ctx = ns.Player.Snapshot()
    ns.RunAsync("count", function()
        availableCount = ns.Planner.CountAvailable(ctx)
        RouteWindow.UpdateAnalysis()
    end)
end

function RouteWindow.Update()
    if not frame or not frame:IsShown() then return end
    local r = ns.Route.Get()
    local steps = ns.Route.Steps()
    ClampOffset()
    if r then
        summaryText:SetText(string.format(L.STEP_OF, r.current or #steps, #steps) .. "   " ..
            string.format(L.HORIZON, r.quests or 0) .. "   " ..
            string.format(L.EST_LEVEL, r.endLevel or 0) .. "   ~" .. string.format(L.YARDS, ns.Round(r.length or 0)))
    else
        summaryText:SetText(L.ROUTE_EMPTY)
    end
    for i = 1, ROWS do
        local row = rows[i]
        local idx = offset + i
        local s = steps[idx]
        if s then
            row.index = idx
            local color = s.done and "|cff666666" or ""
            local text = W.StepText(s, true)
            if s.done then text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end
            row.num:SetText(color .. idx .. ".")
            row.text:SetText(color .. text)
            row.lvl:SetText(color .. string.format("%.1f", s.lvl or 0))
            if r and r.current == idx then row.hl:Show() else row.hl:Hide() end
            row:Show()
        else
            row.index = nil
            row:Hide()
        end
    end
end

function RouteWindow.ScrollToCurrent()
    local r = ns.Route.Get()
    if r and r.current then
        offset = r.current - 3
        ClampOffset()
    end
    RouteWindow.Update()
end

local function ShowRowTooltip(row)
    local s = row.index and ns.Route.Steps()[row.index]
    if not s then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(s.name or "?", 1, 0.82, 0)
    GameTooltip:AddLine(W.StepVerb(s) .. (s.target and (": " .. s.target) or ""), 1, 1, 1, true)
    GameTooltip:AddLine(string.format("%s  %.1f, %.1f", ns.Geo.MapName(s.map), (s.x or 0) * 100, (s.y or 0) * 100), 0.7, 0.7, 0.7)
    GameTooltip:AddLine(string.format("ID %d   [%d]   " .. L.EST_LEVEL, s.q, s.qlvl or 0, s.lvl or 0), 0.7, 0.7, 0.7)
    if s.xp and s.xp > 0 then GameTooltip:AddLine("+" .. s.xp .. " XP", 0.5, 0.8, 1) end
    GameTooltip:AddLine("ЛКМ — сделать текущим, ПКМ — исключить квест", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

function RouteWindow.Create()
    if frame then return frame end
    frame = W.Panel("ForeverRouteWindow", UIParent, 600, 560)
    W.MakeMovable(frame, "windowPos", { "CENTER", UIParent, "CENTER", 0, 0 })
    frame:SetFrameStrata("DIALOG")
    frame:Hide()
    tinsert(UISpecialFrames, "ForeverRouteWindow")  -- закрытие по Esc

    local title = W.Text(frame, "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 12, -10)
    title:SetText("ForeverRoute " .. ns.version)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)

    -- Анализ персонажа
    local aTitle = W.Text(frame, "GameFontNormal")
    aTitle:SetPoint("TOPLEFT", 12, -36)
    aTitle:SetText(L.ANALYSIS)
    analysisText = W.Text(frame, "GameFontHighlightSmall")
    analysisText:SetPoint("TOPLEFT", aTitle, "BOTTOMLEFT", 0, -4)
    analysisText:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
    analysisText:SetJustifyV("TOP")
    analysisText:SetSpacing(2)

    -- Настройки (два ряда флажков)
    local opts = {
        { L.OPT_AUTO_ACCEPT, "autoAccept" },
        { L.OPT_AUTO_TURNIN, "autoTurnIn" },
        { L.OPT_ONLY_ROUTE, "onlyRoute" },
        { L.OPT_ARROW, "showArrow", function() ns.Arrow.UpdateVisibility() end },
        { L.OPT_WAYPOINT, "mapWaypoint" },
        { L.OPT_ELITE, "allowElite" },
    }
    for i, o in ipairs(opts) do
        local c = W.Check(frame, o[1], function() return ns.db[o[2]] end, function(v)
            ns.db[o[2]] = v
            if o[3] then o[3]() end
        end)
        local col, line = (i - 1) % 3, math.floor((i - 1) / 3)
        c:SetPoint("TOPLEFT", 10 + col * 195, -100 - line * 24)
    end

    -- Кнопки
    local bBuild = W.Button(frame, L.REBUILD, 110, 22, function() ns.Route.Build() end)
    bBuild:SetPoint("TOPLEFT", 12, -154)
    local bCur = W.Button(frame, L.CURRENT, 110, 22, function() RouteWindow.ScrollToCurrent() end)
    bCur:SetPoint("LEFT", bBuild, "RIGHT", 6, 0)
    local bSkip = W.Button(frame, L.SKIP, 100, 22, function() ns.Route.Skip() end)
    bSkip:SetPoint("LEFT", bCur, "RIGHT", 6, 0)
    local bEx = W.Button(frame, L.EXCLUDE, 130, 22, function() ns.Route.Exclude() end)
    bEx:SetPoint("LEFT", bSkip, "RIGHT", 6, 0)

    local stepsLabel = W.Text(frame, "GameFontHighlightSmall")
    stepsLabel:SetPoint("TOPRIGHT", -12, -160)
    local function StepsBtn(n, anchor)
        local b = W.Button(frame, tostring(n), 26, 20, function() ns.Tracker.SetSteps(n) end)
        b:SetPoint("RIGHT", anchor, "LEFT", -2, 0)
        return b
    end
    local s5 = W.Button(frame, "5", 26, 20, function() ns.Tracker.SetSteps(5) end)
    s5:SetPoint("TOPRIGHT", -12, -155)
    local s3 = StepsBtn(3, s5)
    local s1 = StepsBtn(1, s3)
    stepsLabel:ClearAllPoints()
    stepsLabel:SetPoint("RIGHT", s1, "LEFT", -4, 0)
    stepsLabel:SetText(L.STEPS_N:gsub("%%d", ""))

    summaryText = W.Text(frame, "GameFontNormalSmall")
    summaryText:SetPoint("TOPLEFT", 12, -184)

    -- Список шагов
    local list = CreateFrame("Frame", nil, frame)
    list:SetPoint("TOPLEFT", 8, -200)
    list:SetPoint("BOTTOMRIGHT", -8, 10)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        offset = offset - delta * 3
        RouteWindow.Update()
    end)

    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, list)
        row:SetHeight(ROW_H)
        row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
        row:SetPoint("TOPRIGHT", 0, -(i - 1) * ROW_H)
        row.hl = row:CreateTexture(nil, "BACKGROUND")
        row.hl:SetAllPoints()
        row.hl:SetColorTexture(0.2, 0.5, 1, 0.25)
        row.hl:Hide()
        local hover = row:CreateTexture(nil, "HIGHLIGHT")
        hover:SetAllPoints()
        hover:SetColorTexture(1, 1, 1, 0.08)
        row.num = W.Text(row, "GameFontHighlightSmall", "RIGHT")
        row.num:SetPoint("LEFT", 2, 0)
        row.num:SetWidth(30)
        row.text = W.Text(row, "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", row.num, "RIGHT", 6, 0)
        row.text:SetPoint("RIGHT", row, "RIGHT", -44, 0)
        row.text:SetWordWrap(false)
        row.lvl = W.Text(row, "GameFontHighlightSmall", "RIGHT")
        row.lvl:SetPoint("RIGHT", -4, 0)
        row.lvl:SetWidth(40)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnClick", function(self, button)
            if not self.index then return end
            if button == "RightButton" then
                ns.Route.Exclude(ns.Route.Steps()[self.index].q)
            else
                ns.Route.SetCursor(self.index)
            end
            RouteWindow.Update()
        end)
        row:SetScript("OnEnter", ShowRowTooltip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rows[i] = row
    end

    frame:SetScript("OnShow", function()
        RouteWindow.UpdateAnalysis()
        CountAvailableAsync()
        RouteWindow.ScrollToCurrent()
    end)
    return frame
end

function RouteWindow.Toggle()
    RouteWindow.Create()
    if frame:IsShown() then frame:Hide() else frame:Show() end
end

function RouteWindow.IsShown()
    return frame and frame:IsShown()
end
