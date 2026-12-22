import mmap

f = open('.dart_tool/flutter_build/d7ede18f25b7bc1e21d90c2b92ad6cf5/app.dill', 'rb')
mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
pos = mm.find(b'Future<void> inlineAiForParagraph')
print('pos', pos)
end = mm.find(b'\x00', pos)
print('nul gap', end - pos)
print(repr(mm[pos:pos + 900]))
