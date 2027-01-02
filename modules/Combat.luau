-- RPBRC Combat v2
-- Killaura + Reach
-- Team check, wall check, priority, prediction, FOV, auto-tool

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LP = Players.LocalPlayer
local Camera = workspace.CurrentCamera

local function getRoot()
	local c = LP.Character
	return c and c:FindFirstChild("HumanoidRootPart")
end

local function getHum(char)
	return char and char:FindFirstChildOfClass("Humanoid")
end

local function isEnemy(pl)
	if pl == LP then return false end
	local team = LP.Team
	if team and pl.Team == team then return false end
	return true
end

local function wallClear(from, to, ignore)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore or { LP.Character }
	local result = workspace:Raycast(from, to - from, params)
	return result == nil or (result.Instance and result.Instance:IsDescendantOf(ignore and ignore[2] or nil))
end

-- ========== Killaura ==========
local KA = {
	Range = 22,
	Cooldown = 0.09,
	FOV = 180,
	Prediction = 0.12,
	Priority = "closest", -- closest | lowest | crosshair
	WallCheck = true,
	TeamCheck = true,
	AutoTool = true,
	last = 0,
	conn = nil,
	target = nil,
}

function KA.getAimPoint(er)
	local vel = er.AssemblyLinearVelocity or Vector3.zero
	return er.Position + vel * KA.Prediction
end

function KA.score(pl, root)
	local char = pl.Character
	local hum = getHum(char)
	local er = char and char:FindFirstChild("HumanoidRootPart")
	if not hum or hum.Health <= 0 or not er then return nil end
	if KA.TeamCheck and not isEnemy(pl) then return nil end

	local aim = KA.getAimPoint(er)
	local d = (aim - root.Position).Magnitude
	if d > KA.Range then return nil end

	if KA.WallCheck then
		local from = Camera.CFrame.Position
		if not wallClear(from, aim, { LP.Character, char }) then return nil end
	end

	local dir = (aim - Camera.CFrame.Position).Unit
	local look = Camera.CFrame.LookVector
	local angle = math.deg(math.acos(math.clamp(dir:Dot(look), -1, 1)))
	if angle > KA.FOV / 2 then return nil end

	local s
	if KA.Priority == "lowest" then
		s = hum.Health
	elseif KA.Priority == "crosshair" then
		s = angle
	else
		s = d
	end
	return s, er, d, angle
end

function KA.nearest()
	local root = getRoot()
	if not root then return nil end
	local best, bestS, bestEr = nil, math.huge, nil
	for _, pl in Players:GetPlayers() do
		local s, er = KA.score(pl, root)
		if s and s < bestS then
			best, bestS, bestEr = pl, s, er
		end
	end
	KA.target = best
	return bestEr
end

function KA.ensureTool()
	if not KA.AutoTool then return end
	local char = LP.Character
	if not char then return end
	local tool = char:FindFirstChildOfClass("Tool")
	if tool then return end
	local backpack = LP:FindFirstChildOfClass("Backpack")
	if not backpack then return end
	for _, t in backpack:GetChildren() do
		if t:IsA("Tool") then
			pcall(function() t.Parent = char end)
			break
		end
	end
end

function KA.swing()
	KA.ensureTool()
	local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
	if tool then
		pcall(function() tool:Activate() end)
	end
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
	if KA.conn then
		KA.conn:Disconnect()
		KA.conn = nil
	end
	KA.target = nil
end

-- ========== Reach ==========
local Reach = {
	Extra = 4,
	conn = nil,
	saved = {},
}

function Reach.apply(handle)
	if not handle or not handle:IsA("BasePart") then return end
	if not Reach.saved[handle] then
		Reach.saved[handle] = handle.Size
	end
	local orig = Reach.saved[handle]
	pcall(function()
		handle.Size = orig + Vector3.new(Reach.Extra, Reach.Extra, Reach.Extra)
		handle.CanCollide = false
	end)
end

function Reach.restore(handle)
	local orig = Reach.saved[handle]
	if orig then
		pcall(function()
			handle.Size = orig
		end)
		Reach.saved[handle] = nil
	end
end

function Reach.enable()
	if Reach.conn then return end
	Reach.conn = RunService.Heartbeat:Connect(function()
		local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
		if not tool then return end
		local handle = tool:FindFirstChild("Handle")
		Reach.apply(handle)
	end)
end

function Reach.disable()
	if Reach.conn then
		Reach.conn:Disconnect()
		Reach.conn = nil
	end
	for handle in Reach.saved do
		Reach.restore(handle)
	end
end

return {
	Killaura = {
		Name = "Killaura",
		Enable = function() KA.enable() end,
		Disable = function() KA.disable() end,
		SetRange = function(n) KA.Range = n end,
		SetCooldown = function(n) KA.Cooldown = n end,
		SetFOV = function(n) KA.FOV = n end,
		SetPriority = function(s) KA.Priority = s end,
	},
	Reach = {
		Name = "Reach",
		Enable = function() Reach.enable() end,
		Disable = function() Reach.disable() end,
		SetExtra = function(n) Reach.Extra = n end,
	},
}
