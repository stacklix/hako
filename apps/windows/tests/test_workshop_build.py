import importlib.util
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1] / 'scripts'
sys.path.insert(0, str(SCRIPTS))
import workshop_build_sessions as sessions

spec = importlib.util.spec_from_file_location('workshop_build', SCRIPTS / 'workshop-build.py')
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


def queue(ready=True):
    return dict(canBuild=ready, running=[], queued=[] if ready else [dict(threadId='next')], waiting=[], paused=[], unknown=[])


class SessionAuditTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name)
        self.history = sqlite3.connect(self.home / 'thread_history_5.sqlite')
        self.history.execute('create table thread_turns(thread_id text,status text,completed_at text)')
        self.state = sqlite3.connect(self.home / 'state_9.sqlite')
        self.state.execute('create table threads(id text,cwd text,source text,thread_source text)')
        self.locks = {}

    def tearDown(self):
        self.history.close()
        self.state.close()
        self.temp.cleanup()

    def add(self, thread, cwd='same', lock='held', source='cli', status='inProgress'):
        self.history.execute('insert into thread_turns values(?,?,null)', (thread, status))
        self.history.commit()
        self.state.execute('insert into threads values(?,?,?,?)', (thread, cwd, source, ''))
        self.state.commit()
        self.locks[thread] = lock

    def audit(self, excluded=None, live=None):
        return sessions.audit(self.home, 'same', excluded, live or queue(), identify=lambda path: path,
                              read_lock=lambda path: self.locks[path.stem])

    def test_queue_blocks_even_without_other_codex_turns(self):
        self.assertFalse(self.audit(live=queue(False))['maySubmit'])

    def test_external_held_lock_is_unknown_until_reliably_classified(self):
        self.add('other')
        result = self.audit()
        self.assertFalse(result['maySubmit'])
        self.assertEqual(len(result['unknown']), 1)
        live = queue()
        live['waiting'] = [dict(threadId='other')]
        self.assertTrue(self.audit(live=live)['maySubmit'])

    def test_running_managed_turn_blocks(self):
        self.add('active')
        live = queue(False)
        live['running'] = [dict(threadId='active')]
        self.assertEqual(self.audit(live=live)['running'], ['active'])

    def test_exclude_current_only_and_ignore_finished_stale_internal_and_other_projects(self):
        self.add('current')
        self.add('stale', lock='not-held')
        self.add('finished', status='completed')
        self.add('internal', source='{"subagent":{}}')
        self.add('unrelated', cwd='other')
        self.assertTrue(self.audit('current')['maySubmit'])
        self.assertFalse(self.audit()['maySubmit'])

    def test_lock_error_and_missing_metadata_are_unknown(self):
        self.add('denied', lock='unknown-open-5')
        self.history.execute("insert into thread_turns values('missing','inProgress',null)")
        self.history.commit()
        self.assertEqual(len(self.audit()['unknown']), 2)

    def test_missing_database_and_newer_unsupported_schema_do_not_mean_idle(self):
        (self.home / 'thread_history_10.sqlite').touch()
        self.assertFalse(self.audit()['maySubmit'])
        (self.home / 'thread_history_10.sqlite').unlink()
        self.state.close()
        (self.home / 'state_9.sqlite').rename(self.home / 'state-unavailable.sqlite')
        self.assertFalse(self.audit()['maySubmit'])

    @unittest.skipUnless(os.name == 'nt', 'Windows byte locks')
    def test_real_writer_lock_is_checked_and_missing_files_are_not_created(self):
        import msvcrt
        missing = self.home / 'missing-directory/thread.lock'
        self.assertEqual(sessions.writer_lock(missing), 'not-held')
        self.assertFalse(missing.exists())
        lock = self.home / 'writer.lock'
        lock.write_bytes(b'0')
        with lock.open('r+b') as stream:
            msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            self.assertEqual(sessions.writer_lock(lock), 'held')
            stream.seek(0)
            msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
        self.assertEqual(sessions.writer_lock(lock), 'not-held')


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        (self.root / 'apps/ios/scripts').mkdir(parents=True)
        (self.root / 'apps/ios/scripts/build-number.py').touch()
        self.project = self.root / 'App.xcodeproj'
        self.project.mkdir()
        self.args = SimpleNamespace(project=str(self.project), agent='Agent', xkode='xkode',
                                    arguments=['--target', 'App', '--configuration', 'Release', '--optimization', 'none'])
        self.attempt_path = self.root / 'request.json'
        self.attempt = dict(request=dict(project=str(self.root), buildKey=str(self.project), target='App'),
                            summary='图片间距缩小；执行计划吸顶', excludedThreadId='current')
        build.save(self.attempt_path, self.attempt)
        self.calls = []

    def tearDown(self):
        self.temp.cleanup()

    def invoke(self, queues=None, active=False, receipt=None, after_inspect=None, immediate=False):
        if immediate:
            self.attempt['request']['immediate'] = True
            build.save(self.attempt_path, self.attempt)
        snapshots = iter(queues or [queue(), queue()])

        def run_json(command, timeout=60):
            self.calls.append(command)
            if command[1:3] == ['tasks', 'list']:
                return dict(tasks=[dict(id='existing', state='running', application=dict(project=str(self.project)))] if active else [])
            if after_inspect:
                after_inspect()
            return dict(build_ready=True, config=dict(debug_information=False, debug_information_format=''))

        def run(command, **kwargs):
            self.calls.append(command)
            return SimpleNamespace(returncode=0, stdout=json.dumps(receipt if receipt is not None else dict(id='accepted')), stderr='')

        with patch.dict(os.environ, HAKO_BUILD_ATTEMPT=str(self.attempt_path), HAKO_BUILD_PROFILE='fixture'), \
                patch.object(build, 'identity', return_value=str(self.root)), \
                patch.object(build, 'queue_read', side_effect=lambda *args: next(snapshots)), \
                patch.object(build, 'audit', side_effect=lambda *args: dict(maySubmit=args[3]['canBuild'])), \
                patch.object(build, 'run_json', side_effect=run_json), \
                patch.object(build.subprocess, 'run', side_effect=run):
            return build.submit(self.args)

    def submissions(self):
        return [command for command in self.calls if command[1:3] == ['tasks', 'submit']]

    def test_queued_messages_defer_before_build_preparation(self):
        self.assertEqual(self.invoke([queue(False)]), 75)
        self.assertEqual(self.calls, [])

    def test_new_queue_message_during_preparation_prevents_submission(self):
        self.assertEqual(self.invoke([queue(), queue(False)]), 75)
        self.assertFalse(self.submissions())

    def test_existing_xkode_build_prevents_duplicate(self):
        self.assertEqual(self.invoke(active=True), 75)
        self.assertFalse(self.submissions())

    def test_one_submission_with_combined_summary_and_receipt(self):
        self.assertEqual(self.invoke(), 0)
        self.assertEqual(len(self.submissions()), 1)
        self.assertIn(self.attempt['summary'], self.submissions()[0])
        self.assertEqual(json.loads((self.root / 'xkode-receipt.json').read_text())['id'], 'accepted')
        self.assertTrue((self.root / 'final-session-check.json').is_file())

    def test_success_without_task_id_is_uncertain(self):
        self.assertEqual(self.invoke(receipt=dict(state='queued')), 76)
        self.assertEqual(len(self.submissions()), 1)

    def test_explicit_immediate_authorization_bypasses_workshop_gate(self):
        self.assertEqual(self.invoke([queue(False), queue(False)], immediate=True), 0)

    def test_submission_lock_is_exclusive(self):
        with build.submission_lock(self.root / 'test.lock') as first:
            self.assertTrue(first)
            with build.submission_lock(self.root / 'test.lock') as second:
                self.assertFalse(second)

    def test_arguments_cannot_override_target_path_summary_or_fast_build_policy(self):
        for arguments in (['--summary', 'override'], ['--project', 'other'], ['--configuration', 'Debug']):
            with self.assertRaises(ValueError):
                build.validate_arguments(arguments)


if __name__ == '__main__':
    unittest.main()
