local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))
local Remotes = ReplicatedStorage:WaitForChild("Remotes")
local UpgradeAllRemote = Remotes:WaitForChild("UpgradeAll")
local UpgradeStationRemote = Remotes:WaitForChild("UpgradeStation")

local Luna = loadstring(game:HttpGet("https://raw.githubusercontent.com/Nebula-Softworks/Luna-Interface-Suite/master/source.lua", true))()

local running = true
STATE.onCleanup(function()
    running = false
    pcall(function()
        Luna:Destroy()
    end)
end)

-- Determine max machine level from Config.Mk
local maxMk = 1
for k, _ in pairs(Config.Mk) do
    if type(k) == "number" and k > maxMk then
        maxMk = k
    end
end

-- Build station list for filter dropdown
local stationNames = {"All Machines"}
local nameToId = {}
local sortedStations = {}
for id, item in pairs(Config.Items) do
    if item.station then
        table.insert(sortedStations, {id = id, name = item.name})
    end
end
table.sort(sortedStations, function(a, b)
    return a.name < b.name
end)
for _, st in ipairs(sortedStations) do
    table.insert(stationNames, st.name)
    nameToId[st.name] = st.id
end

local function formatMoney(amount)
    amount = math.floor(tonumber(amount) or 0)
    if amount >= 1e9 then
        return string.format("$%.2fB", amount / 1e9)
    elseif amount >= 1e6 then
        return string.format("$%.2fM", amount / 1e6)
    elseif amount >= 1e3 then
        return string.format("$%.1fK", amount / 1e3)
    end
    return "$" .. tostring(amount)
end

-- State
local autoEnabled = false
local upgradeMode = "Batch Cheapest (UpgradeAll)"
local selectedFilterName = "All Machines"
local targetMaxLevel = maxMk
local reserveCash = 0
local checkInterval = 0.5
local totalUpgradesDone = 0
local totalCashSpent = 0
local upgrading = false

local function scanMachines()
    local plotName = LocalPlayer:GetAttribute("Plot")
    local plot = plotName and workspace:FindFirstChild("Plots") and workspace.Plots:FindFirstChild(plotName)
    local itemsFolder = (shared.BankMirror and shared.BankMirror("Items")) or (plot and plot:FindFirstChild("Items"))
    local list = {}
    if not itemsFolder then
        return list
    end

    for _, inst in ipairs(itemsFolder:GetChildren()) do
        local id = inst:GetAttribute("ItemId")
        local item = id and Config.Items[id]
        if item and item.station then
            local mk = inst:GetAttribute("Mk") or 1
            local nextCost = (mk < maxMk and Config.Mk[mk + 1]) and Config.UpgradeCost(id, mk + 1) or nil
            table.insert(list, {
                inst = inst,
                id = id,
                name = item.name,
                mk = mk,
                uid = inst:GetAttribute("Uid") or 0,
                cost = nextCost,
            })
        end
    end
    return list
end

local function getEligibleMachines(machines)
    local filterId = nameToId[selectedFilterName]
    local eligible = {}
    for _, m in ipairs(machines) do
        if m.cost and m.mk < targetMaxLevel then
            if filterId == nil or m.id == filterId then
                table.insert(eligible, m)
            end
        end
    end
    return eligible
end

local function sortEligible(eligible, mode)
    table.sort(eligible, function(a, b)
        if mode == "Lowest Level First" and a.mk ~= b.mk then
            return a.mk < b.mk
        end
        if a.cost ~= b.cost then
            return a.cost < b.cost
        end
        return tostring(a.uid) < tostring(b.uid)
    end)
end

