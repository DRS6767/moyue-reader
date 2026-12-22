import io, re, glob

CONST = 'const'
BRACKETS = ('[', '{', '(')


def strip(path):
    s = io.open(path, encoding='utf-8').read()
    orig = s
    for m in reversed(list(re.finditer(r'AppColors\.\w+|T\.caption', s))):
        idx = m.start()
        j = idx
        limit = max(0, idx - 700)
        const_at = None
        while j > limit:
            j -= 1
            if s[j] == ';':
                break
            if s.startswith(CONST, j) and (j == 0 or not (s[j - 1].isalnum() or s[j - 1] == '_')):
                after = j + 5
                if after < len(s) and (s[after].isspace() or s[after] in BRACKETS):
                    const_at = j
                    break
        if const_at is not None:
            end = const_at + 5
            while end < len(s) and s[end] == ' ':
                end += 1
            s = s[:const_at] + s[end:]
    if s != orig:
        io.open(path, 'w', encoding='utf-8').write(s)
        return True
    return False


n = 0
for p in glob.glob('lib/**/*.dart', recursive=True):
    if strip(p):
        print('patched', p)
        n += 1
print('files', n)
