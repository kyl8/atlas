local M = {}
local fs = atlas.fs

local function trim(value)
    return (value or ""):match("^%s*(.-)%s*$")
end

local function copy(source)
    local result = {}
    for key, value in pairs(source) do result[key] = value end
    return result
end

function M.new(path, defaults)
    local config = { path=path, defaults=copy(defaults) }

    local function serialize(values)
        return table.concat({
            "[player]",
            "executable = " .. values.executable,
            "library = " .. values.library,
            ""
        }, "\n")
    end

    local function parse(source)
        source = (source or ""):gsub("^\239\187\191", "")
        local values = copy(defaults)
        for raw in (source or ""):gmatch("[^\r\n]+") do
            local line = trim(raw)
            if line ~= "" and line:sub(1, 1) ~= ";" and line:sub(1, 1) ~= "#"
                and not line:match("^%[.-%]$") then
                local key, value = line:match("^([^=]+)=(.*)$")
                key, value = trim(key), trim(value)
                if key == "executable" or key == "library" then values[key] = value end
            end
        end
        return values
    end

    local function read()
        if fs.exists(path) ~= true then return "" end
        return fs.read(path)
    end

    function config.load()
        local source, reason = read()
        if source == nil then return nil, reason end
        local values = parse(source)
        if values.library == "" then return nil, "library cannot be empty" end
        values.original = source
        return values
    end

    function config.save(values)
        if values.library:find("[%z\r\n]") or values.executable:find("[%z\r\n]") then
            return nil, "paths must fit on one line"
        end
        return fs.write_atomic(path, serialize(values), values.original)
    end

    return config
end

return M
