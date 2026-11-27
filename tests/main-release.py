import contextlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

source = Path(os.environ.get('MAIN_RELEASE_SCRIPT', Path(__file__).resolve().parents[1]/'scripts/main-release.py'))
spec = importlib.util.spec_from_file_location('release', source)
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)


class MainRelease(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.root = root
        self.state = root/'state'
        self.state.mkdir()
        self.enter = contextlib.ExitStack()
        self.addCleanup(self.enter.close)
        for key, value in dict(CACHE=root, STATE=self.state, PROFILE=root/'profile', HOLD=root/'hold').items():
            self.enter.enter_context(patch.object(r, key, value))
        git = shutil.which('git')
        self.repo = root/'upstream'
        subprocess.run([git, 'init', '-q', '-b', 'main', self.repo], check=True)
        self.old = self.commit('first')
        self.source = root/'source'
        subprocess.run([git, 'clone', '-q', '--no-local', self.repo, self.source], check=True)
        self.tip = self.commit('second')
        self.base = root/'base'
        self.ref = self.source/'.git/refs/heads/publication-base'
        for path in [self.base, self.ref]:
            path.write_text(self.old+'\n')
        self.db = root/'store.sqlite'
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            db.execute('CREATE TABLE publication_owner_reservation (id INTEGER)')
        # Exercise the real ext transport, separate SSH process and Git, with
        # Git's own upload-pack process standing in for GitHub in the fixture.
        ssh = root/'ssh'
        ssh.write_text(f'#!{shutil.which("sh")}\nexec {git} upload-pack {self.repo}\n')
        ssh.chmod(0o700)
        helper = root/'private.py'
        helper.write_text(f'def private_key(path): pass\ndef capture_ssh(c, ssh): return None, "{ssh}"')
        ssh_file = root/'ssh.json'
        ssh_file.write_text(json.dumps(dict(credential='/fixture', connection=dict(port=22, user='git', host='host', repository='/repo.git'))))
        config = dict(git=git, path=os.environ['PATH'], privateAdapter=str(helper), sshFile=str(ssh_file),
                      repository='owner/repo', socat=os.environ.get('SOCAT') or shutil.which('socat'),
                      policyDigest='a'*64, source=str(self.source), base=str(self.base), publisher=str(self.db),
                      mktemp=shutil.which('mktemp'), rm=shutil.which('rm'), head=shutil.which('head'))
        with patch.object(r.pwd, 'getpwnam', return_value=type('IDs', (), dict(pw_uid=os.getuid(), pw_gid=os.getgid()))()):
            self.f = r.Follower(config)
        self.f.identity = {}  # disposable repositories all belong to this test UID
        self.f.run([git, 'init', '-q', '--bare', '--initial-branch=main', self.f.mirror])
        self.assertEqual(self.f.fetch(discover=True), self.tip)
        self.assertEqual(self.f.fetch(), self.tip)

    def commit(self, message):
        (self.repo/'file').write_text(message)
        subprocess.run(['git', '-C', self.repo, 'add', 'file'], check=True)
        subprocess.run(['git', '-C', self.repo, '-c', 'user.name=Test', '-c', 'user.email=test@local',
                        'commit', '-qm', message], check=True)
        return subprocess.check_output(['git', '-C', self.repo, 'rev-parse', 'HEAD'], text=True).strip()

    def test_sync_and_replay(self):
        self.f.source(self.tip)
        self.f.source(self.tip)
        self.assertEqual(r.pointer(self.base), self.tip)
        self.assertEqual(r.pointer(self.ref), self.tip)
        self.assertEqual(subprocess.check_output(['git', '-C', self.source, 'show', self.tip+':file']), b'second')

    def test_busy_and_non_fast_forward(self):
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            db.execute('INSERT INTO publication_owner_reservation VALUES (1)')
        with self.assertRaisesRegex(ValueError, 'publication in progress'):
            self.f.source(self.tip)
        self.assertEqual(r.pointer(self.base), self.old)
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            db.execute('DELETE FROM publication_owner_reservation')
        self.f.source(self.tip)
        with self.assertRaises(subprocess.CalledProcessError):
            self.f.source(self.old)
        self.assertEqual(r.pointer(self.base), self.tip)

    def test_interrupt_between_pointers(self):
        write = r.write
        def interrupt(path, *args):
            if path == self.base:
                raise OSError('simulated interruption')
            write(path, *args)
        with patch.object(r, 'write', interrupt), self.assertRaises(OSError):
            self.f.source(self.tip)
        self.assertEqual(r.pointer(self.ref), self.tip)
        self.assertEqual(r.pointer(self.base), self.old)
        newer = self.commit('third')
        self.assertEqual(self.f.fetch(), newer)
        self.f.source(newer)
        self.assertEqual(r.pointer(self.base), newer)

    def test_push_build_restart_then_idle_poll(self):
        # The Nix build and systemd restart are the only substituted side
        # effects. Discovery, source objects, pointers and status are real.
        previous = '/nix/store/' + 'a'*32 + '-old'
        target = '/nix/store/' + 'b'*32 + '-new'
        self.f.c.update(fallback=previous, nixBuild='test-build', recipe='test-recipe')
        self.f.revision = lambda path: self.old if path == previous else self.tip
        serving = [self.old]
        self.f.observe = lambda: serving[0]
        self.f.restart = lambda expected: serving.__setitem__(0, expected)
        self.f.select = lambda path: r.PROFILE.symlink_to(path)
        run = self.f.run
        builds = []
        def build(args, **kwargs):
            if args[0] == 'test-build':
                builds.append(args)
                return target.encode()
            return run(args, **kwargs)
        self.f.run = build
        original_resolve = Path.resolve
        def resolve(path, *args, **kwargs):
            if path == r.PROFILE:
                return Path(os.readlink(path))
            return original_resolve(path, *args, **kwargs)
        with patch.object(Path, 'resolve', resolve):
            self.f.tick()
            self.f.tick()
        self.assertEqual(len(builds), 1)
        self.assertEqual(serving[0], self.tip)
        self.assertEqual(r.pointer(self.base), self.tip)
        self.assertEqual(json.loads((r.STATE/'status.json').read_text())['state'], 'succeeded')

    def test_failed_health_restores_previous(self):
        previous, target = self.root/'previous', self.root/'target'
        for path in (previous, target):
            path.mkdir()
        r.PROFILE.symlink_to(target)
        intent = r.STATE/'activation.json'
        intent.write_text(json.dumps(dict(previous=str(previous),target=str(target))))
        self.f.revision = lambda p: self.tip if p == str(target) else self.old
        self.f.observe = lambda: None
        def select(p):
            r.PROFILE.unlink()
            r.PROFILE.symlink_to(p)
        self.f.select = select
        calls = []
        def restart(commit):
            calls.append(commit)
            if commit == self.tip:
                raise ValueError('bad health')
        self.f.restart = restart
        with self.assertRaisesRegex(ValueError, 'bad health'):
            self.f.finish_activation()
        self.assertEqual(calls, [self.tip, self.old])
        self.assertEqual(r.PROFILE.resolve(), previous)
        self.assertEqual((r.STATE/'unhealthy').read_text(), self.tip)
        self.assertFalse(intent.exists())


if __name__ == '__main__':
    unittest.main()
