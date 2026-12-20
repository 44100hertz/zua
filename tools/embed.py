#!/usr/bin/env python3
from pathlib import Path

SRC = Path('src')

MODULES = [
    ('lex', 'lexer.lua', ''),
    ('parse', 'parser.lua', 'lex'),
    ('lower', 'compiler.lua', ''),
    ('runtime', 'runtime.lua', 'span, rawunpack'),
]

parts = ['local span, rawunpack, argv = ...']
for name, filename, args in MODULES:
    params = '...' if args else ''
    parts.append(f'local {name} = (function({params})')
    parts.append((SRC / filename).read_text())
    parts.append(f'end)({args})')

parts.append('return (function(...)')
parts.append((SRC / 'cli.lua').read_text())
parts.append('end)(parse, lower, runtime, argv)')

data = '\n'.join(parts).encode()
print('static const unsigned char frontend[] = {')
for i in range(0, len(data), 24):
    print(','.join(map(str, data[i:i + 24])) + ',')
print('};')
