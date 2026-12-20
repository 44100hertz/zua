local span, rawunpack = ...

local R = {
    pack = table.pack,
    named = {},
}

local function isPosition(k)
    return math.type(k) == 'integer' and k >= 0
end

local function checkedAdd(a, b)
    if math.maxinteger - a < b then
        error('table position overflow')
    end
    return a + b
end

function R.nextpos(i)
    return checkedAdd(i, 1)
end

function R.open(packet)
    if packet then
        return table.unpack(packet, 1, packet.n)
    end
end

function R.length(t)
    if type(t) == 'table' then
        local mt = debug.getmetatable(t)
        if not mt or rawget(mt, '__len') == nil then
            return span(t)
        end
    end
    return #t
end

function R.append(t, cursor, ...)
    local values = { ... }
    local n = select('#', ...)
    while n > 0 and values[n] == nil do
        n = n - 1
    end
    for i = 1, n do
        t[checkedAdd(cursor, i - 1)] = values[i]
    end
end

function R.spread(t, cursor, src)
    local finish = checkedAdd(cursor, span(src))
    for k, v in next, src do
        t[isPosition(k) and checkedAdd(cursor, k) or k] = v
    end
    return finish
end

function R.rest(src, count, consumed)
    if type(src) ~= 'table' then
        error('rest requires a table')
    end
    local rest = {}
    for k, v in next, src do
        if not consumed[k] then
            rest[isPosition(k) and (k - count) or k] = v
        end
    end
    return rest
end

-- Positional calls pass arguments directly; mixed/spread calls pass a sentinel
-- marker (R.named) and a sparse table as the last two arguments. __call may
-- prepend one or more receiver values ahead of the marker.
function R.bind(names, variadic, ...)
    local args = { ... }
    local n = select('#', ...)
    local rest = variadic and {} or nil

    local function extra(k, v)
        if not rest then
            error('unexpected argument ' .. tostring(k))
        end
        rest[k] = v
    end

    local fields
    if n >= 2 and rawequal(args[n - 1], R.named) then
        fields = args[n]
        args[n] = nil
        args[n - 1] = nil
        n = n - 2
    end

    for i = #names + 1, n do
        if args[i] ~= nil then
            extra(i - 1 - #names, args[i])
        end
    end

    if fields then
        local byName = {}
        for i, name in ipairs(names) do
            byName[name] = i
        end
        for k, v in next, fields do
            local slot
            if isPosition(k) then
                local index = checkedAdd(n, k)
                if index < #names then
                    slot = index + 1
                else
                    extra(index - #names, v)
                end
            elseif type(k) == 'string' then
                slot = byName[k]
                if not slot then
                    extra(k, v)
                end
            end

            if slot then
                if args[slot] ~= nil then
                    error('multiple values for ' .. names[slot])
                end
                args[slot] = v
            end
        end
    end

    args.rest = rest
    return args
end

function R.range(first, stop, step)
    if type(first) ~= 'number' or type(stop) ~= 'number' or type(step) ~= 'number' then
        error('numeric loop needs numbers')
    end
    if step == 0 then
        error('zero loop step')
    end

    local i = first
    return function()
        if i == nil or not ((step > 0 and i < stop) or (step < 0 and i > stop)) then
            return nil
        end
        local value = i
        i = i + step
        -- Stop on signed integer wrap-around.
        if (step > 0 and i < value) or (step < 0 and i > value) then
            i = nil
        end
        return value
    end
end

local function fixed(names, f)
    return function(...)
        local a = R.bind(names, false, ...)
        return f(table.unpack(a, 1, #names))
    end
end

local function forward(name, f)
    return function(...)
        local a = R.bind({ name }, true, ...)
        return f(a[1], R.named, a.rest)
    end
end

local function positionalOnly(f)
    return function(...)
        local rest = R.bind({}, true, ...).rest
        for k in next, rest do
            if not isPosition(k) then
                error('unexpected argument ' .. k)
            end
        end
        return f(rawunpack(rest))
    end
end

local function builtins(requireFile)
    return {
        require = fixed({ 'name' }, requireFile),
        error = fixed({ 'message' }, function(message) error(message, 0) end),
        pcall = forward('f', pcall),
        type = fixed({ 'value' }, type),
        tostring = fixed({ 'value' }, tostring),
        setmetatable = fixed({ 't', 'mt' }, setmetatable),
    }
end

local function libraries()
    local c = coroutine

    local mathlib = {
        pi = math.pi,
        huge = math.huge,
        mininteger = math.mininteger,
        maxinteger = math.maxinteger,
        min = positionalOnly(math.min),
        max = positionalOnly(math.max),
    }
    for _, k in ipairs({ 'abs', 'floor', 'ceil', 'sqrt', 'sin', 'cos', 'tan', 'exp', 'type', 'tointeger' }) do
        mathlib[k] = fixed({ 'x' }, math[k])
    end

    return {
        ['std.math'] = mathlib,
        ['std.table'] = {
            unpack = fixed({ 't' }, rawunpack),
        },
        ['std.io'] = {
            print = positionalOnly(print),
        },
        ['std.coroutine'] = {
            create = fixed({ 'f' }, function(f)
                return c.create(function(...) return f(...) end)
            end),
            resume = function(...)
                local a = R.bind({ 'thread' }, true, ...)
                return c.resume(a[1], rawunpack(a.rest))
            end,
            yield = positionalOnly(c.yield),
            close = fixed({ 'thread' }, c.close),
            running = fixed({}, c.running),
            status = fixed({ 'thread' }, c.status),
            wrap = fixed({ 'f' }, function(f) return positionalOnly(c.wrap(f)) end),
        },
    }
end

return {
    helpers = R,
    builtins = builtins,
    libraries = libraries,
}
