"""Follow the enrolled GitHub main with an app-only Nix profile on Deeley."""
import contextlib
import hashlib
import http.client
import json
import os
from pathlib import Path
import pwd
import re
import runpy
import shlex
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone

OID = re.compile(r'[0-9a-f]{40}')
STORE = re.compile(r'/nix/store/[0-9a-z]{32}-[A-Za-z0-9+._=-]+')
REF = 'refs/heads/main'
STATE = Path('/var/lib/remote-zettel-main-release')
CACHE = Path('/var/cache/remote-zettel-main-release')
PROFILE = Path('/nix/var/nix/profiles/remote-zettel-main')
HOLD = Path('/var/lib/remote-zettel-self-deployment/operator-recovery')


def oid(value):
    if not OID.fullmatch(value):
        raise ValueError('Expected a full Git object ID')
    return value


def write(path, data, mode=0o600):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            os.fchmod(f.fileno(), mode)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp, path)
            fd = os.open(path.parent, os.O_DIRECTORY)
            try:
                os.fsync(fd)
            finally:
                os.close(fd)
        finally:
            tmp.unlink(missing_ok=True)


def pointer(path):
    value = path.read_bytes()
    if len(value) != 41 or not value.endswith(b'\n'):
        raise ValueError('Invalid source pointer')
    return oid(value[:-1].decode('ascii'))


def install_source(repo, base_file, database, old, tip, pack, pending):
    """A reservation spans every publisher source write, through retirement.
    Serialize the two pointer renames with reservation admission. Pack files
    are immutable and can be installed before the short database transaction.
    """
    ref = repo / '.git/refs/heads/publication-base'
    if pack:
        pack_id, content, index = pack
        if content[-20:].hex() != oid(pack_id) or hashlib.sha1(content[:-20]).digest() != content[-20:]:
            raise ValueError('Git pack checksum mismatch')
        if index[-40:-20] != content[-20:] or hashlib.sha1(index[:-20]).digest() != index[-20:]:
            raise ValueError('Git index checksum mismatch')
        for suffix, data in [('pack', content), ('idx', index)]:
            path = repo / '.git/objects/pack' / f'pack-{pack_id}.{suffix}'
            if path.exists():
                if path.read_bytes() != data:
                    raise ValueError('Existing immutable pack differs')
            else:
                write(path, data)
    with contextlib.closing(sqlite3.connect(database.as_uri() + '?mode=rw', uri=True, timeout=0)) as db:
        db.execute('BEGIN IMMEDIATE')
        if db.execute('SELECT 1 FROM publication_owner_reservation LIMIT 1').fetchone():
            raise ValueError('Work publication in progress, retry on the next poll')
        base_now, ref_now = pointer(base_file), pointer(ref)
        intent = f'{old} {tip}\n'.encode()
        if pending.exists() and pending.read_bytes() != intent:
            raise ValueError('A prior source update needs completion')
        if (base_now, ref_now) == (tip, tip):
            pending.unlink(missing_ok=True)
            return
        if base_now != old or (ref_now != old and not (ref_now == tip and pending.exists())):
            raise ValueError('Work source advanced, retry on the next poll')
        if not pending.exists():
            write(pending, intent)
        write(ref, (tip + '\n').encode())
        write(base_file, (tip + '\n').encode(), 0o644)
        pending.unlink()
        db.commit()


