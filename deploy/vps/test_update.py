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
from contextlib import closing
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

loader = importlib.machinery.SourceFileLoader('updater', str(Path(__file__).with_name('update')))
updater = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(updater)


class ReleaseListTests(unittest.TestCase):
    def test_finds_the_newest_release_behind_a_full_page(self):
        assets = [{'name': updater.ASSET}, {'name': updater.ASSET + '.sigstore.json'}]
        published = [{'tag_name': f'0.1.{patch}', 'draft': False, 'assets': assets} for patch in range(100)]
        published.append({'tag_name': '0.2.0', 'draft': False, 'assets': assets})

        def answer(request, timeout):
            query = parse_qs(urlsplit(request.full_url).query)
            size, page = int(query['per_page'][0]), int(query['page'][0])
            return io.BytesIO(json.dumps(published[size * (page - 1):size * page]).encode())

        with patch.object(updater.urllib.request, 'urlopen', side_effect=answer):
            self.assertEqual(updater.latest()[1], '0.2.0')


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
        candidate = ((0, 18, 0), '0.18.0', {updater.ASSET: {'digest': digest}})
        self.enterContext(patch.object(updater, 'latest', return_value=candidate))

        def fetch(url, destination, limit):
            destination.write_bytes(b'bundle' if url.endswith('.json') else b'binary')

        self.enterContext(patch.object(updater, 'fetch', side_effect=fetch))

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
