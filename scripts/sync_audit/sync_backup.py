#!/usr/bin/env python3
"""只读：把桶内全部对象下载到本地备份目录，并生成 sha256 清单。"""
import os, sys, json, hashlib, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sync_backup_pull import request, BUCKET
from sync_list import list_all

if len(sys.argv) < 2:
    raise SystemExit('用法：python sync_backup.py <备份目标目录>')
DEST = sys.argv[1]
os.makedirs(DEST, exist_ok=True)

keys = list_all()
print(f'将下载 {len(keys)} 个对象 -> {DEST}')
manifest = []
failed = []
t0 = time.time()
for i, obj in enumerate(keys, 1):
    key = obj['key']
    target = os.path.join(DEST, key.replace('/', os.sep))
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.exists(target) and os.path.getsize(target) == obj['size']:
        data = open(target, 'rb').read()
        status = 'cached'
    else:
        status, data, _ = request('GET', '/' + BUCKET + '/' + key)
        if status != 200:
            failed.append({'key': key, 'status': status})
            print(f'  [FAIL] {key} HTTP {status}')
            continue
        with open(target, 'wb') as f:
            f.write(data)
    sha = hashlib.sha256(data).hexdigest()
    md5 = hashlib.md5(data).hexdigest()
    etag = (obj['etag'] or '').strip('"')
    manifest.append({
        'key': key, 'bytes': len(data), 'sha256': sha, 'md5': md5,
        'remote_etag': etag, 'etag_matches_md5': etag == md5,
        'remote_size': obj['size'], 'size_matches': len(data) == obj['size'],
        'last_modified': obj['last'],
        'path': os.path.relpath(target, DEST),
    })
    print(f"  [{i}/{len(keys)}] {len(data):>8}B {status:<6} {key}")

with open(os.path.join(DEST, '_manifest.json'), 'w', encoding='utf-8') as f:
    json.dump({'generated_at': time.strftime('%Y-%m-%dT%H:%M:%S%z'), 'count': len(manifest), 'objects': manifest}, f, ensure_ascii=False, indent=2)

print(f'\n完成：{len(manifest)}/{len(keys)} 个对象，{sum(m["bytes"] for m in manifest)} 字节，失败 {len(failed)}')
if failed:
    print('失败列表:', failed)
