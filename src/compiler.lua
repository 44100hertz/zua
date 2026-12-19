-- Lower to structured Lua, not nested evaluator calls. A control expression
-- writes a result packet, returns directly, or discards. Jumps always stay in
-- the current function, so the VM owns upvalues, tail calls and scope cleanup.
return function(chunk, fail)
    local out, lines, line, serial = {}, {}, 1, 0
    local scope, loops = {}, {}
    for _, id in ipairs({'require','error','type','tostring','pcall','setmetatable'}) do
        scope[id] = {ref='B.' .. id, builtin=true, const=true}
    end
    local function push() scope = setmetatable({}, {__index=scope}) end
    local function pop() scope = getmetatable(scope).__index end
    local function fresh()
        serial = serial+1
        return 'v' .. tostring(serial)
    end
    local function emit(s)
        out[#out+1] = s
        lines[#out] = line
    end
    local function isControl(n)
        return n.tag == 'if' or (n.body and n.tag ~= 'fn')
    end
    local function save(s)
        local v = fresh()
        emit('local ' .. v .. ' = ' .. s)
        return v
    end
    local function declare(t, const, seen, real, ref)
        local id = t.id
        ref = ref or fresh()
        if id == '_' then
            if real then fail(t.line, 'expected a binding name') end
            return ref
        end
        if scope[id] and scope[id].builtin then fail(t.line, 'cannot rebind ' .. id) end
        if seen[id] then fail(t.line, 'duplicate binding ' .. id) end
        seen[id], scope[id] = true, {ref=ref, const=const}
        return ref
    end
    local function resolve(t, write)
        local item = scope[t.id]
        if not item then fail(t.line, 'unknown name ' .. t.id) end
        if write and item.const then fail(t.line, 'cannot assign to ' .. t.id) end
        return item.ref
    end
    local expr, body, control
    local function scalar(n) return save(expr(n)) end
    local function values(list)
        local vs = {}
        for i, n in ipairs(list) do
            if i == #list then vs[i] = expr(n) else vs[i] = scalar(n) end
        end
        return table.concat(vs, ',')
    end
    local function send(sink, list)
        local last = list[1]
        if sink == 'return' and #list == 1 and isControl(last) then
            control(last, sink)
        else
            local vs = values(list)
            if sink == 'return' then emit('do return ' .. vs .. ' end')
            elseif sink then emit(sink .. ' = R.pack(' .. vs .. ')')
            elseif #list > 0 then save(vs) end
        end
    end
    local function build(fields)
        local t, cursor = save('{}'), save('0')
        for i, f in ipairs(fields) do
            line = f.line
            emit('do')  -- release each field's temporaries before the next
            if f.key then
                local k = scalar(f.key)
                local v = expr(f.value)
                emit(t .. '[' .. k .. '] = ' .. v)
            elseif f.tag == 'spread' then
                local v = scalar(f.value)
                emit(cursor .. ' = R.spread(' .. t .. ',' .. cursor .. ',' .. v .. ')')
            else
                local n = f.value
                local v = expr(n)
                if i == #fields and (n.tag == 'call' or isControl(n)) then
                    emit('R.append(' .. t .. ',' .. cursor .. ',' .. v .. ')')
                else
                    emit(t .. '[' .. cursor .. '] = ' .. v)
                    emit(cursor .. ' = R.nextpos(' .. cursor .. ')')
                end
            end
            emit('end')
        end
        return t
    end
    local function default(v, n)
        if not n then return end
        emit('if ' .. v .. ' == nil then')
        local x = expr(n)
        emit(v .. ' = ' .. x); emit('end')
    end
    local function fn(n)
        local f, saved, params, seen = fresh(), loops, {}, {}
        loops = {}; push()
        emit('local function ' .. f .. '(...)')
        for i, p in ipairs(n) do params[i] = string.format('%q', p.id) end
        local args = save('R.bind({' .. table.concat(params, ',') .. '},' .. tostring(n.rest ~= nil) .. ',...)')
        for i, p in ipairs(n) do
            local v = save(string.format('%s[%d]', args, i))
            default(v, p.default)
            declare(p, false, seen, true, v)
        end
        if n.rest then emit('local ' .. declare(n.rest, false, seen, true) .. ' = ' .. args .. '.rest') end
        body(n.body, 'return')
        emit('end'); pop(); loops = saved
        return f
    end
    function expr(n)
        line = n.line
        local tag = n.tag
        if tag == 'name' then return resolve(n)
        elseif tag == 'literal' then return n.value
        elseif tag == 'paren' then return '(' .. expr(n.value) .. ')'
        elseif tag == 'fn' then return fn(n)
        elseif tag == 'table' then return build(n.fields)
        elseif tag == 'index' then
            local t = scalar(n.base)
            return t .. '[' .. expr(n.key) .. ']'
        elseif tag == 'call' then
            local f, args = scalar(n.base), {}
            for i, field in ipairs(n.fields) do
                if field.tag == 'spread' or field.key then
                    return f .. '(R.named,' .. build(n.fields) .. ')'
                end
                args[i] = field.value
            end
            return f .. '(' .. values(args) .. ')'
        elseif tag == 'unary' then
            local v = expr(n.value)
            if n.op == '#' then return '(R.length(' .. v .. '))' end
            return '(' .. n.op .. ' ' .. v .. ')'
        elseif tag == 'binary' then
            local l = scalar(n.left)
            if n.op == 'or' or n.op == 'and' then
                emit('if ' .. (n.op == 'or' and 'not ' or '') .. l .. ' then')
                local r = expr(n.right)
                emit(l .. ' = ' .. r); emit('end'); return l
            end
            local op = n.op == '!=' and '~=' or n.op
            return '(' .. l .. ' ' .. op .. ' ' .. expr(n.right) .. ')'
        else
            local packet = save('nil')
            control(n, packet)
            return 'R.open(' .. packet .. ')'
        end
    end

    -- Save addresses before the RHS. Walk the same tree again to extract
    -- fields and run defaults, and only then drain the writes in reverse.
    local function prepare(t, seen)
        local key
        if t.tag == 'pattern' then
            for _, f in ipairs(t) do prepare(f.target, seen) end
            if t.rest then prepare(t.rest, seen) end
        elseif t.tag == 'index' then
            local base, index = scalar(t.base), scalar(t.key)
            t.ref = base .. '[' .. index .. ']'
            if t.base.tag == 'name' and t.key.tag == 'literal' then
                key = t.base.id .. '[' .. t.key.value .. ']'
            end
        elseif t.id ~= '_' then
            t.ref, key = resolve(t, true), t.id
        end
        if key then
            if seen[key] then fail(t.line, 'duplicate destination ' .. key) end
            seen[key] = true
        end
    end
    local function extract(t, v, bind)
        if t.tag ~= 'pattern' then return bind(t, v) end
        local consumed = {}
        for i, f in ipairs(t) do
            local key = string.format('%q', f.key)
            consumed[i] = '[' .. key .. ']=true'
            local field = save(v .. '[' .. key .. ']')
            default(field, f.default)
            extract(f.target, field, bind)
        end
        if t.rest then
            local rest = save(string.format('R.rest(%s,%d,{%s})', v, t.count, table.concat(consumed, ',')))
            bind(t.rest, rest)
        end
    end
    local function distribute(targets, rhs, bind)
        local names = {}
        for i in ipairs(targets) do names[i] = fresh() end
        emit('local ' .. table.concat(names, ',') .. ' = ' .. rhs)
        for i, t in ipairs(targets) do extract(t, names[i], bind) end
    end
    local function assignment(n)
        local seen, writes = {}, {}
        emit('do')
        for _, t in ipairs(n.targets) do prepare(t, seen) end
        if n.op then
            local dst = n.targets[1].ref
            local old = save(dst)
            local rhs = expr(n.values[1])
            emit(dst .. ' = ' .. old .. ' ' .. n.op .. ' (' .. rhs .. ')')
        else
            distribute(n.targets, values(n.values), function(t, v)
                if t.ref then writes[#writes+1] = t.ref .. ' = ' .. v end
            end)
            for i = #writes, 1, -1 do emit(writes[i]) end
        end
        emit('end')
    end
    local function declaration(n)
        if n.tag == 'rec' then
            local ref = declare(n.targets[1], true, {}, true)
            emit('local ' .. ref)
            emit('do')
            local v = fn(n.values[1]); emit(ref .. ' = ' .. v)
            emit('end')
        elseif n.tag == 'close' then
            local v = expr(n.values[1])
            emit('local ' .. declare(n.targets[1], true, {}) .. ' <close> = ' .. v)
        else
            -- Only the actual bindings survive the initializer. In particular,
            -- don't keep a destructured source alive for the whole body.
            local seen, refs = {}, {}
            emit('')
            local header = #out
            emit('do')
            distribute(n.targets, values(n.values), function(t, v)
                if t.id == '_' then return end
                local ref = declare(t, n.tag ~= 'local', seen)
                refs[#refs+1] = ref
                emit(ref .. ' = ' .. v)
            end)
            emit('end')
            if #refs > 0 then out[header] = 'local ' .. table.concat(refs, ',') end
        end
    end
    local function jump(n)
        for i = #loops, 1, -1 do
            local l = loops[i]
            if (n.label and l.label == n.label) or (not n.label and l.again) then
                if n.tag == 'continue' then
                    if not l.again then fail(n.line, 'continue requires a loop') end
                    emit('goto ' .. l.again)
                else
                    send(l.sink, n.values)
                    emit('goto ' .. l.done)
                end
                return
            end
        end
        fail(n.line, 'no target for ' .. n.tag)
    end
    local function branch(n, i, sink)
        local b = n[i]
        local test = expr(b.test)
        emit('if ' .. test .. ' then'); push(); body(b.body, sink); pop()
        if n[i+1] or n.other then
            emit('else')
            if n[i+1] then branch(n, i+1, sink)
            else push(); body(n.other, sink); pop() end
        end
        emit('end')
    end
    function control(n, sink)
        emit('do'); push()
        if n.tag == 'if' then branch(n, 1, sink)
        else
            if n.label then
                for _, outer in ipairs(loops) do
                    if outer.label == n.label then fail(n.line, 'duplicate label ' .. n.label) end
                end
            end
            local l = {label=n.label, done=fresh(), sink=sink}
            if n.tag ~= 'do' then l.again = fresh() end
            loops[#loops+1] = l
            emit('do')
            if n.tag == 'do' then body(n.body, sink)
            elseif n.tag == 'repeat' then
                emit('repeat'); body(n.body)
                emit('::' .. l.again .. '::')
                local test = expr(n.test); emit('until ' .. test)
            else
                local iterator
                if n.start then
                    local a, b = scalar(n.start), scalar(n.stop)
                    local step = n.step and scalar(n.step) or '1'
                    iterator = save('R.range(' .. a .. ',' .. b .. ',' .. step .. ')')
                elseif n.iter then
                    iterator = fresh()
                    local it = expr(n.iter)
                    emit('local ' .. iterator .. ',' .. fresh() .. ' <close> = ' .. it)
                end
                emit('while true do'); emit('do')
                if iterator then
                    local names, seen = {}, {}
                    for i in ipairs(n.targets) do names[i] = fresh() end
                    emit('local ' .. table.concat(names, ',') .. ' = ' .. iterator .. '()')
                    emit('if ' .. names[1] .. ' == nil then break end')
                    for i, t in ipairs(n.targets) do
                        extract(t, names[i], function(item, v)
                            emit('local ' .. declare(item, true, seen) .. ' = ' .. v)
                        end)
                    end
                else
                    local test = expr(n.test); emit('if not (' .. test .. ') then break end')
                end
                body(n.body); emit('end'); emit('::' .. l.again .. '::'); emit('end')
            end
            emit('end'); emit('::' .. l.done .. '::')
            loops[#loops] = nil
        end
        pop(); emit('end')
        if sink == 'return' then emit('do return end') end
    end
    function body(b, sink)
        for _, n in ipairs(b) do
            line = n.line
            if n.tag == 'return' then send('return', n.values)
            elseif n.tag == '=>' then send(sink, n.values)
            elseif n.tag == 'break' or n.tag == 'continue' then jump(n)
            elseif n.tag == 'call' then emit('do'); save(expr(n)); emit('end')
            elseif n.tag == 'assign' then assignment(n)
            elseif n.targets and n.tag ~= 'for' then declaration(n)
            else control(n) end
        end
    end
    body(chunk, 'return')
    return table.concat(out, '\n'), lines
end