local function runUpgradePass(notifyOnResult)
    if upgrading then
        return 0, 0
    end
    upgrading = true

    local upgradedCount = 0
    local spent = 0
    local filterId = nameToId[selectedFilterName]
    local cash = LocalPlayer:GetAttribute("Cash") or 0
    local available = math.max(0, cash - reserveCash)
    local machines = scanMachines()
    local eligible = getEligibleMachines(machines)

    if #eligible == 0 then
        upgrading = false
        if notifyOnResult then
            Luna:Notification({
                Title = "Auto Upgrader",
                Content = "No upgradable machines match your current filter/target level.",
                Icon = "info",
                ImageSource = "Material",
            })
        end
        return 0, 0
    end

    -- Use server batch UpgradeAll only when no reserve cash & targetMaxLevel == maxMk
    if upgradeMode == "Batch Cheapest (UpgradeAll)" and reserveCash <= 0 and targetMaxLevel >= maxMk then
        sortEligible(eligible, "Cheapest")
        if eligible[1] and eligible[1].cost <= available then
            local ok, resOk, countOrErr, costTotal = pcall(UpgradeAllRemote.InvokeServer, UpgradeAllRemote, filterId)
            if ok and resOk and type(countOrErr) == "number" and countOrErr > 0 then
                upgradedCount = countOrErr
                spent = tonumber(costTotal) or 0
            end
        end
    else
        sortEligible(eligible, upgradeMode)
        for _, m in ipairs(eligible) do
            if not STATE.alive() or not running then
                break
            end
            cash = LocalPlayer:GetAttribute("Cash") or 0
            available = math.max(0, cash - reserveCash)
            if m.cost > available then
                if upgradeMode ~= "Lowest Level First" then
                    break
                end
            else
                local ok, resOk = pcall(UpgradeStationRemote.InvokeServer, UpgradeStationRemote, m.uid)
                if ok and resOk then
                    upgradedCount += 1
                    spent += m.cost
                    if upgradeMode == "Single Cheapest First" then
                        break
                    end
                end
            end
        end
    end

    totalUpgradesDone += upgradedCount
    totalCashSpent += spent
    upgrading = false

    if notifyOnResult and upgradedCount > 0 then
        Luna:Notification({
            Title = "Machines Upgraded",
            Content = string.format("Upgraded %d machine(s) for %s", upgradedCount, formatMoney(spent)),
            Icon = "upgrade",
            ImageSource = "Material",
        })
    end

    return upgradedCount, spent
end

-- Create Luna UI
local Window = Luna:CreateWindow({
    Name = "Build a Bank — Auto Upgrader",
    Subtitle = "Auto Machines Upgrade",
    LogoID = nil,
    LoadingEnabled = false,
    ConfigSettings = {
        RootFolder = nil,
        ConfigFolder = "BuildABankAutoUpgrade",
    },
    KeySystem = false,
})

local MainTab = Window:CreateTab({
    Name = "Auto Upgrade",
    Icon = "upgrade",
    ImageSource = "Material",
    ShowTitle = true,
})

local StatusLabel = MainTab:CreateLabel({
    Text = "Scanning plot machines...",
    Style = 2,
})

MainTab:CreateSection("Automation")

MainTab:CreateToggle({
    Name = "Auto Upgrade Machines",
    Description = "Automatically upgrades eligible machines when you have enough cash",
    CurrentValue = false,
    Callback = function(Value)
        autoEnabled = Value
        Luna:Notification({
            Title = "Auto Upgrader",
            Content = Value and "Auto Upgrade enabled" or "Auto Upgrade paused",
            Icon = Value and "play_arrow" or "pause",
            ImageSource = "Material",
        })
    end,
}, "AutoUpgradeToggle")

MainTab:CreateDropdown({
    Name = "Upgrade Mode",
    Description = "Choose how machines are prioritized and upgraded",
    Options = {
        "Batch Cheapest (UpgradeAll)",
        "Single Cheapest First",
        "Lowest Level First",
    },
    CurrentOption = {"Batch Cheapest (UpgradeAll)"},
    MultipleOptions = false,
    Callback = function(Option)
        if type(Option) == "table" then
            upgradeMode = Option[1] or "Batch Cheapest (UpgradeAll)"
        else
            upgradeMode = Option
        end
    end,
}, "UpgradeModeDropdown")

MainTab:CreateDropdown({
    Name = "Machine Filter",
    Description = "Upgrade all machine types or only a specific machine",
    Options = stationNames,
    CurrentOption = {"All Machines"},
    MultipleOptions = false,
    Callback = function(Option)
        if type(Option) == "table" then
            selectedFilterName = Option[1] or "All Machines"
        else
            selectedFilterName = Option
        end
    end,
}, "MachineFilterDropdown")

