#!/usr/bin/env python3
"""核对一次本地备份的完整性与同步产物结构（纯离线，不联网）。

用法：
    python scripts/sync_audit/verify_backup.py <备份目录> [空间目录名]

<备份目录> 里应当有 sync_backup.py 生成的 _manifest.json。

检查项：
  1. 本地文件 sha256 / 大小与清单一致（备份本身没坏）
  2. journal 的 .db / .json 一一配对、seq 连续
  3. 每段写入顺序（.db 必须早于 .json，清单是提交点）
  4. meta 指针与快照清单交叉校验（sha256 / 字节数 / epoch）
  5. 快照库 integrity_check
  6. journal 段来源设备统计（判断跨设备是否被真实验证过）
"""
import json, os, re, sys, hashlib, sqlite3, collections

if len(sys.argv) < 2:
    raise SystemExit('用法：python verify_backup.py <备份目录> [空间目录名]')

BASE = os.path.abspath(sys.argv[1])
SPACE = sys.argv[2] if len(sys.argv) > 2 else 'class_score'

manifest_path = os.path.join(BASE, '_manifest.json')
if not os.path.exists(manifest_path):
    raise SystemExit('缺少 _manifest.json：' + manifest_path)
man = json.load(open(manifest_path, encoding='utf-8'))

# 找到 <前缀>/class_score-sync/<空间>/ 这一层，避免写死桶名前缀
ROOT = None
for o in man['objects']:
    key = o['key']
    marker = 'class_score-sync/' + SPACE + '/'
    if marker in key:
        # 桶内前缀（可能为空）保留在备份目录结构里
        prefix = key.split(marker)[0]
        ROOT = os.path.join(BASE, prefix.replace('/', os.sep),
                            'class_score-sync', SPACE)
        break
if ROOT is None:
    raise SystemExit('清单里找不到 class_score-sync/' + SPACE + '/ 前缀的对象')

print('备份目录:', BASE)
print('空间目录:', ROOT)
print()

print('=== 1. 本地文件校验 ===')
ok, bad = 0, []
for o in man['objects']:
    p = os.path.join(BASE, o['path'])
    if not os.path.exists(p):
        bad.append((o['key'], 'missing')); continue
    if os.path.getsize(p) != o['bytes']:
        bad.append((o['key'], 'size')); continue
    h = hashlib.sha256(open(p, 'rb').read()).hexdigest()
    if h == o['sha256']:
        ok += 1
    else:
        bad.append((o['key'], 'sha256'))
print(f'  sha256 + 大小通过: {ok}/{len(man["objects"])}')
print('  不一致:', bad or '无')
print('  总字节:', sum(o['bytes'] for o in man['objects']))

print()
print('=== 2. journal 配对与连续性 ===')
db = {os.path.basename(o['key'])[:-3] for o in man['objects']
      if o['key'].endswith('.db') and '/journal/' in o['key']}
js = {os.path.basename(o['key'])[:-5] for o in man['objects']
      if o['key'].endswith('.json') and '/journal/' in o['key']}
print('  .db 段数:', len(db), ' .json 段数:', len(js))
print('  有 .db 无 .json（提交点缺失，非法）:', sorted(db - js) or '无')
print('  有 .json 无 .db（清单指向空数据，非法）:', sorted(js - db) or '无')
if db:
    seqs = sorted(int(s) for s in db)
    print('  seq 范围:', seqs[0], '..', seqs[-1])
    print('  连续:', seqs == list(range(seqs[0], seqs[-1] + 1)))

print()
print('=== 3. 每段写入顺序（.db 必须早于 .json）===')
tmap = {os.path.basename(o['key']): o['last_modified'] for o in man['objects']}
violate = []
for s in sorted(db, key=int):
    tdb, tjs = tmap.get(f'{s}.db'), tmap.get(f'{s}.json')
    if tdb and tjs and tdb >= tjs:
        violate.append((s, tdb, tjs))
print('  违反顺序的段:', violate or '无（全部合规）')

print()
print('=== 4. meta 与快照交叉校验 ===')
meta_path = os.path.join(ROOT, 'meta', 'latest.json')
if os.path.exists(meta_path):
    meta = json.load(open(meta_path, encoding='utf-8'))
    print('  meta.seq =', meta.get('seq'), ' snapshotSeq =', meta.get('snapshotSeq'),
          ' epoch =', meta.get('epoch'), ' appVersion =', meta.get('appVersion'))
    snap_key = meta.get('snapshotKey')
    if snap_key:
        base = snap_key[:-5] if snap_key.endswith('.json') else snap_key
        man_file = os.path.join(ROOT, base.split('/' + SPACE + '/')[-1] + '.json')
        db_file = os.path.join(ROOT, base.split('/' + SPACE + '/')[-1] + '.db')
        if os.path.exists(man_file) and os.path.exists(db_file):
            snapman = json.load(open(man_file, encoding='utf-8'))
            actual = hashlib.sha256(open(db_file, 'rb').read()).hexdigest()
            print('  快照清单 seq =', snapman.get('seq'), ' dbVersion =', snapman.get('dbVersion'))
            print('  快照 sha256 == 清单 sha256:', actual == snapman.get('sha256'))
            print('  快照字节 == 清单 dbBytes:', os.path.getsize(db_file) == snapman.get('dbBytes'))
        else:
            print('  快照文件缺失:', man_file)
else:
    print('  meta/latest.json 不存在')

print()
print('=== 5. 快照库完整性 ===')
snap_dir = os.path.join(ROOT, 'snapshots')
snap_dbs = [f for f in os.listdir(snap_dir) if f.endswith('.db')] if os.path.isdir(snap_dir) else []
if not snap_dbs:
    print('  无快照')
else:
    for f in snap_dbs:
        p = os.path.join(snap_dir, f)
        try:
            c = sqlite3.connect('file:' + p + '?mode=ro', uri=True)
            integ = c.execute('pragma integrity_check').fetchone()[0]
            uv = c.execute('pragma user_version').fetchone()[0]
            c.close()
            print(f'  {f}  integrity={integ}  user_version={uv}')
        except Exception as ex:
            print(f'  {f}  打开失败: {ex}')

print()
print('=== 6. 来源设备统计 ===')
devs = collections.Counter()
jdir = os.path.join(ROOT, 'journal')
if os.path.isdir(jdir):
    for f in sorted(os.listdir(jdir)):
        if not f.endswith('.db'):
            continue
        try:
            p = json.load(open(os.path.join(jdir, f), encoding='utf-8'))
            devs[p.get('sourceDevice')] += 1
        except Exception:
            pass
print('  journal 段来源设备:', dict(devs))
if len(devs) == 1:
    print('  -> 只有一台设备推送过，跨设备回放尚未被真实环境验证')
