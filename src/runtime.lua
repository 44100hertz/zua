-- Private helpers for compiled chunks. None of these names are in Zua scope.
local R = {pack=table.pack, named={}}
local function position(k) return math.type(k) == 'integer' and k >= 0 end
local function add(a, b)
    if math.maxinteger - a < b then error('table position overflow') end
    return a + b
end
function R.nextpos(i) return add(i, 1) end
function R.open(t)
    if t then return table.unpack(t, 1, t.n) end
end
function R.length(t)
    if type(t) == 'table' then
        local mt = debug.getmetatable(t)
        local hook = mt and rawget(mt, '__len')
        if hook == nil then return span(t) end
        return hook(t)
    end
    return #t
end
function R.append(t, cursor, ...)
    local values, n = {...}, select('#', ...)
    while n > 0 and values[n] == nil do n = n-1 end
    for i = 1, n do t[add(cursor, i-1)] = values[i] end
end
function R.spread(t, cursor, src)
    local finish = add(cursor, span(src))
    for k, v in next, src do
        t[position(k) and add(cursor, k) or k] = v
    end
    return finish
end
function R.rest(src, count, consumed)
    if type(src) ~= 'table' then error('rest requires a table') end
    local rest = {}
    for k, v in next, src do
        if not consumed[k] then rest[position(k) and k-count or k] = v end
    end
    return rest
end

-- Ordinary calls use the VM's positional slots. Mixed calls pass a private
-- marker and one sparse map. __call may have prepended one or more receivers.
function R.bind(names, variadic, ...)
    local a, n = {...}, select('#', ...)
    local rest = variadic and {} or nil
    local function extra(k, v)
        if not rest then error('unexpected argument ' .. tostring(k)) end
        rest[k] = v
    end
    local fields
    if n >= 2 and rawequal(a[n-1], R.named) then
        fields = a[n]; a[n], a[n-1], n = nil, nil, n-2
    end
    for i = #names+1, n do
        if a[i] ~= nil then extra(i-1-#names, a[i]) end
    end
    if fields then
        local byname = {}
        for i, name in ipairs(names) do byname[name] = i end
        for k, v in next, fields do
            local slot
            if position(k) then
                local index = add(n, k)
                if index < #names then slot = index+1 else extra(index-#names, v) end
            elseif type(k) == 'string' then
                slot = byname[k]
                if not slot then extra(k, v) end
            end
            if slot then
                if a[slot] ~= nil then error('multiple values for ' .. names[slot]) end
                a[slot] = v
            end
        end
    end
    a.rest = rest
    return a
end

function R.range(first, stop, step)
    if type(first) ~= 'number' or type(stop) ~= 'number' or type(step) ~= 'number' then
        error('numeric loop needs numbers')
    end
    if step == 0 then error('zero loop step') end
    local i = first
    return function()
        if i == nil or not ((step > 0 and i < stop) or (step < 0 and i > stop)) then return end
        local v = i
        i = i + step
        -- Lua integer addition wraps; a wrap cannot be another iteration.
        if (step > 0 and i < v) or (step < 0 and i > v) then i = nil end
        return v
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
        local a = R.bind({name}, true, ...)
        return f(a[1], R.named, a.rest)
    end
end
local function sequence(f)
    return function(...)
        local rest = R.bind({}, true, ...).rest
        for k in next, rest do
            if not position(k) then error('unexpected argument ' .. k) end
        end
        return f(rawunpack(rest))
    end
end
local function builtins(requireFile)
    return {
        require=fixed({'name'}, requireFile),
        error=fixed({'message'}, function(message) error(message, 0) end),
        pcall=forward('f', pcall),
        type=fixed({'value'}, type), tostring=fixed({'value'}, tostring),
        setmetatable=fixed({'t','mt'}, setmetatable),
    }
end
local function libraries()
    local c = coroutine
    local mathlib = {pi=math.pi, huge=math.huge, mininteger=math.mininteger, maxinteger=math.maxinteger}
    for _, k in ipairs({'abs','floor','ceil','sqrt','sin','cos','tan','exp','type','tointeger'}) do
        mathlib[k] = fixed({'x'}, math[k])
    end
    mathlib.max, mathlib.min = sequence(math.max), sequence(math.min)
    return {
        ['std.math']=mathlib,
        ['std.table']={unpack=fixed({'t'}, rawunpack)},
        ['std.io']={print=sequence(print)},
        ['std.coroutine']={
            create=fixed({'f'}, function(f)
                return c.create(function(...) return f(...) end)
            end),
            resume=function(...)
                local a = R.bind({'thread'}, true, ...)
                return c.resume(a[1], rawunpack(a.rest))
            end,
            yield=sequence(c.yield), close=fixed({'thread'}, c.close),
            running=fixed({}, c.running), status=fixed({'thread'}, c.status),
            wrap=fixed({'f'}, function(f) return sequence(c.wrap(f)) end),
        },
    }
end
return {helpers=R, builtins=builtins, libraries=libraries}
