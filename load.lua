-- RPBRC loader
-- raw: https://raw.githubusercontent.com/n49473668-lgtm/Rayisastinky/main/load.lua

local KEY = "RPBRC-7K9M-2X4Q"

local function ask()
	local ok, input = pcall(function()
		return game:GetService("CoreGui"):FindFirstChild("KeyPrompt") and "" or
			(getgenv and getgenv().RPBRC_KEY) or KEY
	end)
	return (getgenv and getgenv().RPBRC_KEY) or KEY
end

local provided = ask()
if provided ~= KEY then
	warn("[RPBRC] bad key")
	return
end

local url = "https://raw.githubusercontent.com/n49473668-lgtm/Rayisastinky/main/init.lua"
local body = game:HttpGet(url, true)
if type(body) ~= "string" or #body == 0 then
	error("[RPBRC] failed to fetch loader")
end
loadstring(body)()
