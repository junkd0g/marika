#!/usr/bin/env python3
"""Exercise native spaces controls, project scoping, live work and restart restoration.

Build the debug app first. This uses isolated data and mock agents.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix='marika-spaces-ui-'))
data = root / 'data'
data.mkdir()
projects, sessions = [], []
for index, name in enumerate(['Studio', 'Research']):
    folder = root / name
    folder.mkdir()
    (folder / 'README.md').write_text('# ' + name + '\n')
    pid, sid = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
    projects.append(dict(id=pid, path=str(folder), name=name, conversationSessionID=sid,
                         layout=dict(showsInspector=False)))
    sessions.append(dict(id=sid, projectID=pid, agent='codex', title=name + ' chat', mode='ask',
                         createdAt=f'2026-11-0{6-index}T12:00:00Z', updatedAt=f'2026-11-0{6-index}T12:00:00Z'))
(data / 'workspace.json').write_text(json.dumps(dict(projects=projects, sessions=sessions)))


def step(op, **values):
    return dict(op=op, **values)


def run(name, steps):
    script, log = root / (name + '.json'), root / (name + '.log')
    script.write_text(json.dumps([step('size', width=1240, height=940), *steps]))
    with log.open('w') as output:
        result = subprocess.run([str(repo / '.build/debug/Marika')],
                                env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(script)),
                                stdout=output, stderr=subprocess.STDOUT, timeout=75)
    lines = log.read_text().splitlines()
    assert result.returncode == 0 and not any('[driver] FAILED' in line for line in lines), log
    return [json.loads(line.split('[driver] spaces ', 1)[1]) for line in lines if '[driver] spaces ' in line]


run('controls', [step('wait', seconds=1), step('appearance', dark=True),
                 step('sidebarShortcutDrag', **{'from': 'tickets', 'to': 'attention'}),
                 step('spacesTest', directory=str(root)), step('quit')])
saved = json.loads((data / 'workspace.json').read_text())
assert [space['name'] for space in saved['spaces']] == ['Personal', 'Studio'], saved['spaces']
assert len(saved['projects']) == 2 and len(saved['sessions']) == 2
personal_order = ['tickets', 'attention', 'notes', 'design', 'containers', 'api', 'usage', 'pinnedContext']
assert saved['spaces'][0]['sidebarShortcuts'] == personal_order, saved['spaces']
assert saved['spaces'][1]['sidebarShortcuts'] == ['attention', 'notes', 'tickets', 'design', 'containers', 'api', 'usage', 'pinnedContext'], saved['spaces']
states = run('restart', [step('wait', seconds=1), step('spacesState'),
                         step('sidebarShortcutDrag', **{'from': 'notes', 'to': 'containers'}),
                         step('spaceSwitch', name='Personal'), step('spacesState'),
                         step('spaceCreate', name='Ideas', color='amber'), step('spacesState'), step('quit')])
assert states[0]['selectedSpace'] == 'Studio' and states[0]['selectedProject'] == 'Research', states
assert states[0]['visibleProjects'] == ['Research'], states
assert states[1]['selectedSpace'] == 'Personal' and states[1]['selectedProject'] == 'Studio', states
assert states[1]['visibleProjects'] == ['Studio'], states
assert 'Keep this Personal draft.' in states[1]['drafts'].values(), states
assert 'Keep this Work draft.' in states[1]['drafts'].values(), states
assert states[2]['selectedSpace'] == 'Ideas' and states[2]['selectedProject'] == '', states
saved = json.loads((data / 'workspace.json').read_text())
assert saved['spaces'][0]['sidebarShortcuts'] == personal_order, saved['spaces']
assert saved['spaces'][1]['sidebarShortcuts'] == ['attention', 'tickets', 'design', 'containers', 'notes', 'api', 'usage', 'pinnedContext'], saved['spaces']
new_project = root / 'NewApp'
new_project.mkdir()
shared_project = root / 'Studio'
alias = root / 'StudioAlias'
alias.symlink_to(shared_project, target_is_directory=True)
empty = run('empty-restart', [step('wait', seconds=1), step('spacesState'),
                             step('projectPickerState', path=str(alias), prompt='Open in Ideas', hint='Also open in Personal'),
                             step('projectPickerState', path=str(new_project), prompt='Open in Ideas', hint=''),
                             step('open', path=str(shared_project)), step('spacesState'),
                             step('open', path=str(new_project)), step('wait', seconds=.2), step('spacesState'), step('quit')])
assert empty[0]['selectedSpace'] == 'Ideas' and empty[0]['visibleProjects'] == [] and empty[0]['selectedProject'] == '', empty
assert empty[1]['selectedSpace'] == 'Ideas' and empty[1]['visibleProjects'] == ['Studio'] and empty[1]['selectedProject'] == 'Studio', empty
assert empty[2]['selectedSpace'] == 'Ideas' and empty[2]['visibleProjects'] == ['NewApp', 'Studio'] and empty[2]['selectedProject'] == 'NewApp', empty
restored = run('new-project-restart', [step('wait', seconds=1), step('spacesState'),
                                       step('open', path=str(alias)), step('spacesState'),
                                       step('spaceSwitch', name='Personal'), step('spacesState'), step('quit')])
assert restored[0]['selectedSpace'] == 'Ideas' and restored[0]['selectedProject'] == 'NewApp', restored
assert restored[1]['selectedSpace'] == 'Ideas' and restored[1]['visibleProjects'] == ['NewApp', 'Studio'] and restored[1]['selectedProject'] == 'Studio', restored
assert restored[2]['selectedSpace'] == 'Personal' and restored[2]['visibleProjects'] == ['Studio'] and restored[2]['selectedProject'] == 'Studio', restored
saved = json.loads((data / 'workspace.json').read_text())
space_ids = {space['name']: space['id'] for space in saved['spaces']}
shared_entries = [project for project in saved['projects'] if Path(project['path']).resolve() == shared_project.resolve()]
assert len(shared_entries) == 2 and {project['spaceID'] for project in shared_entries} == {space_ids['Personal'], space_ids['Ideas']}, shared_entries
original = next(project for project in shared_entries if project['spaceID'] == space_ids['Personal'])
added = next(project for project in shared_entries if project['spaceID'] == space_ids['Ideas'])
assert original['id'] == projects[0]['id'] and original['conversationSessionID'] == sessions[0]['id'], original
assert added['id'] != original['id'], added
assert [session['id'] for session in saved['sessions'] if session['projectID'] == added['id']] == [added['conversationSessionID']], added
assert restored[2]['drafts'][sessions[0]['id']] == 'Keep this Personal draft.', restored

# A single click must work without opening a picker or scrolling the target into view.
run('fourth-space', [step('wait', seconds=1), step('spaceCreate', name='Sandbox', color='teal'), step('quit')])
spaces = json.loads((data / 'workspace.json').read_text())['spaces']
ids = {space['name']: space['id'].upper() for space in spaces}
order = ['Personal', 'Ideas', 'Studio', 'Sandbox', 'Personal']
steps = [step('wait', seconds=1), step('size', width=900, height=600), step('appearance', dark=False)]
for name in order:
    steps.extend([step('clickMarker', name='space-switch-' + ids[name]), step('spacesState')])
steps.extend([step('shot', path=str(root / 'four-spaces.png')), step('quit')])
direct = run('one-click', steps)
assert [state['selectedSpace'] for state in direct] == order, direct
assert [state['selectedProject'] for state in direct] == ['Studio', 'Studio', 'Research', '', 'Studio'], direct
assert direct[-1]['drafts'][sessions[0]['id']] == 'Keep this Personal draft.', direct

# Name and Return should be sufficient, even when the new row needs scrolling.
keyboard = run('keyboard-create', [
    step('wait', seconds=1), step('size', width=900, height=600),
    step('shortcut', key='n', option=True, exactMenu=True, menuTitle='New Space…'),
    step('assertMarker', name='space-editor'), step('key', code=53),
    step('assertMarker', name='space-editor', present=False),
    step('spaceCreate', name='Weekend', keyboard=True), step('spacesState'), step('quit'),
])
assert keyboard[0]['selectedSpace'] == 'Weekend' and keyboard[0]['selectedProject'] == '', keyboard
assert keyboard[0]['spaces'] == [space['name'] for space in spaces] + ['Weekend'], keyboard
print('Space creation by name and Return, menu cancellation, one-click switching, shortcut dragging, shared folders, drafts and restart passed. Diagnostics:', root)
