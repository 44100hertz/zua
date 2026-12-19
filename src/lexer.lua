-- Tokens carry their spelling, not a fragment of executable Lua. Only a
-- delimited string literal goes through Lua's escape decoder.
local words, operators = {}, {}
for word in string.gmatch([[and break const continue do else elseif end false fn for
    if in local nil not or repeat return then true until while]], '%S+') do
    words[word] = true
end
for op in string.gmatch('... ..= //= <<= >>= => == != <= >= << >> // .. += -= *= /= %= ^= &= |=', '%S+') do
    operators[op] = true
end

return function(source, fail)
    local tokens, i, line = {}, 1, 1
    local function at(pos) return string.sub(source, pos, pos) end
    local function long(pos)
        local eq = string.match(source, '^%[(=*)%[', pos)
        if not eq then return end
        local _, last = string.find(source, ']' .. eq .. ']', pos + #eq + 2, true)
        if not last then fail(line, 'unfinished long string or comment') end
        return last + 1
    end
    local function quoted(q)
        local pos = i + 1
        while pos <= #source do
            local c = at(pos)
            if c == q then return pos + 1 end
            if c == '\\' then
                pos = pos + 1
                if at(pos) == 'z' then
                    pos = string.match(source, '^%s*()', pos + 1) - 1
                end
            elseif c == '\n' then break end
            pos = pos + 1
        end
        fail(line, 'unfinished string')
    end
    source = string.gsub(string.gsub(source, '\r\n', '\n'), '\r', '\n')
    while i <= #source do
        local start, c = i, at(i)
        local two, three = string.sub(source, i, i+1), string.sub(source, i, i+2)
        local kind, value
        if string.match(c, '%s') then
            i = string.match(source, '^%s+()', i)
        elseif two == '--' then
            i = long(i+2) or string.find(source, '\n', i, true) or #source+1
        elseif c == '"' or c == "'" or (c == '[' and long(i)) then
            i = c == '[' and long(i) or quoted(c)
            local decode = load('return ' .. string.sub(source, start, i-1), '=literal', 't', {})
            if not decode then fail(line, 'invalid string literal') end
            -- Keep each emitted expression on one line for source mapping.
            kind = 'literal'
            value = string.gsub(string.format('%q', decode()), '\\\n', '\\n')
        elseif string.match(c, '[%a_]') then
            value = string.match(source, '^[%w_]+', i)
            kind = words[value] and value or 'name'
            i = i + #value
        elseif string.match(c, '%d') or string.match(two, '^%.%d') then
            local exp = string.match(two, '^0[xX]') and '[pP]' or '[eE]'
            repeat
                if string.match(at(i), exp) and string.match(at(i+1), '[+-]') then i = i+1 end
                i = i+1
            until not string.match(at(i), '[%w_.]')
            kind, value = 'literal', string.sub(source, start, i-1)
            if not tonumber(value) then fail(line, 'malformed number ' .. value) end
        elseif two == '~=' then fail(line, "use '!=' instead of '~='")
        else
            kind = operators[three] and three or operators[two] and two or c
            i = i + #kind
        end
        if kind then tokens[#tokens+1] = {kind=kind, value=value or kind, line=line} end
        local _, lines = string.gsub(string.sub(source, start, i-1), '\n', '')
        line = line + lines
    end
    tokens[#tokens+1] = {kind='eof', line=line}
    return tokens
end
