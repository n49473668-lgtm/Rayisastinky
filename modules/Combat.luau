-- Standalone combat modules for repvape
-- Killaura + Reach
-- Uses only standard services; no bedwars internal hooks

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local LP = Players.LocalPlayer

-- ========== Killaura ==========
local KA = {
    Range = 18,
    Cooldown = 0.12,
    last = 0,
    conn = nil,
}

function KA.getRoot()
    local c = LP.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

function KA.nearest()
    local root = KA.getRoot()
    if not root then return nil end
    local best, bestD = nil, KA.Range
    for _, pl in Players:GetPlayers() do
        if pl ~= LP and pl.Character then
            local hum = pl.Character:FindFirstChildOfClass("Humanoid")
            local er = pl.Character:FindFirstChild("HumanoidRootPart")
            if hum and hum.Health > 0 and er then
                local d = (er.Position - root.Position).Magnitude
                if d < bestD then best, bestD = er, d end
            end
        end
    end
    return best
end

function KA.swing()
    local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
    if tool then pcall(function() tool:Activate() end) end
end

function KA.enable()
    if KA.conn then return end
    KA.conn = RunService.Heartbeat:Connect(function()
        local now = os.clock()
        if now - KA.last < KA.Cooldown then return end
        if KA.nearest() then
            KA.swing()
            KA.last = now
        end
    end)
end

function KA.disable()
    if KA.conn then KA.conn:Disconnect() KA.conn = nil end
end

-- ========== Reach ==========
local Reach = {
    Extra = 3,
    conn = nil,
}

function Reach.enable()
    if Reach.conn then return end
    Reach.conn = RunService.Heartbeat:Connect(function()
        local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
        if tool then
            local handle = tool:FindFirstChild("Handle")
            if handle and handle:IsA("BasePart") then
                -- expand the handle size slightly so the server accepts farther hits
                -- this is a common reach method; magnitude is still checked server-side
                pcall(function()
                    if not handle:GetAttribute("_origSize") then
                        handle:SetAttribute("_origSize", handle.Size)
                    end
                    local orig = handle:GetAttribute("_origSize")
                    if typeof(orig) == "Vector3" then
                        handle.Size = orig + Vector3.new(Reach.Extra, Reach.Extra, Reach.Extra)
                    end
                end)
            end
        end
    end)
end

function Reach.disable()
    if Reach.conn then Reach.conn:Disconnect() Reach.conn = nil end
    local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
    if tool then
        local handle = tool:FindFirstChild("Handle")
        if handle then
            local orig = handle:GetAttribute("_origSize")
            if typeof(orig) == "Vector3" then
                pcall(function() handle.Size = orig end)
            end
        end
    end
end

return {
    Killaura = {
        Name = "Killaura",
        Enable = function() KA.enable() end,
        Disable = function() KA.disable() end,
    },
    Reach = {
        Name = "Reach",
        Enable = function() Reach.enable() end,
        Disable = function() Reach.disable() end,
    },
}
