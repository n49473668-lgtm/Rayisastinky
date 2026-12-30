local Directory: string = shared.rpbrcdev and "rpbrcdev" or "RPBRC"
local Queue: ((string) -> ())? = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)

if game.GameId ~= 2619619496 then
	warn("[RPBRC] only BedWars is supported")
	return
end

if shared.vape then
	pcall(function()
		shared.vape:Uninject()
	end)
	shared.vape = nil
end

if Queue and not shared.RPBRCTeleportQueued then
	shared.RPBRCTeleportQueued = true
	local Script: string = `if shared.RPBRCQueueRan then return end\nshared.RPBRCQueueRan = true\nloadstring(readfile("{Directory}/init.lua"), "init")()`
	if shared.rpbrcdev then Script = `shared.rpbrcdev = true\n{Script}` end
	pcall(Queue, Script)
end

local function notify(msg)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = "RPBRC",
			Text = msg,
			Duration = 4,
		})
	end)
end

-- logo splash
local function showLogo()
	pcall(function()
		local logoPath = `{Directory}/ui/assets/rpbrc_logo.png`
		if not isfile(logoPath) then return end
		local asset = (getcustomasset or getsynasset)(logoPath)
		local gui = Instance.new("ScreenGui")
		gui.Name = "RPBRC_Splash"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		gui.DisplayOrder = 999
		gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
		local frame = Instance.new("Frame")
		frame.Size = UDim2.fromOffset(120, 120)
		frame.Position = UDim2.new(0.5, -60, 0.5, -60)
		frame.BackgroundTransparency = 1
		frame.Parent = gui
		local img = Instance.new("ImageLabel")
		img.Size = UDim2.fromScale(1, 1)
		img.BackgroundTransparency = 1
		img.Image = asset
		img.ScaleType = Enum.ScaleType.Fit
		img.Parent = frame
		task.delay(2.5, function()
			pcall(function() gui:Destroy() end)
		end)
	end)
end

notify("Loading...")
showLogo()

local okMain, errMain = pcall(function()
	loadstring(readfile(`{Directory}/games/bedwars.luau`), "bedwars")()
end)
if not okMain then
	warn("[RPBRC] main: " .. tostring(errMain))
end

local okPrem, premium = pcall(function()
	return loadstring(readfile(`{Directory}/games/bedwars-premium.luau`), "premium")
end)
if okPrem and premium then
	task.spawn(premium, {premium = true})
end

local function tryLoad(path, name)
	local ok, chunk = pcall(function()
		return loadstring(readfile(path), name)
	end)
	if ok and chunk then
		local ok2, err = pcall(chunk)
		if not ok2 then warn("[RPBRC] " .. name .. ": " .. tostring(err)) end
	end
end

tryLoad(`{Directory}/modules/Minimap.luau`, "Minimap")
tryLoad(`{Directory}/modules/Combat.luau`, "Combat")

notify("Ready")
