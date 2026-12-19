-- Observations for LUA-AUDIT.md. Run with stock Lua, not Zua.
print(_VERSION)
local a = {}
collectgarbage()
local before = collectgarbage('count')
for i = 1, 65536 do a[i] = true end
collectgarbage()
print('array KiB', collectgarbage('count') - before, #a)

local log = {}
local function mark(s) log[#log + 1] = s; return s end
local t = setmetatable({}, {__newindex = function(_, k) mark('write ' .. k) end})
t[mark('a')], t[mark('b')] = mark('x'), mark('y')
print('assignment', table.concat(log, ', '))
log = {}
t[mark('a')], t[mark('b')] = mark('x')
print('padded assignment', table.concat(log, ', '))

local index, dst = 1, {}
local function rebind() index = 2; return true end
dst[index] = rebind()
print('destination index', (next(dst)))
print('constructor collision', ({11, [1] = 22})[1])
print('length at zero / sparse', #({[0] = 'x'}), #({[1000000000] = 'y'}))

local function named(alpha, beta) return alpha, beta end
local stripped = assert(load(string.dump(named, true)))
print('first name before / after strip; arity', debug.getlocal(named, 1),
      debug.getlocal(stripped, 1), debug.getinfo(stripped, 'u').nparams)
local rest = load('return function(...r) return r end')
if rest then
    local r = rest()(10, nil, 30, nil)
    print('rest[0], [1], [3], .n', r[0], r[1], r[3], r.n)
else
    print('no named rest')
end

print('open results', select('#', table.unpack({}, 1, 300)))
print('oversized unpack', pcall(table.unpack, {}, 1, 1000000000))
local hooked = setmetatable({[1] = 1}, {
    __len = function() return 2 end,
    __index = function() return 'hook' end,
})
print('unpack with hooks', table.unpack(hooked))

local closed = false
local co = coroutine.create(function()
    local guard <close> = setmetatable({}, {__close = function() closed = true end})
    error('test')
end)
local ok = coroutine.resume(co)
print('resume: ok, closed', ok, closed)
ok = coroutine.close(co)
print('close: ok, closed', ok, closed)
