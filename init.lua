--!nocheck (it check dw)

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Base: string = "https://raw.githubusercontent.com/n49473668-lgtm/Rayisastinky/main"
local Directory: string = shared.rpbrcdev and "rpbrcdev" or "RPBRC"

local function Fetch(Path: string): string
    local Body: string = game:HttpGet(`{Base}/{Path}`, true)
    if type(Body) ~= "string" or #Body == 0 or Body == "404: Not Found" then
        error(`[RPBRC] download failed: {Path}`)
    end
    return Body
end

local function EnsureFolders(Path: string): ()
    local Current: string = ""
    local Parts: {string} = string.split(Path, "/")
    for Index: number = 1, #Parts - 1 do
        Current = Current == "" and Parts[Index] or `{Current}/{Parts[Index]}`
        if not isfolder(Current) then
            makefolder(Current)
        end
    end
end

local function Update(): ()
    local Version: string = Fetch("version.txt")
    local VersionPath: string = `{Directory}/commit.txt`
    if isfile(VersionPath) and readfile(VersionPath) == Version then
        return
    end

    for Line: string in Fetch("manifest.txt"):gmatch("[^\r\n]+") do
        if Line:find("..", 1, true) then
            continue
        end
        local Target: string = `{Directory}/{Line}`

        if Line:find("^dropdown/") and isfile(Target) then
            continue
        end
        EnsureFolders(Target)
        writefile(Target, Fetch(Line))
    end

    writefile(VersionPath, Version)
end

EnsureFolders(`{Directory}/assets/x`)

if not shared.VapeDeveloper then
    local Success: boolean, Result: any = pcall(Update)
    if not Success then
        warn(Result)
        if not isfile(`{Directory}/commit.txt`) then
            return
        end
    end
end

local Env: {[string]: any}? = getgenv and getgenv() or nil
if Env then
    Env.CatSwitch = function(): ()
        warn("[RPBRC] the old script is not included")
    end
end

local Chunk, CompileError = loadstring(readfile(`{Directory}/main.lua`), "main")
if not Chunk then
    error(CompileError)
end
return Chunk()
