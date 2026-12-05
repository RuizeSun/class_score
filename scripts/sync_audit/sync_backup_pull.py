#!/usr/bin/env python3
"""只读拉取对象存储全量内容并做备份。

凭据**不写进仓库**，从环境变量或仓库根目录的 sync_probe.json 读
（后者已在 .gitignore 里）。

    export S3_ENDPOINT=...  S3_ACCESS_KEY=...  S3_SECRET_KEY=...
    python scripts/sync_audit/sync_backup_pull.py

这些脚本只做 List / Get，用于备份与核验，不含任何写操作。
"""
import hashlib, hmac, sys, os, ssl, json, urllib.parse, urllib.request
from datetime import datetime, timezone


def _load_config():
    endpoint = os.environ.get('S3_ENDPOINT')
    ak = os.environ.get('S3_ACCESS_KEY')
    sk = os.environ.get('S3_SECRET_KEY')
    region = os.environ.get('S3_REGION')
    bucket = os.environ.get('S3_BUCKET')
    if not (endpoint and ak and sk):
        # 仓库根目录的本地探针配置（.gitignore 已排除）
        root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        probe = os.path.join(root, 'sync_probe.json')
        if os.path.exists(probe):
            with open(probe, encoding='utf-8') as f:
                cfg = json.load(f)
            endpoint = endpoint or cfg.get('endpoint')
            ak = ak or cfg.get('accessKey')
            sk = sk or cfg.get('secretKey')
            region = region or cfg.get('region')
            bucket = bucket or cfg.get('bucket')
    if not (endpoint and ak and sk):
        raise SystemExit(
            '缺少凭据：请设置 S3_ENDPOINT / S3_ACCESS_KEY / S3_SECRET_KEY / S3_BUCKET，'
            '或在仓库根目录放 sync_probe.json（已 gitignore）'
        )
    if not bucket:
        raise SystemExit('缺少桶名：请设置 S3_BUCKET 或 sync_probe.json 的 bucket')
    return endpoint, ak, sk, region or 'us-east-1', bucket


ENDPOINT, AK, SK, REGION, BUCKET = _load_config()

def _sign(key, msg):
    return hmac.new(key, msg.encode('utf-8'), hashlib.sha256).digest()

def signing_key(secret, date, region, service):
    k = _sign(('AWS4' + secret).encode('utf-8'), date)
    k = _sign(k, region)
    k = _sign(k, service)
    return _sign(k, 'aws4_request')

ENC_SAFE = "-_.~"

def encode_path(p):
    return urllib.parse.quote(p, safe="/" + ENC_SAFE)

def encode_query(params):
    pairs = sorted((urllib.parse.quote(k, safe=ENC_SAFE), urllib.parse.quote(v, safe=ENC_SAFE)) for k, v in params.items())
    return '&'.join(f"{k}={v}" for k, v in pairs)

def request(method, path, params=None, data=None, headers=None):
    params = params or {}
    headers = dict(headers or {})
    now = datetime.now(timezone.utc)
    amzdate = now.strftime('%Y%m%dT%H%M%SZ')
    datestamp = now.strftime('%Y%m%d')
    payload_hash = hashlib.sha256(data or b'').hexdigest()
    headers['host'] = urllib.parse.urlparse(ENDPOINT).netloc
    headers['x-amz-date'] = amzdate
    headers['x-amz-content-sha256'] = payload_hash

    canon_uri = encode_path(path)
    canon_query = encode_query(params)
    signed_headers = ';'.join(k.lower() for k in sorted(headers))
    canon_headers = ''.join(f"{k.lower()}:{headers[k].strip()}\n" for k in sorted(headers))
    canon_req = "\n".join([method, canon_uri, canon_query, canon_headers, signed_headers, payload_hash])
    scope = f"{datestamp}/{REGION}/s3/aws4_request"
    sts = "\n".join(["AWS4-HMAC-SHA256", amzdate, scope, hashlib.sha256(canon_req.encode('utf-8')).hexdigest()])
    sig = hmac.new(signing_key(SK, datestamp, REGION, 's3'), sts.encode('utf-8'), hashlib.sha256).hexdigest()
    headers['authorization'] = f"AWS4-HMAC-SHA256 Credential={AK}/{scope}, SignedHeaders={signed_headers}, Signature={sig}"

    url = ENDPOINT + canon_uri + ('?' + canon_query if canon_query else '')
    req = urllib.request.Request(url, data=data, method=method)
    for k, v in headers.items():
        if k.lower() in ('host', 'content-length'):
            continue
        req.add_header(k, v)
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=60, context=ctx) as resp:
        return resp.status, resp.read(), dict(resp.headers)

if __name__ == '__main__':
    status, body, hdrs = request('GET', '/', {'list-type': '2', 'max-keys': '5'})
    print('STATUS', status)
    print(body[:2000].decode('utf-8', 'replace'))
