#!/usr/bin/env python3
"""Gives the product another name, everywhere a user sees it.

  src/scripts/rename_product.py "<old name>" "<new name>" [--again]
  src/scripts/rename_product.py kissly heron

The new name is one word of small letters: a page's code calls
`<name>.action`. An old one may be several.

The product's name is a word on its own: the command, the package a
handler imports, the object a page's code calls, the documents, what the
program calls itself. Nothing inside the code and nothing left on a
user's disk carries it (docs/internal/decision-package-naming.md), and
tidy refuses it there, so this replaces a word and moves no data.

It renames files, then text, in every tracked file but those that
`src/product.zig` lists as holding old names (`files_of_old_names`) and
the released part of the changelog; adds the old name to those tidy
refuses; and lists every old name left (exit 1 when there is one). It
does nothing to a tree it has been done to, commits nothing and compiles
nothing: what to run then is printed at its end."""
import os, re, subprocess, sys

def git(*args): return subprocess.check_output(('git',) + args).decode()

def tracked():
    return [p for p in git('ls-files', '-z').split('\0')
            if p and not p.startswith('src/vendor/') and os.path.isfile(p) and not os.path.islink(p)]

def read(path):
    """The file's text; None for one that is not text."""
    with open(path, 'rb') as f: data = f.read()
    if b'\0' in data: return None
    try: return data.decode()
    except UnicodeDecodeError: return None

def write(path, text):
    with open(path, 'wb') as f: f.write(text.encode())

def pattern(words): return re.compile('[-_ ]?'.join(map(re.escape, words)), re.I)

# Folders of the machine this was written on: they are where they are.
MACHINE = re.compile(r'(?:/home/walker|/mnt/ssd)/[\w./*-]*')

def renamer(old, new):
    """old: the name's words, in lower case."""
    find = pattern(old)
    def cased(match):
        said = match[0]
        if said.isupper(): return new.upper()
        return new.capitalize() if said[0].isupper() else new
    def renamed(text):
        at, out = 0, []
        for path in MACHINE.finditer(text):
            out += [find.sub(cased, text[at:path.start()]), path[0]]
            at = path.end()
        return ''.join(out + [find.sub(cased, text[at:])])
    return renamed

def files_of_old_names():
    text = read('src/product.zig')
    return re.findall(r'"([^"]+)"', re.search(r'files_of_old_names = .*?\{(.*?)\n\};', text, re.S)[1])

def unreleased_end(text):
    """Where the changelog's released part begins: it says what was so."""
    released = re.search(r'^## .* \d+\.\d+\.\d+$', text, re.M)
    return released.start() if released else len(text)

def rename(old, new):
    """Returns the old names left: a list of lines."""
    renamed, find = renamer(old, new), pattern(old)
    kept = set(files_of_old_names()) - {'CHANGELOG.md'}
    for path in tracked():
        to = renamed(path)
        if to == path: continue
        if os.path.lexists(to): raise SystemExit(f'{path}: {to} is there already')
        os.makedirs(os.path.dirname(to) or '.', exist_ok=True)
        subprocess.check_call(['git', 'mv', path, to])
    left = []
    for path in tracked():
        if path in kept: continue
        text = read(path)
        if text is None: continue
        end = unreleased_end(text) if path == 'CHANGELOG.md' else len(text)
        if path == 'src/product.zig': end = text.index('pub const retired')
        after = renamed(text[:end]) + text[end:]
        if after != text: write(path, after)
        for number, line in enumerate(after[:end].split('\n'), 1):
            if find.search(MACHINE.sub('', line)): left.append(f'{path}:{number}: {line.strip()[:150]}')
    text = read('src/product.zig')
    entry = '    &.{ ' + ', '.join(f'"{word}"' for word in old) + ' },\n' if len(old) > 1 else f'    &.{{"{old[0]}"}},\n'
    if entry not in text:
        head = re.search(r'pub const retired = [^\n]*\{\n', text)
        write('src/product.zig', text[:head.end()] + entry + text[head.end():])
    return left

NEXT = """then, in this order (npm writes the lockfiles, whose entries are in the names' order):
  rm -rf examples/ecommerce-ts/framework/node; mkdir -p examples/ecommerce-ts/framework/node
  for d in . templates/ts examples/ecommerce-ts; do (cd $d && npm install --package-lock-only --ignore-scripts); done
  sed -i '/^  "name": "ts",$/d' templates/ts/package-lock.json
  npm ci
  ./zig/zig fmt src examples packages build.zig build_project.zig cli.zig
  ./zig/zig build build-errors; ./zig/zig build reference; ./zig/zig build vectors; ./zig/zig build cli
  ln -sf zig-out/dist/NAME NAME
  (cd examples/ecommerce-ts && npm ci && npm run build)
  bash src/scripts/gates.sh"""

def main():
    names = [a.lower().split() for a in sys.argv[1:] if not a.startswith('--')]
    if len(names) != 2 or not all(names) or not os.path.exists('src/product.zig'): raise SystemExit(__doc__)
    if len(names[1]) != 1 or not re.fullmatch('[a-z][a-z0-9]*', names[1][0]):
        raise SystemExit('the new name is one word of small letters: a page\'s code calls `<name>.action`')
    if '--again' not in sys.argv and git('status', '--porcelain', '--untracked-files=no').strip():
        raise SystemExit('the checkout has changes: commit them first, or pass --again')
    left = rename(names[0], names[1][0])
    for line in left: print(f'LEFT: {line}')
    print(NEXT.replace('NAME', names[1][0]))
    raise SystemExit(1 if left else 0)

if __name__ == '__main__': main()
