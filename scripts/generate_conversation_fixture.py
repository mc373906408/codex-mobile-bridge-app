"""Export the pinned gateway's actual sync projection for shared UI fixtures."""
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
desktop = Path(os.environ.get('BRIDGE_DESKTOP_ROOT', root.parent / 'codex-mobile-bridge')).resolve()
fixture_file = root / 'test/fixtures/mobile_parity.json'
fixture = json.loads(fixture_file.read_text())
assert subprocess.check_output(['git', '-C', str(desktop), 'rev-parse', 'HEAD'], text=True).strip() == fixture['commit']
sys.path.insert(0, str(desktop))
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync

def export(rows, meta):
    turns = {}
    for row in rows:
        turn = turns.setdefault(row['turnId'], {'id': row['turnId'], 'messages': []})
        for key, field in [('turnStatus', 'status'), ('turnStartedAt', 'startedAt'), ('turnCompletedAt', 'completedAt'), ('turnCompletionKnown', 'completionKnown'), ('turnError', 'error')]:
            if key in row:
                turn[field] = row[key]
        turn['messages'].append({**row, 'id': row['key'], 'kind': row.get('kind', 'userMessage' if row['role'] == 'user' else 'agentMessage')})
    timeline = Timeline()
    timeline.update({**meta, 'sequence': 1, 'turns': list(turns.values())}, conversation=True)
    timeline.meta['syncSourceComplete'] = True
    recent = sync.read(timeline, 'recent')
    pages = {}
    for key, group in timeline.process_groups.items():
        requests = [('', {}), ('latest', {'after': 'latest'})]
        pages[key] = {}
        while requests:
            name, options = requests.pop(0)
            if name in pages[key]:
                continue
            page = pages[key][name] = sync.read(timeline, 'process', key=key, **options)
            for field, prefix in [('previous', 'before'), ('next', 'after')]:
                if page[field]:
                    requests.append((f'{prefix}:{page[field]}', {prefix: page[field]}))
    return {'recent': {**recent, 'files': []}, 'processes': pages,
            'keys': {row['key']: native['key'] for turn in turns.values() for row in turn['messages']
                     for native in timeline.rows if native['turnId'] == turn['id'] and native['text'].startswith(row['text'][:30]) and native['role'] == row['role']}}

base = fixture['timeline']
result = {'default': export(base['rows'], base['meta'])}
for name, state in fixture['chatStates'].items():
    result[name] = export([*base['rows'], *([state['row']] if state.get('row') else [])], {**base['meta'], **state.get('meta', {})})
long_rows = [base['rows'][0]]
long_rows.extend(dict(base['rows'][1], key='process' if n==0 else f'long-step-{n}', text=f'检查连接步骤 {n + 1}', output=f'connection {n + 1}: ready') for n in range(45))
long_rows.extend(base['rows'][2:])
result['long-process'] = export(long_rows, base['meta'])
fixture['sync'] = result
fixture['auth']['draftIdentity'] = 'c' * 64
fixture['auth']['sessionSync'] = {'version': 1, 'gatewayId': 'a' * 32, 'identity': 'b' * 64}
fixture_file.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + '\n')
print(f'Exported {len(result)} native sync states from {fixture["commit"][:8]}')
