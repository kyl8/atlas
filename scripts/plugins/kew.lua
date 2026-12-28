local profile = atlas.getenv("USERPROFILE")
if not profile then error("kew plugin requires USERPROFILE") end

local root = profile:gsub("\\", "/") .. "/.atlas/plugins/kew"

local function load_module(relative)
    local path = root .. "/" .. relative
    local source, reason = atlas.fs.read(path)
    if not source then error("could not read " .. path .. ": " .. tostring(reason)) end
    local chunk, load_error = load(source, "@" .. path, "t")
    if not chunk then error("could not load " .. path .. ": " .. tostring(load_error)) end
    local ok, module = pcall(chunk)
    if not ok then error("could not initialize " .. path .. ": " .. tostring(module)) end
    return module
end

local music = profile:gsub("\\", "/") .. "/Music"
local tools = atlas.tools or {}
local executable = tools.kew or ""
local config = load_module("config.lua").new(root .. "/kew.ini", {
    executable=executable,
    library=music
})

load_module("core.lua").register(config, load_module("library.lua"), load_module("preview.lua"))
