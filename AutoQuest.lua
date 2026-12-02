local addonName, ns = ...

-- Автоматическое взятие и сдача квестов.
-- - Shift (по умолчанию) временно отключает автоматику.
-- - Награда выбирается автоматически, только если вариантов не больше одного.
-- - Квесты, предложенные другими игроками, берутся только если они есть в маршруте.
-- - Режим «Только квесты маршрута» ограничивает автовзятие квестами маршрута.

local AutoQuest = {}
ns.AutoQuest = AutoQuest

local L = ns.L
local active = true          -- сбрасывается, если игрок вмешался (удерживал Shift и т.п.)
local warnedChoice = {}

local function ModifierHeld()
    return IsShiftKeyDown and IsShiftKeyDown()
end

local function GuidKind(unit)
    local guid = UnitGUID(unit)
    if guid == nil then return nil end
    if ns.IsSecret(guid) then return "secret" end
    return (strsplit("-", guid))
end

local function ShouldRun(unit)
    if not active then return false end
    if ModifierHeld() then
        active = false
        return false
    end
    -- если GUID собеседника секретный — ничего не делаем автоматически
    if unit and GuidKind(unit) == "secret" then return false end
    return true
end

local function IsTrivialLevel(qlevel)
    if not qlevel or qlevel <= 0 then return false end
    return qlevel <= ns.Planner.GrayLevel(UnitLevel("player") or 1)
end

--- Можно ли автоматически брать квест
local function AllowAccept(qid, isTrivial)
    if not ns.db.autoAccept then return false end
    if not qid or qid == 0 then return not ns.db.onlyRoute and not isTrivial end
    if ns.char.excluded[qid] then return false end
    if ns.Route.HasQuest(qid) then return true end
    if ns.db.onlyRoute then return false end
    if isTrivial then return false end
    local q = ns.Data.IsAvailable() and ns.Data.Quest(qid)
    if q and (ns.Planner.IsJunk(q, UnitLevel("player")) or IsTrivialLevel(q.questLevel)) then return false end
    return true
end

local function AllowTurnIn()
    return ns.db.autoTurnIn
end

-- ---------------------------------------------------------------------------
-- Диалоги NPC (современный gossip)
-- ---------------------------------------------------------------------------
local function OnGossipShow()
    if not ShouldRun("npc") or not C_GossipInfo then return end

    if AllowTurnIn() and C_GossipInfo.GetActiveQuests then
        for _, info in ipairs(C_GossipInfo.GetActiveQuests() or {}) do
            if info.isComplete and info.questID then
                C_GossipInfo.SelectActiveQuest(info.questID)
                return
            end
        end
    end

    if C_GossipInfo.GetAvailableQuests then
        for _, info in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
            if info.questID and AllowAccept(info.questID, info.isTrivial) and not info.repeatable then
                C_GossipInfo.SelectAvailableQuest(info.questID)
                return
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Классическое окно приветствия квестодателя (несколько квестов)
-- ---------------------------------------------------------------------------
local function OnQuestGreeting()
    if not ShouldRun("npc") then return end

    if AllowTurnIn() then
        for i = 1, (GetNumActiveQuests() or 0) do
            local _, isComplete = GetActiveTitle(i)
            if isComplete then
                SelectActiveQuest(i)
                return
            end
        end
    end

    for i = 1, (GetNumAvailableQuests() or 0) do
        local isTrivial, _, isRepeatable, _, questID
        if GetAvailableQuestInfo then
            isTrivial, _, isRepeatable, _, questID = GetAvailableQuestInfo(i)
        end
        if not isRepeatable and AllowAccept(questID, isTrivial) then
            SelectAvailableQuest(i)
            return
        end
    end
end

-- ---------------------------------------------------------------------------
-- Детали квеста — взять
-- ---------------------------------------------------------------------------
local function OnQuestDetail()
    if not ShouldRun("questnpc") then return end
    local qid = GetQuestID and GetQuestID() or 0
    local kind = GuidKind("questnpc")

    -- квест, предложенный игроком: берём только если он в маршруте
    if kind == "Player" and not (ns.db.autoAccept and ns.Route.HasQuest(qid)) then return end
    if not AllowAccept(qid, false) then return end

    -- сопровождения не автоматизируем
    if C_QuestLog.GetQuestTagInfo then
        local tag = C_QuestLog.GetQuestTagInfo(qid)
        if tag and Enum and Enum.QuestTag and tag.tagID == Enum.QuestTag.Escort then return end
    end

    if QuestGetAutoAccept and QuestGetAutoAccept() then
        if AcknowledgeAutoAcceptQuest then AcknowledgeAutoAcceptQuest() end
        return
    end
    AcceptQuest()
end

-- ---------------------------------------------------------------------------
-- Сдача
-- ---------------------------------------------------------------------------
local function OnQuestProgress()
    if not AllowTurnIn() or not ShouldRun("questnpc") then return end
    if IsQuestCompletable and IsQuestCompletable() then
        CompleteQuest()
    end
end

local function OnQuestComplete()
    if not AllowTurnIn() or not ShouldRun("questnpc") then return end
    local qid = GetQuestID and GetQuestID() or 0
    local choices = GetNumQuestChoices() or 0
    if choices > 1 then
        if not warnedChoice[qid] then
            warnedChoice[qid] = true
            ns.Print(L.REWARD_CHOICE)
        end
        return
    end
    -- один вариант награды — выбираем его, без вариантов — индекс 0 (как в интерфейсе Blizzard)
    GetQuestReward(choices == 1 and 1 or 0)
end

-- ---------------------------------------------------------------------------
-- Сброс флага, когда все окна закрыты
-- ---------------------------------------------------------------------------
local function AllWindowsClosed()
    local frames = { GossipFrame, QuestFrame }
    for _, f in ipairs(frames) do
        if f and f.IsVisible and f:IsVisible() then return false end
    end
    return true
end

local function OnDialogClosed()
    C_Timer.After(0.5, function()
        if AllWindowsClosed() then active = true end
    end)
end

function AutoQuest.RegisterEvents()
    ns.On("GOSSIP_SHOW", OnGossipShow)
    ns.On("QUEST_GREETING", OnQuestGreeting)
    ns.On("QUEST_DETAIL", OnQuestDetail)
    ns.On("QUEST_PROGRESS", OnQuestProgress)
    ns.On("QUEST_COMPLETE", OnQuestComplete)
    ns.On("GOSSIP_CLOSED", OnDialogClosed)
    ns.On("QUEST_FINISHED", OnDialogClosed)

    ns.On("QUEST_TURNED_IN", function(_, qid)
        if ns.Route.HasQuest(qid) then ns.Print(L.TURNED_IN, ns.Data.QuestName(qid)) end
    end)
    ns.On("QUEST_ACCEPTED", function(_, a, b)
        -- в Mainline: QUEST_ACCEPTED(questID); в старых клиентах (logIndex, questID)
        local qid = b or a
        if qid and ns.Route.HasQuest(qid) then ns.Print(L.ACCEPTED, ns.Data.QuestName(qid)) end
    end)
end
