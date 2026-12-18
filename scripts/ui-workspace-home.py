#!/usr/bin/env python3
"""Check the project landing pages, tool library, scoped tickets and non-sending chat handoff."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix='marika-home-'))
data = root / 'data'
data.mkdir()
project = root / 'Example'
project.mkdir()
(project / 'README.md').write_text('# Example\n')
pid, sid = str(uuid.uuid4()), str(uuid.uuid4())
store = data / 'workspace.json'
store.write_text(json.dumps(dict(
    projects=[dict(id=pid, path=str(project), name='Example', conversationSessionID=sid,
                   layout=dict(showsInspector=False))],
    sessions=[dict(id=sid, projectID=pid, agent='codex', title='Investigate sign in', mode='ask',
                   draft=dict(text='Existing draft', images=[]),
                   createdAt='2026-12-10T13:00:00Z', updatedAt='2026-12-10T13:00:00Z')])))


def step(op, **values):
    return dict(op=op, **values)


def click(name):
    return step('clickMarker', name=name, scroll=True)


def expect(name):
    return step('assertMarker', name=name)


def run(name, steps):
    script, log = root / (name + '.json'), root / (name + '.log')
    script.write_text(json.dumps([step('wait', seconds=1), step('agentsMock')] + steps + [step('quit')]))
    with log.open('w') as output:
        result = subprocess.run([str(repo / '.build/debug/Marika')], cwd=repo,
            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(script), MARIKA_DEMO='1',
                     MARIKA_EDITOR_DEFAULTS_SUITE='app.marika.home.' + uuid.uuid4().hex),
            stdout=output, stderr=subprocess.STDOUT, timeout=75)
    lines = log.read_text()
    assert result.returncode == 0 and '[driver] FAILED' not in lines, f'{log}\n{lines[-3000:]}'
    return [json.loads(line.split('[driver] state ', 1)[1]) for line in lines.splitlines() if '[driver] state ' in line]


prompt = 'Plan a safer sign in flow'
states = run('home', [
    step('size', width=1100, height=800), step('appearance', dark=False),
    click('sidebar-home'), expect('workspace-home'), step('shot', path=str(root / 'home.png')),
    step('spaceContentText', name='home-prompt', text=prompt), click('home-continue'),
    expect('workspace-header'), step('state'), click('sidebar-overview'), expect('project-overview'),
    step('shot', path=str(root / 'overview.png')), click('overview-factory-settings'),
    expect('delivery-defaults-sheet'), step('key', code=53), step('wait', seconds=.3),
    click('sidebar-project-tickets'), expect('space-tickets'),
    click('space-ticket-new'), expect('space-ticket-editor'), click('space-ticket-done'),
    click('sidebar-tools'), expect('tool-library'), step('shot', path=str(root / 'tools.png'), sheet=True),
    step('toolQuery', text='editor'), step('wait', seconds=.25),
    click('tool-pin-Code'), click('tool-open-Code'), expect('workspace-tab-code'),
    click('sidebar-home'), step('size', width=900, height=640), step('appearance', dark=True),
    step('wait', seconds=.3), step('shot', path=str(root / 'compact.png')),
    click('home-layout-Fix a bug'), expect('workspace-header'), step('state')])
assert states and all(s['draft'] == prompt and s['items'] == 0 for s in states), states
saved = json.loads(store.read_text())
space = saved['spaces'][0]
assert 'Code' in space['toolPins'] and 'Code' in space['recentTools'], space
assert space['tickets'][0]['projectID'].lower() == pid, space
assert saved['projects'][0]['layout']['secondary'] == 'Code'
assert any(s.get('draft', {}).get('text') == 'Existing draft' for s in saved['sessions'])
run('restore', [expect('workspace-header'), click('sidebar-tools'), step('toolQuery', text='Kubernetes'),
                step('wait', seconds=.25), expect('tool-open-Containers'), step('key', code=53),
                step('wait', seconds=.3), click('sidebar-home'), expect('workspace-home'),
                step('spaceContentText', name='home-prompt', text='Investigate cache'),
                click('home-create-ticket'), expect('space-ticket-editor'), click('space-ticket-done')])
created = json.loads(store.read_text())['spaces'][0]['tickets'][-1]
assert created['title'] == 'Investigate cache' and created['projectID'].lower() == pid and not created.get('work'), created
print('Home, drafts, Overview, tools, ticket filtering and layouts passed. Screenshots:', root)
