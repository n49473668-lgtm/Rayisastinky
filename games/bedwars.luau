-- RPBRC BedWars entry
-- Loads premium + extra modules
local Directory = shared.rpbrcdev and "rpbrcdev" or "RPBRC"

local function tryLoad(path, name)
	local ok, chunk = pcall(function()
		return loadstring(readfile(path), name)
	end)
	if ok and chunk then
		local ok2, err = pcall(chunk)
		if not ok2 then warn("[RPBRC] " .. name .. ": " .. tostring(err)) end
	end
end

-- premium
local ok, premium = pcall(function()
	return loadstring(readfile(`{Directory}/games/bedwars-premium.luau`), "premium")
end)
if ok and premium then
	task.spawn(premium, {premium = true})
end

-- extras
tryLoad(`{Directory}/modules/Minimap.luau`, "Minimap")
tryLoad(`{Directory}/modules/Combat.luau`, "Combat")

return true
