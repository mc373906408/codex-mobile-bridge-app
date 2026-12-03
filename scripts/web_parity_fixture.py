"""Actual desktop HTTP handler with isolated files and synthetic coding clients.

No installed coding client is contacted. All writable state is below the
explicit temporary directory supplied by the FFI test.
"""
import argparse
import json
import os
from pathlib import Path
import shlex
import socket
import sys
import subprocess
import threading
import time


SID = '11111111-1111-4111-8111-111111111111'
PTY_INPUT = "printf 'PTY-%s\\n' '已读'; /bin/stty size\r"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--desktop', type=Path, required=True)
    parser.add_argument('--directory', type=Path, required=True)
    args = parser.parse_args()
    expected = json.loads((Path(__file__).resolve().parents[1] / 'toolchains.json').read_text())['gateway_http_commit']
    actual = subprocess.check_output(['git', '-C', str(args.desktop), 'rev-parse', 'HEAD'], text=True).strip()
    if actual != expected:
        raise RuntimeError(f'HTTP reference mismatch: expected {expected}, found {actual}')
    sys.path.insert(0, str(args.desktop.resolve()))
    from bridge.api.httpd import GatewayServer
    from bridge.app.service import Bridge, LiveSession
    from bridge.features.auth.auth import password_record
    from bridge.features.accounts.draft_identity import draft_identity
    from bridge.features.sessions.offline_delivery import DeliveryBlocked, admit, proof
    from bridge.features.sessions.history_transfer import HistoryTransfer
    from bridge.features.sessions.timeline import Timeline
    from bridge.features.sessions import sync as native_sync
    from bridge.features.network.updates import UpdateBroker
    from bridge.features.sessions.organization import organization
    from bridge.features.sessions.organization_commands import OrganizationCommands
    from bridge.features.terminals.manager import TerminalManager
    from bridge.features.workspace.workspace import operate
    from bridge.features.workspace.visualize import identifier, read_source

    root = args.directory.resolve()
    root.mkdir(parents=True, exist_ok=True)
    local_pty = os.name == 'posix'
    terminal_manager = TerminalManager()
    if local_pty:
        from bridge.platforms.posix import terminal as posix_terminal
        terminal_home = root / 'terminal-home'
        terminal_home.mkdir()
        shell = root / 'fixture-shell'
        shell.write_text(f'#!/bin/sh\nunset ENV BASH_ENV\nexport HOME={shlex.quote(str(terminal_home))}\nexport PS1="fixture> "\nexec /bin/sh -i\n', encoding='utf-8')
        shell.chmod(0o700)
        posix_terminal.default_shell = lambda: str(shell)
    project = root / 'project'
    project.mkdir(exist_ok=True)
    (project / 'hello.txt').write_text('Hello 世界\nline two\n', encoding='utf-8', newline='')
    (project / 'large.bin').write_bytes(bytes(range(256)) * (20_000))
    (project / 'folder').mkdir(exist_ok=True)
    (project / 'folder' / '中文.txt').write_text('内容', encoding='utf-8')
    chart = project / 'chart.html'
    chart.write_text('<button>Contract chart</button>', encoding='utf-8')
    host_file = root / 'host-only.txt'
    host_file.write_text('Authorized host file\n', encoding='utf-8')
    def git(*fields):
        subprocess.run(['git', *fields], cwd=project, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    git('-c', 'init.templateDir=', 'init', '-b', 'fixture-main')
    for key, value in [('user.name', 'Fixture'), ('user.email', 'fixture@example.invalid'), ('commit.gpgsign', 'false'), ('core.hooksPath', str(root / 'no-hooks')), ('core.autocrlf', 'false')]:
        git('config', '--local', key, value)
    git('add', '.')
    git('commit', '-m', 'Fixture baseline')
    calls = []
    delivery_calls = []
    approval_calls = []
    receipts = {}
    (root / 'account-state.txt').write_text('account-one', encoding='utf-8')
    def coding_identity():
        return draft_identity('fixture', (root / 'account-state.txt').read_text(encoding='utf-8'))
    queue_ids = [f'22222222-2222-4222-8222-{index:012d}' for index in range(1, 4)]
    queue_bridge = Bridge.__new__(Bridge)
    queue_bridge.host = 'local'
    queue_bridge.accounts = None
    queue_bridge.question_skips = None
    queue_bridge.lock = threading.RLock()
    queue_bridge.submit_lock = threading.Lock()
    queue_bridge.goal_lock = threading.RLock()
    queue_bridge.live = {SID: LiveSession(SID)}
    queue_bridge.goal_commands = {}
    queue_bridge.ledger_path = root / 'queue-submissions.json'
    queue_bridge.submissions = {
        SID + ':' + key: {'text': f'Queued message {index + 1}', 'status': 'queued',
                         'mode': 'queue', 'at': index, 'workMode': 'plan',
                         'attachments': [{'uploadId': SID}], 'attachmentNames': ['original.txt'],
                         'skills': [{'name': 'fixture-skill', 'path': '/synthetic/skill'}]}
        for index, key in enumerate(queue_ids[:2])
    }
    queue_bridge._management_identity = lambda *args, **kwargs: coding_identity()
    queue_bridge.codex_home = root / 'queue-codex'
    queue_bridge.codex_home.mkdir()
    queue_bridge.live[SID].origin_verified = True
    (queue_bridge.codex_home / '.codex-global-state.json').write_text(json.dumps({
        'queued-follow-ups': {SID: [{'id': queue_ids[2], 'text': 'Native read-only queue'}]}
    }), encoding='utf-8')
    queue_bridge._save_ledger()
    native_membership = {'id': SID, 'cwd': str(project), 'modelProvider': 'fixture',
                         'projectId': None, 'section': None}
    def sidebar_rpc(method, params):
        if method == 'thread/read': return {'thread': dict(native_membership)}
        if method in ('project/list', 'threadSection/list'):
            return {'data': [{'id': 'fixture-choice', 'name': 'Fixture sidebar'}], 'nextCursor': None}
        with (root / 'organization-calls.jsonl').open('a') as output:
            output.write(json.dumps({'method': method, **params}) + '\n')
        if method == 'thread/metadata/update':
            native_membership['projectId'] = params['projectId'] or None
        elif method == 'thread/section/move':
            native_membership['section'] = {'id': params['sectionId']} if params['sectionId'] else None
        else: raise AssertionError(method)
        return {}
    def save_sidebar(path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value), encoding='utf-8')
    sidebar_commands = OrganizationCommands(root / 'sidebar', save_sidebar)
    class Accounts:
        def public(self):
            current = (root / 'account-state.txt').read_text(encoding='utf-8')
            return {'managementRevision': current, 'activeId': current, 'accounts': []}
    class AccountQuota:
        def read(self, refresh=False):
            return {'visible': True, 'accountKey': coding_identity(), 'fixtureRefresh': refresh,
                    'limits': [{'id': 'codex', 'windows': [{'window': '5h', 'remainingPercent': 0}]}]}
    class SyntheticBridge:
        def organization(self, identifier, change=None):
            read = lambda: organization(sidebar_rpc, identifier, expected_cwd=str(project))
            if change is None: return read()
            result = sidebar_commands.perform(identifier, change, read,
                lambda mutation: organization(sidebar_rpc, identifier, mutation, expected_cwd=str(project)))
            if (root / 'organization-unconfirmed').exists():
                return {'available': True, 'accepted': True, 'status': 'submitted'}
            return result
        def send(self, identifier, text, submission_id, mode='send', skills=None, **options):
            if identifier != SID: raise ValueError('Unknown synthetic session')
            with queue_bridge.submit_lock:
                queue_bridge.submissions[identifier + ':' + submission_id] = {
                    'text': text, 'mode': mode, 'status': 'queued', 'at': time.time(),
                    'skills': skills or [], 'attachments': options.get('attachments') or []}
                queue_bridge._save_ledger()
            if (root / 'queue-send-drop').exists(): raise socket.timeout()
            return {'id': submission_id, 'status': 'queued'}
        def message_management(self, identifier, receipt_ids=()):
            return queue_bridge.message_management(identifier, receipt_ids)
        def manage_messages(self, identifier, body):
            # The production queue implementation owns validation, locking and
            # durable receipts. Only its coding-client state is synthetic.
            trace = root / 'queue-calls.json'
            previous = json.loads(trace.read_text()) if trace.exists() else []
            trace.write_text(json.dumps([*previous, body]), encoding='utf-8')
            result = queue_bridge.manage_messages(identifier, body)
            if (root / 'queue-drop-reply').exists():
                raise socket.timeout()
            return result
        accounts = Accounts()
        account = AccountQuota()
        host_errors = []
        hosts = type('Hosts', (), {'hosts': lambda self: {}})()
        closed = threading.Event()
        host = 'local'
        local = True
        store = {SID: {'cwd': str(project)}}
        terminals = terminal_manager
        def for_host(self, host):
            if host != 'local': raise KeyError(host)
            return self
        def activity(self, identifiers):
            assert identifiers == [SID]
            return [{'id': SID, 'host': 'local', 'connected': True,
                     'status': 'active', 'turnId': 'fixture-turn', 'turnStatus': 'inProgress'}]
        def sync_watch_source(self, identifier):
            if identifier != SID: raise KeyError(identifier)
            return lambda: (root / 'conversation-sync.json').read_text(), None, .05
        def timeline_read(self, identifier, mode=None, **kwargs):
            if identifier != SID: raise KeyError(identifier)
            if (root / 'deny-history').exists(): raise PermissionError('Synthetic history access revoked')
            if kwargs.get('sync_mode') and (root / 'conversation-sync.json').exists():
                config = json.loads((root / 'conversation-sync.json').read_text())
                native_mode = kwargs.pop('sync_mode')
                trace = root / 'sync-calls.jsonl'
                with trace.open('a') as output:
                    output.write(json.dumps({'mode': native_mode, **kwargs}) + '\n')
                timeline = Timeline()
                turns = [{'id': f'sync-turn-{n}', 'status': 'completed', 'startedAt': 1795514400000,
                          'completedAt': 1795514401000, 'messages': [
                              {'id': f'question-{n}', 'role': 'user', 'kind': 'userMessage', 'text': f'Question {n}'},
                              {'id': f'answer-{n}', 'role': 'assistant', 'kind': 'agentMessage', 'phase': 'final_answer', 'text': f'Answer {n}'}]}
                         for n in range(30)]
                turns[-1]['messages'][1:1] = [{'id': f'step-{n}', 'role': 'activity', 'kind': 'commandExecution',
                                             'text': f'Native process {n}', 'output': '完整😀内容 ' * 1200 if n == 0 else 'ok'} for n in range(45)]
                turns[-1]['status'] = config.get('status', 'completed')
                turns[-1]['messages'][-1]['text'] = config.get('answer', 'Answer 29')
                if config.get('remove'):
                    turns[0]['messages'].pop()
                meta = {'id': SID, 'host': 'local', 'title': 'Sync contract', 'cwd': str(project),
                        'status': 'idle', 'connected': True, 'draftAccountIdentity': coding_identity(),
                        'access': {'canSend': True}, 'sequence': config.get('sequence', 1), 'historyComplete': True}
                timeline.update({**meta, 'turns': turns}, conversation=True)
                timeline.meta['syncSourceComplete'] = True
                return native_sync.read(timeline, native_mode, **kwargs)
            if kwargs.get('sync_mode'):
                # Exercise the explicit legacy endpoint fallback, never a
                # successful but malformed sync response.
                raise KeyError('Legacy fixture has no sync endpoint')
            read_fixture = root / 'read-pages-fixture.json'
            read_config = json.loads(read_fixture.read_text()) if read_fixture.exists() else None
            if mode == 'detail':
                text = '完整😀内容 ' * 12_000 if read_config is not None else '完整内容 ' * 12_000
                offset = kwargs['offset']; end = min(offset + 4096, len(text))
                return {'key': kwargs['cursor'].split('.', 1)[1], 'version': (read_config or {}).get('version', 'v1'), 'offset': offset,
                        'text': text[offset:end], 'next': end if end < len(text) else None}
            if read_config is not None:
                epoch = read_config.get('epoch', 'read-pages')
                before = kwargs.get('before')
                end = int(before.rsplit('-', 1)[1]) if before else 90
                start = max(0, end - 40)
                rows = [{'key': f'read-{n}', 'role': 'user', 'text': f'Read message {n}',
                         'version': read_config.get('version', 'v1'), 'turnId': f'read-turn-{n}',
                         'timestamp': '2026-11-24T10:00:00Z'} for n in range(start, end)]
                if end == 90:
                    rows[-1].update(role='assistant', text='Summary', truncated=True)
                response = {'epoch': epoch, 'sequence': 1, 'rows': rows,
                            'before': f'{epoch}.read-{start}' if start else None, 'hasMore': start > 0,
                            'meta': {'id': SID, 'host': 'local', 'title': 'Read page contract',
                                     'cwd': str(project), 'status': 'idle', 'connected': True,
                                     'draftAccountIdentity': coding_identity()}}
                if before and (root / 'read-page-wait').exists():
                    (root / 'read-page-arrived').touch()
                    deadline = time.monotonic() + 10
                    while (root / 'read-page-wait').exists() and time.monotonic() < deadline:
                        time.sleep(.01)
                return response
            saved_boundary = (root / 'archive-live-boundary').exists()
            cache_fixture = (root / 'automatic-cache-fixture').exists()
            kind = root / 'approval-kind'
            approval = kind.read_text(encoding='utf-8') if kind.exists() else ''
            requests = []
            if approval == 'plan':
                requests = [{'id': 17, 'method': 'item/plan/requestImplementation', 'supported': True,
                             'params': {'planContent': 'Check the synthetic example.'}}]
            elif approval == 'questions':
                requests = [{'id': 18, 'method': 'bridge/requestUserInputAsync', 'supported': True,
                             'params': {'questions': [{'id': 'scope', 'question': 'Which example?'}]}}]
            rows = ([{'key': 'recent-archive-message', 'order': 3, 'role': 'user', 'text': 'Keep this turn',
                      'version': 'third-v1', 'turnId': 'second-turn'}] if saved_boundary else
                    [{'key': 'row', 'role': 'assistant', 'text': 'Complete content', 'version': 'v1'}])
            if cache_fixture:
                rows = [
                    {'key': 'cache-user', 'role': 'user', 'text': 'Saved by ordinary reading',
                     'version': 'v1', 'turnId': 'cache-old', 'timestamp': '2026-11-24T10:00:00+00:00'},
                    {'key': 'cache-answer', 'role': 'assistant', 'text': 'Only display data',
                     'version': 'v1', 'turnId': 'cache-old', 'forkable': True,
                     'attachments': [{'uploadId': '00000000-0000-4000-8000-000000000003'}]},
                    {'key': 'cache-keep', 'role': 'user', 'text': 'Keep another day', 'version': 'v1',
                     'turnId': 'cache-new', 'timestamp': '2026-11-25T10:00:00Z'},
                    {'key': 'cache-undated', 'role': 'assistant', 'text': 'No native date', 'version': 'v1'},
                ]
            return {'epoch': 'native-fixture', 'sequence': 1, 'rows': rows,
                'before': 'native-fixture.recent-archive-message' if saved_boundary else None,
                'hasMore': saved_boundary, 'meta': {'id': SID, 'host': 'local',
                'title': 'Native contract', 'cwd': str(project), 'status': 'idle', 'connected': True,
                'draftAccountIdentity': coding_identity(), 'requests': requests,
                'access': {'canSend': True, 'canApprove': True, 'canChangeModel': True}}}
        def respond(self, identifier, request_id, response):
            if identifier != SID or request_id not in (17, 18): raise ValueError('Unknown synthetic approval')
            approval_calls.append({'requestId': request_id, 'response': response})
            (root / 'approval-calls.json').write_text(json.dumps(approval_calls), encoding='utf-8')
            if request_id == 17: return {'status': 'submitted'}
            return {'status': 'accepted'}
        def offline_delivery(self, session, request_id, account, body=None):
            assert session == SID
            current = coding_identity()
            ready = not (root / 'offline-busy').exists()
            if body is None:
                status = receipts.get((account, request_id), 'notFound')
                if (root / 'delivery-hide-receipt').exists():
                    status = 'notFound'
                return proof(current, account, ready=ready, status=status)
            delivery_calls.append({'id': request_id, 'account': account, 'body': body})
            (root / 'delivery-calls.json').write_text(json.dumps(delivery_calls), encoding='utf-8')
            admit(current, account, ready)
            if (root / 'delivery-wait').exists():
                raise DeliveryBlocked('Wait for the original turn', wait=True)
            if (root / 'delivery-reject').exists():
                raise DeliveryBlocked('Attachment no longer exists')
            receipts[(account, request_id)] = 'accepted'
            if (root / 'delivery-drop').exists():
                raise socket.timeout()
            return {'id': request_id, 'status': 'accepted'}
        def workspace(self, identifier, action, body):
            if identifier != SID: raise KeyError(identifier)
            # Use the reference's real host_operation, but keep this fixture's
            # reads confined to its explicit temporary directory.
            if body.get('scope') == 'host':
                target = Path(body.get('path') or project)
                if not target.is_absolute(): target = project / target
                if not target.resolve().is_relative_to(root):
                    raise PermissionError('Outside synthetic host root')
            return operate(project, action, body)
        def visualization(self, session, digest):
            if session != SID or digest != identifier(str(chart)):
                raise KeyError(digest)
            return read_source(str(chart), str(project), str(root / 'codex'))
        def terminal(self, identifier, owner, action, body):
            if identifier != SID or action not in {'info', 'open', 'input', 'resize', 'poll', 'complete', 'close'}:
                raise ValueError('Unsupported synthetic terminal action')
            if action == 'input' and body.get('data') != PTY_INPUT:
                raise ValueError('Terminal input is not part of the fixture')
            calls.append({'terminal': action, 'body': body})
            if local_pty:
                return Bridge.terminal(self, identifier, owner, action, body)
            if action == 'complete':
                return {'replaceStart': 4, 'replaceEnd': 6,
                        'candidates': [{'label': 'folder/', 'insertText': 'folder/'}]}
            if action == 'resize': return {'resized': True}
            if action == 'input': return {'accepted': True}
            if action == 'close': return {'closed': True}
            if action == 'info': return {'cwd': str(project), 'mode': 'pty'}
            return {'running': True, 'cursor': 0, 'output': ''}
        def side_chat(self, identifier, owner, action, body):
            calls.append({'side_chat': action, 'body': body})
            return {'chats': []} if action == 'list' else {'id': SID, 'host': 'local'}
        def projects(self, **kwargs):
            if (root / 'delay-projects').exists():
                (root / 'reading-projects').touch()
                time.sleep(.4)
            return [{'key': 'project', 'name': 'Fixture', 'cwd': str(project), 'host': 'local', 'type': 'cli', 'environment': 'cli|local'}]
        def project_environments(self):
            return [{'key': 'cli|local', 'host': 'local', 'type': 'cli', 'name': 'Synthetic CLI'}]
        def catalog(self, identifier, **kwargs):
            if identifier != SID: raise KeyError(identifier)
            if (root / 'inspection-wait').exists():
                (root / 'inspection-arrived').touch()
                deadline = time.monotonic() + 10
                while (root / 'inspection-wait').exists() and time.monotonic() < deadline:
                    time.sleep(.01)
            return {'models': [{'id': 'fixture-model', 'name': 'Saved fixture model'}],
                    'cache': {'updatedAt': 1795564925}}
        def creation_models(self, project=None, **kwargs):
            return {'models': [{'id': 'fixture', 'isDefault': True, 'efforts': ['high'], 'defaultEffort': 'high'}], 'cache': {'identity': 'fixture-models'}}
        def create_chat(self, project, title, request, **kwargs):
            calls.append({'create': kwargs})
            return {'id': SID, 'host': 'local', 'status': 'accepted'}
        def project_directories(self, host, path, hidden, name, identity):
            return {'path': str(project), 'parent': None, 'roots': [], 'directories': []}
        def register_project(self, path, create, host, **kwargs):
            assert Path(path).resolve() == project
            assert create is False and host == 'local'
            (root / 'registered').write_text(str(len([c for c in calls if 'register' in c]) + 1), encoding='utf-8')
            calls.append({'register': path})
            return self.projects()[0]

    config = {'auth': {'mode': 'password', 'username': 'fixture', **password_record('fixture-only')}, 'origins': []}
    server = GatewayServer(('127.0.0.1', 0), SyntheticBridge(), config, args.desktop / 'web')
    class ObservedUpdates(UpdateBroker):
        """Observe the production broker without replacing its SSE lifecycle."""
        def __init__(self):
            super().__init__()
            self.acquired = self.released = 0
            self.specs = []
        def save(self):
            path = root / 'event-subscriptions.json'
            pending = path.with_suffix('.pending')
            pending.write_text(json.dumps({'acquired': self.acquired, 'released': self.released,
                'active': self.count, 'sources': len(self.sources), 'specs': self.specs}), encoding='utf-8')
            pending.replace(path)
        def acquire(self, specs, factory, listener, *, owner=None):
            sources = super().acquire(specs, factory, listener, owner=owner)
            with self.lock:
                self.acquired += 1
                self.specs.append(specs)
                self.save()
            return sources
        def release(self, sources, listener):
            super().release(sources, listener)
            with self.lock:
                self.released += 1
                self.save()
    server.updates = ObservedUpdates()
    class SyntheticClients:
        def navigation_clients(self): return ['codex', 'antigravity']
        def clients_status(self): return {'clients': [
            {'id': provider, 'family': provider, 'enabled': True, 'connected': True}
            for provider in self.navigation_clients()]}
        def require_enabled(self, provider):
            if provider not in self.navigation_clients(): raise ValueError('Unknown synthetic client')
        def list_with_activity(self, provider):
            assert provider == 'antigravity'
            return {'connected': True, 'sessions': [self.call(provider, 'detail', 'ag-fixture')['session']]}
        def history_sync(self, provider, sid, mode, options):
            detail = self.call(provider, 'detail', sid)
            timeline = Timeline()
            messages = [dict(row, kind='agentMessage', phase='final_answer') for row in detail['messages']]
            timeline.update({**detail['session'], 'sequence': 1, 'historyComplete': True,
                             'turns': [{'id': 'ag-turn', 'status': 'completed', 'messages': messages}]}, conversation=True)
            timeline.meta['syncSourceComplete'] = True
            result = native_sync.read(timeline, mode, **options)
            if mode in ('watch', 'body', 'process'):
                return result
            return {**{key: value for key, value in detail.items() if key not in ('messages', 'history')}, **result}
        def call(self, provider, action, sid=None, body=None):
            assert provider == 'antigravity' and sid in (None, 'ag-fixture')
            if action == 'detail':
                readonly = (root / 'antigravity-readonly').exists()
                return {'connected': True, 'readOnly': readonly,
                        'draftAccountIdentity': 'ag-account-one',
                        'session': {'id': 'ag-fixture', 'host': 'local', 'title': 'Antigravity contract',
                            'cwd': str(project), 'backend': 'antigravity', 'surfaceDirKey': 'app',
                            'connectionState': 'ready', 'status': 'idle'},
                        'capabilities': {'send': True, 'stop': True, 'respond': False,
                            'models': False, 'attachments': False,
                            'revert': not readonly and not (root / 'antigravity-no-revert').exists()},
                        'messages': [{'id': 'ag-answer', 'role': 'assistant', 'text': 'Native AG answer'}],
                        'history': {'before': None, 'hasMore': False}}
            if action in ('send', 'revert'):
                calls.append({'provider': provider, 'action': action, 'sessionId': sid, 'body': body})
                (root / 'antigravity-calls.json').write_text(json.dumps(calls), encoding='utf-8')
                if action == 'revert':
                    if not (body['stepIndex'] == 2 and body['messageId'] == 'a' * 64):
                        raise ValueError('The synthetic native message changed')
                    if (root / 'antigravity-revert-drop').exists():
                        raise socket.timeout()
                return {'status': 'accepted', 'id': body['id']}
            raise ValueError('Unsupported synthetic Antigravity action')
        def close(self): pass
    server.desktop_sessions = SyntheticClients()
    class SyntheticHistorySources:
        def inventory(self):
            return ([{'id': 'c' * 64, 'sessionId': SID, 'client': 'codex', 'entry': 'local',
                      'host': 'local', 'title': 'Saved synthetic history', 'updatedAt': 1764036000000,
                      'cacheSessionId': json.dumps(['codex', 'local', SID], separators=(',', ':'))}], [])
        def pin_local(self, session):
            self.authorize(session)
            return {}
        def authorize(self, session):
            assert session['sessionId'] == SID and session['client'] == 'codex' and session['host'] == 'local'
        def records(self, session, snapshot):
            self.authorize(session)
            if not (root / 'omit-earlier-archive-turn').exists():
                long_text = '完整 🧪 记录\n' * 800
                first = {'key': 'archive-first', 'order': 1, 'role': 'user', 'text': 'Offline question',
                         'version': 'first-v1', 'turnId': 'archive-turn'}
                yield first, 1764036000000, [], []
                document = {'uploadId': '22222222-2222-4222-8222-222222222222', 'name': 'large.bin', 'type': 'file'}
                answer = {'key': 'archive-answer', 'order': 2, 'role': 'assistant', 'text': 'Preview text',
                          'version': 'answer-v1', 'turnId': 'archive-turn', 'truncated': True,
                          'attachments': [document], 'turnStatus': 'completed', 'phase': 'final_answer'}
                parts = [{'offset': 0, 'text': long_text[:200], 'next': 200},
                         {'offset': 200, 'text': long_text[200:], 'next': None}]
                yield answer, 1764036000000, parts, [(document, {**document, 'path': project / 'large.bin'})]
            yield {'key': 'recent-archive-message', 'order': 3, 'role': 'user', 'text': 'Keep this turn',
                   'version': 'third-v1', 'turnId': 'second-turn'}, 1764122400000, [], []
    class SyntheticHistoryTransfer(HistoryTransfer):
        def content(self, owner, transfer, item, offset, length):
            target = root / 'history-content-count'
            count = int(target.read_text(encoding='utf-8')) if target.exists() else 0
            target.write_text(str(count + 1), encoding='utf-8')
            descriptor, checksum, data = super().content(owner, transfer, item, offset, length)
            if (root / 'bad-history-chunk').exists():
                data = bytes([data[0] ^ 1]) + data[1:]
            return descriptor, checksum, data
    server.history_transfer = SyntheticHistoryTransfer(root, SyntheticHistorySources())
    class SyntheticUploads:
        def resolve(self, provider, sid, attachments, **kwargs):
            assert provider == 'antigravity' and sid == 'ag-fixture' and attachments == []
            return [], []
    server.desktop_uploads = SyntheticUploads()
    mobile = type('Mobile', (), {'checkpoint': lambda self: {'streamId': 'fixture', 'cursor': 0}})()
    server.notifications = type('Notifications', (), {'lock': threading.RLock(), 'data_dir': root, 'mobile': mobile})()
    server.transfer_directory = root
    origin = f'http://127.0.0.1:{server.server_address[1]}'
    server.origins.add(origin); server.hosts.add(origin.removeprefix('http://'))
    thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
    print(json.dumps({'origin': origin, 'session': SID, 'project': str(project),
                      'hostFile': str(host_file), 'visualization': identifier(str(chart)),
                      'localPty': local_pty}), flush=True)
    try:
        for line in sys.stdin:
            if line.strip() == 'stop': break
    finally:
        server.shutdown(); server.server_close()
        terminal_manager.close()
        (root / 'calls.json').write_text(json.dumps(calls), encoding='utf-8')


if __name__ == '__main__':
    main()
