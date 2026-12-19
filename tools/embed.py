"""Bundle the trusted compiler with the VM, independent of the CLI's cwd."""
from pathlib import Path

src = Path('src')
parts = ['local span, rawunpack, argv = ...']
for name, module in [('lex', 'lexer'), ('parse', 'parser'), ('lower', 'compiler'),
                     ('runtime', 'runtime')]:
    parts.extend([f'local {name} = (function()', (src / (module + '.lua')).read_text(),
                  'end)()'])
parts.append((src / 'cli.lua').read_text())
data = '\n'.join(parts).encode()
print('static const unsigned char frontend[] = {')
for i in range(0, len(data), 24):
    print(','.join(map(str, data[i:i+24])) + ',')
print('};')
