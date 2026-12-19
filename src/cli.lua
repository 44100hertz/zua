local usage = [[usage: zua [--check] [--module NAME=FILE ...] (FILE | - | -e SOURCE)
  -             read Zua source from stdin
  -e SOURCE     execute a snippet
  --check       compile without executing
  --module      grant the program and its imports access to a named Zua file
Non-empty top-level results are printed, separated by tabs.]]
local files, check, path, text = {}, false, nil, nil
local i = 1
while i <= #argv do
    local arg = argv[i]
    if arg == '--help' or arg == '-h' then print(usage); return
    elseif arg == '--module' then
        i = i+1
        local name, file = string.match(argv[i] or '', '^([^=]+)=(.+)$')
        if not name or files[name] then error(usage, 0) end
        files[name] = file
    elseif arg == '--check' then check = true
    elseif path then error(usage, 0)
    elseif arg == '-e' then
        i = i+1
        path, text = '<command>', argv[i]
        if not text then error(usage, 0) end
    elseif arg == '-' or string.sub(arg, 1, 1) ~= '-' then path = arg
    else error(usage, 0) end
    i = i+1
end
if not path then error(usage, 0) end

local function read(file)
    local handle = file == '-' and io.stdin or assert(io.open(file, 'rb'))
    local s, message = handle:read('a')
    if handle ~= io.stdin then handle:close() end
    return assert(s, message)
end
local std, cache, loading = runtime.libraries(), {}, {}
local maps = {}
local function compile(file, source)
    local function fail(line, reason)
        error(string.format('%s:%d: %s', file, line, reason), 0)
    end
    local function requireFile(name)
        if type(name) ~= 'string' then error('expected module name') end
        -- The CLI grants the same explicit mappings to every file. No search
        -- path, fallback to Lua require, or lookup before authorization.
        local target = files[name]
        if not target then
            if std[name] then return std[name] end
            error('module not authorized: ' .. name)
        end
        local entry = cache[target]
        if entry == loading then error('cyclic import: ' .. name) end
        if not entry then
            cache[target] = loading
            local ok, result = pcall(function()
                local loader = compile(target, read(target))
                return table.pack(loader())
            end)
            if not ok then cache[target] = nil; error(result, 0) end
            entry, cache[target] = result, result
        end
        return runtime.helpers.open(entry)
    end
    local code, lines = lower(parse(source, fail), fail)
    maps['@' .. file] = lines
    local chunk, message = load(code, '@' .. file, 't', {
        B=runtime.builtins(requireFile), R=runtime.helpers,
    })
    if not chunk then
        local n, why = string.match(message, ':(%d+): (.*)')
        fail(lines[tonumber(n)] or 1, why or message)
    end
    return chunk
end
local function report(message)
    message = string.gsub(tostring(message), '^zua:%d+: ', '')
    -- Don't expose temporary register names from generated Lua diagnostics.
    message = string.gsub(message, " %(local 'v%d+'%)", '')
    for level = 2, 100 do
        local info = debug.getinfo(level, 'Sl')
        if not info then break end
        local map = maps[info.source]
        if map then
            local file = string.sub(info.source, 2)
            local prefix = info.short_src .. ':'
            if string.sub(message, 1, #prefix) == prefix then
                message = string.gsub(string.sub(message, #prefix+1), '^%d+: ', '')
            end
            return string.format('%s:%d: %s', file, map[info.currentline] or 1, message)
        end
    end
    -- Proper tail calls may already have replaced the last source frame.
    return path .. ': ' .. message
end
local chunk = compile(path, text or read(path))
if not check then
    local results = table.pack(xpcall(chunk, report))
    if not results[1] then error(results[2], 0) end
    while results.n > 1 and results[results.n] == nil do results.n = results.n-1 end
    if results.n > 1 then print(table.unpack(results, 2, results.n)) end
end
