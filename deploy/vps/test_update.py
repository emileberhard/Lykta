import fcntl
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import sqlite3
import subprocess
import tempfile
import unittest
import urllib.error
from contextlib import closing
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

loader = importlib.machinery.SourceFileLoader('updater', str(Path(__file__).with_name('update')))
updater = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(updater)


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.previous = self.root / 'releases/0.17.0'
        self.previous.mkdir(parents=True)
        (self.root / 'current').symlink_to(self.previous)
        self.state = self.root / 'state'
        self.database = self.root / 'live.sqlite'
        self.admission = self.root / 'admission'
        self.admission.touch()
        self.admission.with_suffix('.waiting').touch()
        self.enterContext(patch.multiple(updater, ROOT=self.root, STATE=self.state, DATABASE=self.database))
        self.enterContext(patch.object(updater.os, 'umask'))
        self.enterContext(patch.object(updater, 'preflight'))
        digest = 'sha256:' + hashlib.sha256(b'binary').hexdigest()
        self.release = {'assets': [{'name': updater.ASSET, 'digest': digest}]}
        self.tags = ['0.17.0', '0.18.0']
        self.unpublished = 0
        self.requests = []
        self.enterContext(patch.object(updater, 'get', side_effect=self.respond))

        def fetch(url, destination, limit):
            destination.write_bytes(b'bundle' if url.endswith('.json') else b'binary')

        self.enterContext(patch.object(updater, 'fetch', side_effect=fetch))

    def respond(self, url):
        self.requests.append(url)
        if url.startswith(updater.RELEASES):
            return io.BytesIO(json.dumps(self.release).encode())
        if url.endswith('/info/refs?service=git-upload-pack'):
            return io.BytesIO(b''.join(f'003e{"0" * 40} refs/tags/{tag}\n0041{"1" * 40} refs/tags/{tag}^{{}}\n'.encode() for tag in self.tags))
        if self.unpublished > 0:
            self.unpublished -= 1
            raise urllib.error.HTTPError(url, 404, 'Not Found', {}, None)
        return io.BytesIO(b'bundle')

    def test_a_tag_without_its_binary_yet_is_awaited_with_the_update_lock_free(self):
        self.unpublished = 2

        def other_owner(_):
            with (self.state / 'update.lock').open('w') as lock:
                updater.claim(lock)

        with patch.object(updater.time, 'sleep', side_effect=other_owner) as sleep, patch.object(updater, 'install') as install:
            updater.main()
        self.assertEqual(sleep.call_count, 2)
        self.assertEqual(install.call_args.args[:2], ((0, 18, 0), '0.18.0'))

    def test_a_tag_that_never_publishes_ends_the_run_and_does_not_block_an_older_release(self):
        self.unpublished = updater.CHECKS
        with patch.object(updater.time, 'sleep') as sleep:
            self.assertIsNone(updater.latest())
        self.assertLess(sleep.call_count * updater.CHECK_INTERVAL, 180)
        self.tags, self.unpublished = ['0.17.0', '0.18.0', '0.19.0'], 1
        with patch.object(updater.time, 'sleep') as sleep:
            self.assertEqual(updater.latest()[1], '0.18.0')
        sleep.assert_not_called()

    def test_without_a_newer_tag_nothing_but_the_tag_list_is_requested(self):
        self.tags = ['0.9.0', '0.17.0', 'beta']
        self.assertIsNone(updater.latest())
        self.assertEqual(len(self.requests), 1)

    def test_busy_gateway_defers_without_switching_and_keeps_admitting(self):
        def another_request(_):
            with self.admission.open('rb') as other:
                fcntl.flock(other, fcntl.LOCK_SH | fcntl.LOCK_NB)

        with self.admission.open('rb') as work, patch.object(updater.time, 'monotonic', side_effect=[0, 1, 61]), \
                patch.object(updater.time, 'sleep', side_effect=another_request) as sleep, patch.object(updater.subprocess, 'run') as run:
            fcntl.flock(work, fcntl.LOCK_SH)
            with self.assertRaises(updater.Busy):
                updater.activate(self.previous, self.root / 'releases/0.18.0', 1)
            sleep.assert_called_once()
            run.assert_not_called()
        self.assertEqual((self.root / 'current').resolve(), self.previous.resolve())
        self.assertFalse((self.state / 'pending.json').exists())
        with updater.idle_gateway():
            with self.assertRaises(updater.Busy), updater.idle_gateway():
                self.fail('second owner acquired the fence')

    def test_failure_and_recovery_hold_the_fence_only_during_switches(self):
        self.state.mkdir()
        candidate = self.root / 'releases/0.18.0'
        candidate.mkdir()
        transitions = []

        def command(args, **options):
            with self.admission.open('rb') as work, self.assertRaises(BlockingIOError):
                fcntl.flock(work, fcntl.LOCK_SH | fcntl.LOCK_NB)
            transitions.append(args[1])
            if args[1] == 'stop':
                raise RuntimeError('interrupted rollback')

        def check(expected):
            with self.admission.open('rb') as work:
                fcntl.flock(work, fcntl.LOCK_SH | fcntl.LOCK_NB)
            return expected == self.previous.name

        with patch.object(updater, 'schema', return_value=1), patch.object(updater, 'wait_for', side_effect=check), \
                patch.object(updater.subprocess, 'run', side_effect=command), patch.object(updater, 'healthy', return_value=False):
            with self.assertRaisesRegex(RuntimeError, 'interrupted rollback'):
                updater.activate(self.previous, candidate, 1)
            self.assertTrue((self.state / 'pending.json').exists())
            updater.recover()
        self.assertEqual(transitions, ['restart', 'stop', 'restart'])
        self.assertEqual((self.root / 'current').resolve(), self.previous.resolve())
        self.assertFalse((self.state / 'pending.json').exists())

    def test_failed_attestation_keeps_running_binary_and_alerts(self):
        def reject(arguments, **options):
            if arguments[0].endswith('/verify') and options.get('check'):
                raise subprocess.CalledProcessError(1, arguments)

        with patch.object(updater.subprocess, 'run', side_effect=reject) as run:
            self.assertEqual(updater.run(), 1)
        self.assertEqual((self.root / 'current').resolve(), self.previous.resolve())
        self.assertEqual([Path(call.args[0][0]).name for call in run.call_args_list], ['verify', 'notify'])
        self.assertFalse((self.root / 'releases/0.18.0').exists())

    def test_failed_health_rolls_back_without_restoring_state(self):
        with closing(sqlite3.connect(self.database)) as db:
            db.execute('CREATE TABLE writes (id INTEGER)')

        def execute(arguments, **options):
            if arguments[1] == 'backup':
                self.assertEqual(options['env']['LYKTA_DATABASE'], str(self.database))
                with closing(sqlite3.connect(self.database)) as live, closing(sqlite3.connect(arguments[2])) as backup:
                    live.backup(backup)
                    live.execute('INSERT INTO writes VALUES (1)')
                    live.commit()

        with patch.object(updater, 'wait_for', side_effect=[False, True]), patch.object(updater.subprocess, 'run', side_effect=execute) as run:
            self.assertEqual(updater.run(), 1)
        self.assertEqual((self.root / 'current').resolve(), self.previous.resolve())
        with closing(sqlite3.connect(self.database)) as db:
            self.assertEqual(db.execute('SELECT id FROM writes').fetchall(), [(1,)])
        self.assertTrue((self.state / 'failed-0.18.0').exists())
        self.assertFalse((self.state / 'pending.json').exists())
        commands = [call.args[0] for call in run.call_args_list]
        self.assertEqual([command[1] for command in commands if command[0] == 'systemctl'], ['restart', 'stop', 'start'])


if __name__ == '__main__':
    unittest.main()
