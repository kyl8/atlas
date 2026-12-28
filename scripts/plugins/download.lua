local profile = atlas.getenv("USERPROFILE")
if not profile then error("download plugin requires USERPROFILE") end

local root = profile:gsub("\\", "/") .. "/.atlas/plugins/download"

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

local config = load_module("config.lua").new(root .. "/download.ini")
load_module("core.lua").register({
    load_module("providers/youtube.lua"),
    load_module("providers/soundcloud.lua")
}, config, load_module("presentation.lua"))