MainTab:CreateSlider({
    Name = "Max Target Level",
    Range = {2, maxMk},
    Increment = 1,
    CurrentValue = maxMk,
    Callback = function(Value)
        targetMaxLevel = Value
    end,
}, "MaxTargetLevelSlider")

MainTab:CreateInput({
    Name = "Reserve Cash ($)",
    Description = "Minimum cash to keep unspent (0 = spend all available)",
    CurrentValue = "0",
    PlaceholderText = "e.g. 5000",
    RemoveTextAfterFocusLost = false,
    Numeric = true,
    Enter = false,
    Callback = function(Text)
        reserveCash = math.max(0, tonumber(Text) or 0)
    end,
}, "ReserveCashInput")

MainTab:CreateSlider({
    Name = "Check Interval (s)",
    Range = {0.2, 5},
    Increment = 0.1,
    CurrentValue = 0.5,
    Callback = function(Value)
        checkInterval = Value
    end,
}, "CheckIntervalSlider")

MainTab:CreateSection("Quick Actions")

MainTab:CreateButton({
    Name = "Upgrade Affordable Now",
    Description = "Runs one upgrade pass immediately with current filter & settings",
    Callback = function()
        task.spawn(function()
            runUpgradePass(true)
        end)
    end,
})

local MachinesTab = Window:CreateTab({
    Name = "Machines",
    Icon = "view_in_ar",
    ImageSource = "Material",
    ShowTitle = true,
})

local BreakdownPara = MachinesTab:CreateParagraph({
    Title = "Plot Machine Summary",
    Text = "Loading...",
})

local function updateUI()
    local cash = LocalPlayer:GetAttribute("Cash") or 0
    local machines = scanMachines()
    local eligible = getEligibleMachines(machines)
    sortEligible(eligible, "Cheapest")

    local cheapestText = eligible[1] and formatMoney(eligible[1].cost) or "None"
    StatusLabel:Set(string.format(
        "Cash: %s | Machines: %d | Upgradable: %d | Cheapest: %s | Upgraded: %d (%s)",
        formatMoney(cash),
        #machines,
        #eligible,
        cheapestText,
        totalUpgradesDone,
        formatMoney(totalCashSpent)
    ))

    -- Group by machine type for the Machines tab
    local groups = {}
    local order = {}
    for _, m in ipairs(machines) do
        local g = groups[m.id]
        if not g then
            g = {name = m.name, count = 0, minMk = m.mk, maxMk = m.mk, cheapest = nil}
            groups[m.id] = g
            table.insert(order, m.id)
        end
        g.count += 1
        if m.mk < g.minMk then g.minMk = m.mk end
        if m.mk > g.maxMk then g.maxMk = m.mk end
        if m.cost and (g.cheapest == nil or m.cost < g.cheapest) then
            g.cheapest = m.cost
        end
    end
    table.sort(order, function(a, b)
        return groups[a].name < groups[b].name
    end)

    local lines = {}
    for _, id in ipairs(order) do
        local g = groups[id]
        local lvlStr = (g.minMk == g.maxMk) and ("Lvl " .. g.minMk) or ("Lvl " .. g.minMk .. "-" .. g.maxMk)
        local costStr = g.cheapest and ("Next: " .. formatMoney(g.cheapest)) or "MAX"
        table.insert(lines, string.format("%s x%d (%s) — %s", g.name, g.count, lvlStr, costStr))
    end

    BreakdownPara:Set({
        Title = string.format("Plot Machines (%d total)", #machines),
        Text = (#lines > 0) and table.concat(lines, "\n") or "No machines found on your plot.",
    })
end

MachinesTab:CreateButton({
    Name = "Refresh Machine List",
    Description = "Updates the machine breakdown above",
    Callback = function()
        updateUI()
    end,
})

task.spawn(function()
    while STATE.alive() and running do
        pcall(updateUI)
        if autoEnabled then
            pcall(runUpgradePass, false)
        end
        task.wait(checkInterval)
    end
end)
