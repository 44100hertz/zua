local lex = ...

local precedence = {
    ['or'] = 1,
    ['and'] = 2,
    ['<'] = 3, ['>'] = 3, ['<='] = 3, ['>='] = 3, ['=='] = 3, ['!='] = 3,
    ['|'] = 4,
    ['~'] = 5,
    ['&'] = 6,
    ['<<'] = 7, ['>>'] = 7,
    ['..'] = 8,
    ['+'] = 9, ['-'] = 9,
    ['*'] = 10, ['/'] = 10, ['//'] = 10, ['%'] = 10,
    ['^'] = 12,
}

local updates = {}
for op, prec in pairs(precedence) do
    if prec >= 4 and op ~= '~' then
        updates[op .. '='] = op
    end
end

local blockKeywords = { ['do'] = true, ['for'] = true, ['while'] = true, ['repeat'] = true }
local bodyEnds = { ['end'] = true, ['else'] = true, ['elseif'] = true, ['until'] = true, eof = true }
local exitKeywords = { ['return'] = true, ['break'] = true, ['continue'] = true, ['=>'] = true }

return function(source, fail)
    local tokens = lex(source, fail)
    local pos = 1

    local function peek(offset)
        return (tokens[pos + (offset or 0)] or tokens[#tokens]).kind
    end

    local function node(tag)
        return { tag = tag, line = tokens[pos].line }
    end

    local function take(kind)
        if peek() == kind then
            pos = pos + 1
            return tokens[pos - 1].value
        end
    end

    local function need(kind)
        return take(kind) or fail(tokens[pos].line, 'expected ' .. kind .. ', got ' .. peek())
    end

    local expr, body, block, target

    local function list(read)
        local items = {}
        repeat
            items[#items + 1] = read()
        until not take(',')
        return items
    end

    local function name()
        local n = node('name')
        n.id = need('name')
        return n
    end

    local function stringKey(id)
        local k = node('literal')
        k.value = string.format('%q', id)
        return k
    end

    local function fields(stop)
        local items = {}
        while peek() ~= stop do
            local f = node('position')
            if take('...') then
                f.tag = 'spread'
                f.value = expr()
            elseif take(':') then
                f.value = name()
                f.key = stringKey(f.value.id)
            elseif take('[') then
                f.key = expr()
                need(']')
                need(':')
                f.value = expr()
            else
                if peek() == 'name' and peek(1) == ':' then
                    f.key = stringKey(need('name'))
                    need(':')
                end
                f.value = expr()
            end
            items[#items + 1] = f
            if not take(',') then
                break
            end
        end
        need(stop)
        return items
    end

    local function suffix()
        local v
        if peek() == '(' then
            v = node('paren')
            need('(')
            v.value = expr()
            need(')')
        else
            v = name()
        end

        while true do
            local n = node('index')
            n.base = v
            if take('.') then
                n.key = stringKey(need('name'))
            elseif take('[') then
                n.key = expr()
                need(']')
            elseif take('(') then
                n.tag = 'call'
                n.fields = fields(')')
            else
                return v
            end
            v = n
        end
    end

    function target(isDest)
        local t = node('pattern')
        if not take('{') then
            if not isDest then
                return name()
            end
            t = suffix()
            if t.tag ~= 'name' and t.tag ~= 'index' then
                fail(t.line, 'invalid destination')
            end
            return t
        end

        local cursor = 0
        while peek() ~= '}' do
            local f = node('field')
            if take('...') then
                t.rest = name()
                take(',')
                break
            elseif take(':') then
                f.target = name()
                f.key = f.target.id
            else
                if peek() == 'name' and peek(1) == ':' then
                    f.key = need('name')
                    need(':')
                else
                    f.key = cursor
                    cursor = cursor + 1
                end
                f.target = target(isDest)
            end

            if take('=') then
                f.default = expr()
            end
            t[#t + 1] = f
            if not take(',') then
                break
            end
        end

        need('}')
        t.count = cursor
        return t
    end

    local function fnLiteral()
        local n = node('fn')
        need('fn')
        need('(')
        while peek() ~= ')' do
            if take('...') then
                n.rest = name()
                take(',')
                break
            end
            local p = name()
            if take('=') then
                p.default = expr()
            end
            n[#n + 1] = p
            if not take(',') then
                break
            end
        end
        need(')')
        n.body = body()
        need('end')
        return n
    end

    function block()
        local n = node(peek())
        if take('if') then
            repeat
                local branch = { test = expr() }
                need('then')
                branch.body = body()
                n[#n + 1] = branch
            until not take('elseif')
            if take('else') then
                n.other = body()
            end
            need('end')
            return n
        end

        if take('@') then
            n.label = need('name')
            need(':')
            n.tag = peek()
        end

        if take('repeat') then
            n.body = body()
            need('until')
            n.test = expr()
            return n
        elseif take('while') then
            n.test = expr()
        elseif take('for') then
            n.targets = list(target)
            if take('=') then
                if #n.targets ~= 1 or n.targets[1].tag ~= 'name' then
                    fail(n.line, 'expected loop variable')
                end
                n.start = expr()
                need(',')
                n.stop = expr()
                if take(',') then
                    n.step = expr()
                end
            else
                need('in')
                n.iter = expr()
            end
        end

        need('do')
        n.body = body()
        need('end')
        return n
    end

    local function primary()
        local k = peek()
        local n = node('literal')
        if k == 'nil' or k == 'true' or k == 'false' or k == 'literal' then
            n.value = take(k)
        elseif k == 'fn' then
            return fnLiteral()
        elseif k == 'name' or k == '(' then
            return suffix()
        elseif k == 'if' or k == '@' or blockKeywords[k] then
            return block()
        elseif take('{') then
            n.tag = 'table'
            n.fields = fields('}')
        elseif k == 'not' or k == '#' or k == '-' or k == '~' then
            n.tag = 'unary'
            n.op = take(k)
            n.value = expr(11)
        elseif k == '...' then
            fail(n.line, 'spread is a field; use unpack for results')
        else
            fail(n.line, 'expected expression, got ' .. k)
        end
        return n
    end

    function expr(minPrec)
        local left = primary()
        while (precedence[peek()] or 0) > (minPrec or 0) do
            local n = node('binary')
            n.left = left
            n.op = take(peek())
            local rightAssoc = n.op == '^' or n.op == '..'
            n.right = expr(precedence[n.op] - (rightAssoc and 1 or 0))
            left = n
        end
        return left
    end

    local function statement()
        local n = node(peek())
        if exitKeywords[n.tag] then
            take(n.tag)
            if (n.tag == 'break' or n.tag == 'continue') and peek() == '@' and peek(2) ~= ':' then
                need('@')
                n.label = need('name')
            end
            n.values = {}
            if n.tag == '=>' or (n.tag ~= 'continue' and not bodyEnds[peek()] and peek() ~= ';') then
                n.values = list(expr)
            end
        elseif take('local') or take('const') then
            if n.tag == 'const' and peek() == 'name' and peek(1) == 'name' then
                local modifier = tokens[pos].value
                if modifier == 'rec' or modifier == 'close' then
                    need('name')
                    n.tag = modifier
                    n.targets = { name() }
                    need('=')
                    if modifier == 'rec' then
                        n.values = { fnLiteral() }
                    else
                        n.values = { expr() }
                    end
                    return n
                end
            end
            n.targets = list(target)
            need('=')
            n.values = list(expr)
        elseif blockKeywords[n.tag] or n.tag == '@' or n.tag == 'if' then
            return block()
        else
            local first = peek() == '{' and target(true) or suffix()
            if first.tag == 'call' then
                return first
            end
            if first.tag == 'paren' then
                fail(n.line, 'invalid destination')
            end

            n.tag = 'assign'
            n.targets = { first }
            n.op = updates[peek()]
            if n.op then
                if first.tag == 'pattern' or first.id == '_' then
                    fail(n.line, 'invalid update')
                end
                take(peek())
                n.values = { expr() }
            else
                while take(',') do
                    n.targets[#n.targets + 1] = target(true)
                end
                need('=')
                n.values = list(expr)
            end
        end
        return n
    end

    function body()
        local b = node('body')
        while not bodyEnds[peek()] do
            b[#b + 1] = statement()
            take(';')
            if exitKeywords[b[#b].tag] then
                break
            end
        end
        return b
    end

    local chunk = body()
    if peek() ~= 'eof' then
        fail(tokens[pos].line, 'unexpected ' .. peek())
    end
    return chunk
end
