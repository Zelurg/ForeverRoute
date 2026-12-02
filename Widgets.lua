local addonName, ns = ...

-- Общие элементы интерфейса: панели, кнопки, флажки, перетаскивание с сохранением позиции.

local W = {}
ns.Widgets = W

local BACKDROP = {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

function W.Panel(name, parent, width, height)
    local f = CreateFrame("Frame", name, parent or UIParent, "BackdropTemplate")
    f:SetSize(width, height)
    if f.SetBackdrop then
        f:SetBackdrop(BACKDROP)
        f:SetBackdropColor(0.05, 0.05, 0.08, 0.85)
        f:SetBackdropBorderColor(0.4, 0.4, 0.45, 1)
    end
    return f
end

--- Перетаскивание с сохранением позиции в ns.db[key]
function W.MakeMovable(f, key, defaultPoint)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetClampedToScreen(true)
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint(1)
        ns.db[key] = { point, relPoint, x, y }
    end)
    f:ClearAllPoints()
    local p = ns.db[key]
    if p then
        f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        f:SetPoint(unpack(defaultPoint))
    end
end

function W.Button(parent, text, width, height, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width or 90, height or 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

function W.Check(parent, label, getter, setter)
    local c = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    c:SetSize(24, 24)
    local fs = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", c, "RIGHT", 2, 0)
    fs:SetText(label)
    c.label = fs
    c:SetScript("OnShow", function(self) self:SetChecked(getter()) end)
    c:SetScript("OnClick", function(self) setter(self:GetChecked() and true or false) end)
    c:SetChecked(getter())
    return c
end

function W.Text(parent, template, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
    fs:SetJustifyH(justify or "LEFT")
    return fs
end

-- ---------------------------------------------------------------------------
-- Подписи шагов
-- ---------------------------------------------------------------------------
local MARK = {
    A = "|cffffd100[!]|r",
    D = "|cffff8040[*]|r",
    T = "|cff40ff40[?]|r",
}

function W.StepMark(step)
    return MARK[step.t] or "[ ]"
end

function W.StepVerb(step)
    local L = ns.L
    if step.t == "A" then return L.STEP_ACCEPT
    elseif step.t == "T" then return L.STEP_TURNIN end
    return L.STEP_DO
end

--- Текст шага: «[!] Взять: Квест — NPC»
function W.StepText(step, withQuestLevel)
    local name = step.name or ("#" .. tostring(step.q))
    if withQuestLevel and step.qlvl then name = string.format("[%d] %s", step.qlvl, name) end
    local target = step.target and (" |cffaaaaaa— " .. step.target .. "|r") or ""
    if step.t == "D" then
        return string.format("%s %s |cffaaaaaa(%s)|r", W.StepMark(step), step.target or ns.L.STEP_DO, name)
    end
    return string.format("%s %s: %s%s", W.StepMark(step), W.StepVerb(step), name, target)
end

--- Расстояние от персонажа до шага (ярды) или nil
function W.StepDistance(step, pos)
    pos = pos or ns.Geo.PlayerPosition()
    if not pos or not step or not step.inst or pos.inst ~= step.inst then return nil end
    -- мировые координаты пересчитываем из координат карты (точнее после патчей)
    local inst, wx, wy = ns.Geo.MapToWorld(step.map, step.x, step.y)
    if not inst then inst, wx, wy = step.inst, step.wx, step.wy end
    local dx, dy = pos.wx - wx, pos.wy - wy
    return math.sqrt(dx * dx + dy * dy), { inst = inst, wx = wx, wy = wy }
end
