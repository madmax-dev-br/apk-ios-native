#!/usr/bin/env python3
"""Converts apk-web's AOSP framework resource table (JSON, from android-36 android.jar resources.arsc, Apache-2.0)
into APKNative/Runtime/framework-res.bin, the compact table ResourceTable loads for 0x01 (android:) resources.

Format (little-endian): "AFRES1", u32 string count, strings (u32 byte length + UTF-8), u32 entry count, then entries:
  u32 id, u32 name string index ("type/name"), u8 kind
  kind 0 (value): u8 type, u32 data (TYPE_STRING data = string index)
  kind 1 (bag):   u32 parent, u32 n, n x (u32 attr, u8 type, u32 data)
Only the default configuration is kept (night variants are dropped)."""
import json, struct, sys
src = sys.argv[1] if len(sys.argv) > 1 else '../apk-web/assets/framework-resources/framework-resources.json'
out = sys.argv[2] if len(sys.argv) > 2 else 'APKNative/Runtime/framework-res.bin'
d = json.load(open(src))
strings, index = [], {}
def s(x):
    if x not in index: index[x] = len(strings); strings.append(x)
    return index[x]
def scalar(v):
    t = v.get('dataType') or 0
    if t == 3: return 3, s(str(v.get('value') if v.get('value') is not None else ''))
    return t, (v.get('rawData') or 0) & 0xffffffff
entries = []
for rid, variants in d['entries']:
    v = next((x for x in variants if x['config'].get('isDefault')), None)
    if v is None: continue
    name = s(f"{v['resourceType']}/{v['name']}")
    if v['kind'] == 'bag':
        items = [(it['name'] & 0xffffffff,) + scalar(it) for it in v.get('items') or []]
        entries.append(struct.pack('<IIBII', rid, name, 1, (v.get('parent') or 0) & 0xffffffff, len(items))
                       + b''.join(struct.pack('<IBI', a, t, x) for a, t, x in items))
    elif v['kind'] == 'unresolved':
        continue
    else:
        t, x = scalar(v)
        entries.append(struct.pack('<IIBBI', rid, name, 0, t, x))
blob = bytearray(b'AFRES1') + struct.pack('<I', len(strings))
for x in strings:
    b = x.encode('utf-8'); blob += struct.pack('<I', len(b)) + b
blob += struct.pack('<I', len(entries)) + b''.join(entries)
open(out, 'wb').write(blob)
print(f"{out}: {len(entries)} entries, {len(strings)} strings, {len(blob)} bytes")