class Follower:
    def __init__(self, config):
        self.c = config
        self.git = config['git']
        self.mirror = CACHE / 'main.git'
        user = pwd.getpwnam('remote-zettel-fetch')
        self.identity = dict(user=user.pw_uid, group=user.pw_gid, extra_groups=[])
        self.env = dict(PATH=config['path'], HOME=str(CACHE), LANG='C', GIT_CONFIG_GLOBAL='/dev/null',
                        GIT_CONFIG_NOSYSTEM='1', GIT_TERMINAL_PROMPT='0', NIX_PATH='')
        self.status = dict(version=1, repository=config['repository'], target='deeley',
                           policyDigest=config['policyDigest'], desiredRevision=None, publishedRevision=None,
                           runningRevision=None, observedAt=None, state='waiting', error=None)

    def run(self, args, **kwargs):
        return subprocess.run(args, cwd='/', env=self.env, check=True, stdout=subprocess.PIPE,
                              **self.identity, **kwargs).stdout

    def git_read(self, *args):
        return self.run([self.git, '--git-dir', self.mirror, *args]).decode().strip()

    def fetch(self, discover=False):
        # Only the pinned SSH client can read the key. Git parses repository
        # data as the fetch user over a preconnected, upload-pack-only channel.
        ssh = json.loads(Path(self.c['sshFile']).read_text())
        from_config = runpy.run_path(self.c['privateAdapter'])
        from_config['private_key'](ssh['credential'])
        _, command = from_config['capture_ssh'](dict(repository=self.c['repository'],
            sourceUrl='https://github.com/' + self.c['repository'] + '.git'), ssh)
        connection = ssh['connection']
        argv = [*shlex.split(command), '-p', str(connection['port']), connection['user']+'@'+connection['host'],
                'git-upload-pack ' + shlex.quote(connection['repository'].lstrip('/'))]
        local, remote = socket.socketpair()
        with local, remote, subprocess.Popen(argv, stdin=remote, stdout=remote, cwd='/') as transport:
            remote.close()
            url = f"ext::{self.c['socat']} STDIO FD:{local.fileno()}"
            operation = ['ls-remote', '--refs', url, REF] if discover else [
                '--git-dir', self.mirror, 'fetch', '--no-tags', '--no-write-fetch-head', url, REF+':'+REF]
            try:
                output = self.run([self.git, '-c', 'protocol.ext.allow=always', *operation],
                                  pass_fds=(local.fileno(),))
            finally:
                local.close()
            if transport.wait(timeout=20):
                raise ValueError('Private GitHub fetch failed')
        if discover:
            commit, ref = output.decode().split()
            if ref != REF:
                raise ValueError('Missing enrolled branch')
            return oid(commit)
        return oid(self.git_read('rev-parse', REF))

    def ancestor(self, old, tip):
        self.git_read('merge-base', '--is-ancestor', oid(old), oid(tip))

    def source(self, tip):
        c = self.c
        base = Path(c['base'])
        previous = pointer(base)
        pending = STATE / 'source-intent'
        if pending.exists():
            old, target = pending.read_text().split()
            self.ancestor(old, target)
            self.ancestor(target, tip)
            if previous != old and previous != target and pointer(Path(c['source'])/'.git/refs/heads/publication-base') == previous:
                # Both pointers were durable before a later Work publication.
                self.ancestor(target, previous)
                pending.unlink()
            else:
                install_source(Path(c['source']), base, Path(c['publisher']), old, target, None, pending)
            previous = pointer(base)
        if previous == tip:
            return
        self.ancestor(previous, tip)
        # pack-objects emits a self-contained pack (no thin deltas). Read it
        # under the fetch UID so a cache symlink never opens a file as root.
        temp = self.run([self.c['mktemp'], '-d', str(CACHE/'objects.XXXXXXXX')]).decode().strip()
        try:
            pack_id = oid(self.run([self.git, '--git-dir', self.mirror, 'pack-objects',
                '--revs', str(Path(temp) / 'pack')], input=f'{tip}\n^{previous}\n'.encode()).decode().strip())
            pack = Path(temp) / ('pack-' + pack_id)
            self.run([self.git, '--git-dir', self.mirror, 'verify-pack', str(pack) + '.idx'])
            parts = []
            for suffix in ('.pack', '.idx'):
                data = self.run([self.c['head'], '-c', str(64*1024*1024 + 1), str(pack) + suffix])
                if len(data) > 64*1024*1024:
                    raise ValueError('Source update exceeds 64 MiB')
                parts.append(data)
            install_source(Path(c['source']), base, Path(c['publisher']), previous, tip, (pack_id, *parts), pending)

        finally:
            self.run([self.c['rm'], '-rf', '--', temp])

    def record(self, state, error=None):
        self.status.update(state=state, error=error, updatedAt=datetime.now(timezone.utc).isoformat())
        write(STATE/'status.json', json.dumps(self.status).encode())

    def health(self):
        # Reuse the controller's loopback HTTP check bound to systemd MainPID.
        adapter = runpy.run_path(self.c['adapter'])['Adapter']
        probe = object.__new__(adapter)
        probe.c = dict(service='remote-zettel.service', systemctl=self.c['systemctl'], healthPort=self.c['port'])
        probe.contract = runpy.run_path(self.c['controller'])
        probe.command = subprocess.check_output
        return probe.http_health(probe.main_pid())

    def observe(self):
        try:
            revision = self.health()
        except (OSError, ValueError, subprocess.SubprocessError, http.client.HTTPException):
            revision = None
        self.status.update(runningRevision=revision, observedAt=datetime.now(timezone.utc).isoformat())
        return revision

    def select(self, path):
        subprocess.run([self.c['nixEnv'], '--profile', PROFILE, '--set', path], cwd='/', check=True)

    def restart(self, expected):
        subprocess.run([self.c['systemctl'], 'restart', 'remote-zettel.service'], check=True)
        for _ in range(60):
            if self.observe() == expected:
                return
            time.sleep(.5)
        raise ValueError('Serving revision did not pass health')

    def tick(self):
        c = self.c
        serving = self.observe()
        tip = self.fetch(discover=True)
        self.status.update(desiredRevision=tip, publishedRevision=tip)
        selected = str(PROFILE.resolve(strict=True)) if PROFILE.is_symlink() else c['fallback']
        old = self.revision(selected)
        if not self.mirror.exists():
            self.run([self.git, 'init', '--bare', '--initial-branch=main', self.mirror])
        if tip != serving or pointer(Path(c['base'])) != tip or (STATE/'source-intent').exists() or old != tip:
            if self.fetch() != tip:
                raise ValueError('Branch advanced during discovery')
            self.ancestor(old, tip)
            if serving:
                self.ancestor(serving, tip)
            if HOLD.exists():
                return
            self.source(tip)
        if serving == tip and old == tip:
            self.record('succeeded')
            return
        self.record('delivering')
        rejected = STATE/'unhealthy'
        if rejected.exists() and rejected.read_text() == tip:
            raise ValueError('Unhealthy revision held until a new push or explicit retry')
        build = self.run([c['nixBuild'], c['recipe'], '--argstr', 'revision', tip,
                          '--out-link', CACHE/'built']).decode().strip()
        if not STORE.fullmatch(build) or self.revision(build) != tip:
            raise ValueError('Built package revision mismatch')
        if self.fetch(discover=True) != tip or HOLD.exists():
            return
        # Retain rollback through a process/host restart, even between profile
        # selection and HTTP health. Never overwrite the original fallback.
        intent_path = STATE/'activation.json'
        if intent_path.exists():
            raise ValueError('Pending activation needs recovery')
        write(intent_path, json.dumps(dict(previous=selected, target=build)).encode())
        self.select(build)
        self.finish_activation()
        self.record('succeeded')

    @staticmethod
    def revision(package):
        if not STORE.fullmatch(package):
            raise ValueError('Invalid application store path')
        path = Path(package)/'lib/remote-zettel/build-revision.json'
        if path.resolve(strict=True) != path or not stat.S_ISREG(path.stat().st_mode) or path.stat().st_size > 512:
            raise ValueError('Expected bounded packaged revision metadata')
        return oid(json.loads(path.read_bytes())['commit'])

    def finish_activation(self):
        intent = STATE/'activation.json'
        data = json.loads(intent.read_text())
        previous, target = data['previous'], data['target']
        selected = str(PROFILE.resolve(strict=True)) if PROFILE.is_symlink() else self.c['fallback']
        if selected not in (previous, target):
            raise ValueError('App profile changed during activation')
        tip = self.revision(target)
        rejected = STATE/'unhealthy'
        if rejected.exists() and rejected.read_text() == tip and selected == target and previous != target:
            self.select(previous)
            selected = previous
        if selected == previous and previous != target:
            # Interrupted before selection, or during rollback. Confirm the
            # prior service before retrying with a freshly discovered branch.
            if self.observe() != self.revision(previous):
                self.restart(self.revision(previous))
        else:
            try:
                if self.observe() != tip:
                    self.restart(tip)
            except (OSError, ValueError, subprocess.SubprocessError):
                write(STATE/'unhealthy', tip.encode())
                self.select(previous)
                self.restart(self.revision(previous))
                intent.unlink()
                raise
        intent.unlink()


if __name__ == '__main__':
    configuration = json.loads(Path(sys.argv[1]).read_text())
    PROFILE = Path(configuration['profile'])
    follower = Follower(configuration)
    try:
        if not HOLD.exists():
            if (STATE/'activation.json').exists():
                follower.finish_activation()
            follower.tick()
    except Exception:
        follower.record('failed', 'main-release-failed')
        raise
