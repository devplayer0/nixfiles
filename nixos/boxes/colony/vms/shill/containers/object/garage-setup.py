"""Initialize Garage's layout, buckets and access keys from a JSON spec.

Usage: garage-setup <spec.json> <admin base URL>

Credentials come from systemd's $CREDENTIALS_DIRECTORY: `garage-env`
(containing `GARAGE_ADMIN_TOKEN`) and `key-<name>` (each access key's secret,
raw or env-formatted).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


class NotFound(Exception):
    pass


class AdminAPI:
    def __init__(self, base, token):
        self.base = base.rstrip('/')
        self.token = token

    def request(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(
            f'{self.base}{path}', data=data, method=method,
            headers={
                'Authorization': f'Bearer {self.token}',
                'Content-Type': 'application/json',
            },
        )
        try:
            with urllib.request.urlopen(req) as res:
                content = res.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                raise NotFound(path) from e
            detail = e.read().decode()
            raise RuntimeError(f'{method} {path}: HTTP {e.code}: {detail}') \
                from e

        return json.loads(content) if content else None

    def wait(self, timeout=60):
        for _ in range(timeout):
            try:
                return self.request('GET', '/v2/GetClusterStatus')
            except OSError:
                time.sleep(0.5)
        raise RuntimeError('Garage admin API did not become reachable')


def read_secret(path, key):
    text = path.read_text()
    if key is None:
        return text.strip()

    # A plain env file, as `slop secret` writes it
    value = None
    for line in text.splitlines():
        name, sep, v = line.removeprefix('export ').partition('=')
        if sep and name == key:
            value = v
    if value is None:
        raise RuntimeError(f'{path} has no {key}')
    if len(value) >= 2 and value[0] == value[-1] == '"':
        value = value[1:-1]
    return value


def ensure_layout(api, status, layout):
    if status['layoutVersion'] != 0:
        return

    node_id = status['nodes'][0]['id']
    print(f"Applying initial layout for {node_id} (zone={layout['zone']})")
    api.request('POST', '/v2/UpdateClusterLayout', {
        'roles': [{
            'id': node_id,
            'zone': layout['zone'],
            'capacity': layout['capacity'],
            'tags': [],
        }],
    })
    api.request('POST', '/v2/ApplyClusterLayout', {'version': 1})


def ensure_buckets(api, buckets):
    ids = {}
    for bucket in buckets:
        name = bucket['name']
        query = urllib.parse.urlencode({'globalAlias': name})
        try:
            info = api.request('GET', f'/v2/GetBucketInfo?{query}')
        except NotFound:
            print(f'Creating bucket {name}')
            info = api.request(
                'POST', '/v2/CreateBucket', {'globalAlias': name},
            )

        bucket_id = info['id']
        if bucket.get('website') and not info.get('websiteAccess'):
            print(f'Enabling website access on {name}')
            api.request('POST', f'/v2/UpdateBucket?id={bucket_id}', {
                'websiteAccess': {
                    'enabled': True,
                    'indexDocument': 'index.html',
                },
            })

        ids[name] = bucket_id
    return ids


def ensure_keys(api, keys, bucket_ids, creds):
    for key in keys:
        name = key['name']
        key_id = key['id']
        query = urllib.parse.urlencode({'id': key_id})
        try:
            api.request('GET', f'/v2/GetKeyInfo?{query}')
        except NotFound:
            print(f'Importing key {name} ({key_id})')
            secret = read_secret(creds / f'key-{name}', key['secretKey'])
            api.request('POST', '/v2/ImportKey', {
                'accessKeyId': key_id,
                'secretAccessKey': secret,
                'name': name,
            })

        for bucket_name in key['buckets']:
            api.request('POST', '/v2/AllowBucketKey', {
                'bucketId': bucket_ids[bucket_name],
                'accessKeyId': key_id,
                'permissions': {
                    'read': True,
                    'write': True,
                    'owner': False,
                },
            })


def main():
    spec = json.loads(Path(sys.argv[1]).read_text())
    creds = Path(os.environ['CREDENTIALS_DIRECTORY'])

    token = read_secret(creds / 'garage-env', 'GARAGE_ADMIN_TOKEN')
    api = AdminAPI(sys.argv[2], token)
    status = api.wait()

    ensure_layout(api, status, spec['layout'])
    bucket_ids = ensure_buckets(api, spec['buckets'])
    ensure_keys(api, spec['keys'], bucket_ids, creds)


if __name__ == '__main__':
    main()
