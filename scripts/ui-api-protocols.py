#!/usr/bin/env python3
"""Verify GraphQL and unary gRPC using the native API Client and local protocol servers."""
import argparse
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import uuid

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--screenshots', type=Path)
args = parser.parse_args()
repo = Path(__file__).resolve().parents[1]
fixture = repo / 'Tests/Fixtures/APIProtocols'
root = Path(tempfile.mkdtemp(prefix='marika-api-protocols-'))
project, data = root / 'Copper', root / 'data'
project.mkdir()
data.mkdir()
shutil.copytree(fixture / 'proto', project / 'proto')
binary = root / 'fixture'
subprocess.run(['go', 'build', '-o', str(binary), '.'], cwd=fixture, check=True, timeout=180)
server = subprocess.Popen([str(binary)], stdout=subprocess.PIPE, text=True)
print('Fixture:', root, flush=True)

def s(op, **kw):
    return dict(op=op, **kw)

def create(name, protocol, base, path=None):
    steps = [
        s('clickMarker', name='api-new-request'),
        s('clickMarker', name='api-new-protocol-picker', fraction=protocol),
        s('spaceContentText', name='api-new-name', text=name),
        s('spaceContentText', name='api-new-base', text=base),
    ]
    if path:
        steps += [s('spaceContentText', name='api-new-path', text=path)]
    return steps + [s('clickMarker', name='api-create-request'),
                    s('assertMarker', name='api-create-request', present=False), s('wait', seconds=.3)]

def shot(name):
    if not args.screenshots:
        return []
    args.screenshots.mkdir(parents=True, exist_ok=True)
    return [s('wait', seconds=.2), s('capture', path=str((args.screenshots / name).resolve()))]

def run(name, steps):
    driver = root / (name + '.json')
    driver.write_text(json.dumps([s('wait', seconds=1), s('agentsMock'), s('size', width=1440, height=940),
                                 s('appearance', dark=False)] + steps + [s('quit')]))
    log = root / (name + '.log')
    with log.open('w') as stream:
        result = subprocess.run([str(repo / '.build/debug/Marika')],
            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(driver), MARIKA_DEMO='1'),
            stdout=stream, stderr=subprocess.STDOUT, timeout=120)
    text = log.read_text()
    assert result.returncode == 0 and '[driver] FAILED' not in text, str(log) + '\n' + text[-3500:]

try:
    if not select.select([server.stdout], [], [], 12)[0]:
        raise RuntimeError('Local protocol fixture did not start.')
    address = json.loads(server.stdout.readline())
    pid, sid = str(uuid.uuid4()), str(uuid.uuid4())
    stamp = '2026-11-21T10:54:00Z'
    (data / 'workspace.json').write_text(json.dumps(dict(
        projects=[dict(id=pid, path=str(project), name='Copper', conversationSessionID=sid, layout=dict(showsInspector=False))],
        sessions=[dict(id=sid, projectID=pid, agent='codex', title='Copper', mode='ask', createdAt=stamp, updatedAt=stamp)])))
    run('protocols', [s('clickMarker', name='sidebar-open-api')]
        + create('Preview order', .5, address['graphql'])
        + [s('apiProtocolDraft', method='GRAPHQL',
             body='query Preview($id: ID!) {\n  order(id: $id) {\n    id\n    status\n  }\n}\nquery Other { __typename }',
             variables='{"id":"ord_1042"}', operationName='Preview'),
           s('assertMarker', name='api-save-request'), s('clickMarker', name='api-save-request'),
           s('assertMarker', name='api-request-saved'),
           s('apiClickSend', statusContains='HTTP 200', bodyContains='ord_1042')]
        + shot('graphql.png')
        + [s('apiProtocolDraft', body='mutation Reserve($id: ID!) { reserveOrder(id: $id) { status } }', operationName='Reserve'),
           s('apiClickSend', statusContains='HTTP 200', bodyContains='RESERVED'),
           s('apiProtocolDraft', body='query ReadOrder { broken }', operationName='ReadOrder', variables='{}'),
           s('apiClickSend', failure=True, statusContains='1 GraphQL error', bodyContains='temporarily unavailable')]
        + shot('graphql-error.png')
        + create('Check orders service', 5/6, address['grpc'], 'grpc.health.v1.Health/Check')
        + [s('apiProtocolDraft', method='GRPC', headers='x-fixture: marika', body='{"service":"orders"}'),
           s('apiClickSend', statusContains='gRPC OK', bodyContains='SERVING'),
           s('apiProtocolDraft', protoFile='proto/health.proto', imports='proto'),
           s('assertMarker', name='api-save-request'), s('clickMarker', name='api-save-request'),
           s('assertMarker', name='api-request-saved'),
           s('apiClickSend', statusContains='gRPC OK', bodyContains='SERVING')]
        + shot('grpc.png')
        + [s('clickMarker', name='api-request-sections', fraction=.625)]
        + shot('grpc-schema.png'))
    saved = json.loads((data / 'workspace.json').read_text())['projects'][0]
    assert len(saved['manualAPIRequests']) == 2
    values = {request['method']: request for request in saved['apiDrafts'].values()}
    assert values['GRAPHQL']['operationName'] == 'Preview' and values['GRAPHQL']['variables'] == '{"id":"ord_1042"}'
    assert values['GRPC']['protoFile'] == 'proto/health.proto' and values['GRPC']['importPaths'] == ['proto']
    run('restart', [s('assertMarker', name='workspace-tab-api'),
                    s('apiClickSend', statusContains='HTTP 200', bodyContains='ord_1042')])
    print('GraphQL queries, mutations, HTTP 200 errors, gRPC metadata, reflection, proto imports and restart passed.')
finally:
    server.terminate()
    try:
        server.wait(timeout=5)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait()
