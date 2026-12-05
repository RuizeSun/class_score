#!/usr/bin/env python3
"""列出桶内全部对象（只读）。

用法：
    python scripts/sync_audit/sync_list.py [前缀]

凭据见 sync_backup_pull.py。
"""
import os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sync_backup_pull import request, BUCKET


def list_all(prefix=''):
    keys = []
    token = None
    while True:
        params = {'list-type': '2', 'prefix': prefix, 'max-keys': '1000'}
        if token:
            params['continuation-token'] = token
        status, body, _ = request('GET', '/' + BUCKET, params)
        if status != 200:
            raise SystemExit(f'list failed {status}: {body[:300]!r}')
        text = body.decode('utf-8', 'replace')
        for m in re.finditer(r'<Contents>(.*?)</Contents>', text, re.S):
            block = m.group(1)
            def pick(tag):
                mm = re.search(rf'<{tag}>(.*?)</{tag}>', block, re.S)
                return mm.group(1) if mm else None
            keys.append({'key': pick('Key'), 'size': int(pick('Size') or 0),
                         'last': pick('LastModified'), 'etag': pick('ETag')})
        nxt = re.search(r'<NextContinuationToken>(.*?)</NextContinuationToken>', text, re.S)
        if not nxt:
            break
        token = nxt.group(1)
    return keys


if __name__ == '__main__':
    prefix = sys.argv[1] if len(sys.argv) > 1 else ''
    keys = list_all(prefix)
    print('BUCKET', BUCKET, 'PREFIX', repr(prefix))
    print('TOTAL OBJECTS', len(keys))
    print('TOTAL BYTES', sum(k['size'] for k in keys))
    for k in keys:
        print(f"{k['size']:>10}  {k['last']}  {k['key']}")
