#!/usr/bin/env python3
"""Bound Elephanto generation without touching live jobs.

check: report current usage and refuse new work above budget.
run -- COMMAND: preflight, then monitor only the process group we start.
qa-run -- COMMAND: reclaim older registered QA compiler caches when necessary,
then monitor the owned command. Release runs use run.
All sizes are decimal GB. This is a sampled guard, not a filesystem quota.
"""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
GB = 1_000_000_000
MAX_ARTIFACT_BYTES = 50 * GB
QA_ARTIFACT_TARGET = 45 * GB
QA_COMPILER_CACHES = (
    'Build/Intermediates.noindex',
    'Index.noindex',
    'ModuleCache.noindex',
    'SDKExplicitPrecompiledModules',
    'SDKStatCaches.noindex',
)
QA_PROTECTED_SUFFIXES = (
    '.app', '.dmg', '.dSYM', '.xcarchive', '.xcresult', '.xctest',
    '.xctestrun', '.xcodeproj', '.zip', '.tar', '.tgz', '.gz',
)
MIN_FREE_BYTES = 100 * GB
MAX_COMMAND_GROWTH_BYTES = 10 * GB
INTERVAL = 5
INVENTORY_INTERVAL = 30
INVENTORY_RETRY_SECONDS = 15
BLOCKED = 75


class StorageLimit(RuntimeError):
    pass


def artifact_roots(project=ROOT, temp_bases=None):
    """Metadata only: never traverse arbitrary personal data or symlink targets.

    Count protected source/backup/DMG copies inside scratch conservatively, but
    NEVER prune them. Counting them can block work and require a reviewed decision.
    """
    roots = [project / 'build', project.parent / 'QA Evidence']
    if temp_bases is None:
        temp_bases = [Path('/private/tmp'), Path(tempfile.gettempdir())]
        derived = Path.home() / 'Library/Developer/Xcode/DerivedData'
        try:
            derived_info = derived.lstat()
        except FileNotFoundError:
            pass
        else:
            if stat.S_ISLNK(derived_info.st_mode):
                raise StorageLimit('Symlinked DerivedData requires storage review')
            with os.scandir(derived) as entries:
                roots.extend(Path(e.path) for e in entries
                             if e.name.casefold().startswith('elephanto') and not e.is_symlink())
        # Python may choose /tmp; Foundation XCTest fixtures use DARWIN_USER_TEMP_DIR.
        if sys.platform == 'darwin':
            value = subprocess.check_output(['/usr/bin/getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()
            if not value or not Path(value).is_absolute():
                raise StorageLimit('Cannot locate Foundation temporary directory')
            temp_bases.append(Path(value))
    for base in sorted({p.resolve() for p in temp_bases}):
        with os.scandir(base) as entries:
            for entry in entries:
                if entry.name.casefold().startswith('elephanto') and not entry.is_symlink():
                    roots.append(Path(entry.path))
    # Canonical paths deduplicate /tmp and /private/tmp; no nested double count.
    chosen = []
    chosen_set = set()
    for path in sorted(set(p.absolute() for p in roots), key=lambda p: len(p.parts)):
        if path in chosen_set or any(parent in chosen_set for parent in path.parents):
            continue
        if path.is_symlink() or path.resolve() != path:
            raise StorageLimit('Refusing incomplete accounting through a symlink: ' + str(path))
        chosen.append(path)
        chosen_set.add(path)
    return chosen


def allocated_bytes(roots):
    seen = set()
    total = 0
    for root in roots:
        try:
            root_info = root.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(root_info.st_mode):
            raise StorageLimit('Root changed into a symlink: ' + str(root))
        device = root_info.st_dev
        pending = [root]
        while pending:
            path = pending.pop()
            try:
                info = path.lstat()
            except FileNotFoundError:
                continue  # concurrent disposal does not imply growth
            key = (info.st_dev, info.st_ino)
            if key in seen:
                continue
            if info.st_dev != device:
                raise StorageLimit('Mounted descendant prevents reliable accounting: ' + str(path))
            seen.add(key)
            total += info.st_blocks * 512
            if stat.S_ISDIR(info.st_mode):
                try:
                    with os.scandir(path) as entries:
                        pending.extend(Path(e.path) for e in entries)
                except FileNotFoundError:
                    continue
    return total


def free_bytes(project=ROOT):
    volume = os.statvfs(project)
    return volume.f_bavail * volume.f_frsize


def validate(available, allocated=None, started_free=None):
    if available < MIN_FREE_BYTES:
        raise StorageLimit(f'Only {available / GB:.2f} GB free; reserve is {MIN_FREE_BYTES / GB:.0f} GB')
    if allocated is not None and allocated >= MAX_ARTIFACT_BYTES:
        raise StorageLimit(f'Elephanto QA/build/scratch uses {allocated / GB:.2f} GB; budget is {MAX_ARTIFACT_BYTES / GB:.0f} GB')
    if started_free is not None and started_free - available >= MAX_COMMAND_GROWTH_BYTES:
        raise StorageLimit(f'Free space fell by {(started_free - available) / GB:.2f} GB during this command; growth limit is {MAX_COMMAND_GROWTH_BYTES / GB:.0f} GB')


def inventory(*, started_free=None, enforce_artifact_limit=True):
    started = time.monotonic()
    roots = artifact_roots()
    retries = 0
    while True:
        try:
            allocated = allocated_bytes(roots)
            break
        except PermissionError as error:
            # Permission-negative fixtures briefly remove their own access.
            # Require a complete subsequent inventory; never count an unreadable
            # subtree as empty or exempt it from the budget. Space/growth checks
            # remain active while waiting for the bounded read to recover.
            validate(free_bytes(), started_free=started_free)
            if time.monotonic() - started >= INVENTORY_RETRY_SECONDS:
                raise StorageLimit('Cannot complete storage inventory after bounded permission wait: ' + str(error)) from error
            retries += 1
            time.sleep(0.25)
    available = free_bytes()
    report = {'allocatedBytes': allocated, 'availableBytes': available,
              'maxArtifactBytes': MAX_ARTIFACT_BYTES, 'minFreeBytes': MIN_FREE_BYTES,
              'maxCommandGrowthBytes': MAX_COMMAND_GROWTH_BYTES,
              'rootCount': len(roots), 'seconds': round(time.monotonic() - started, 3),
              'permissionReadRetries': retries,
              'deletesFiles': False, 'apfsSharedBlocksMayBeCountedConservatively': True}
    print('Elephanto storage: ' + json.dumps(report), file=sys.stderr, flush=True)
    validate(available, allocated if enforce_artifact_limit else None)
    return report


def qa_directory(path, *, create=False):
    if create:
        path.mkdir(exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or path.resolve() != path:
        raise StorageLimit('QA cache must be an owned directory without symlinks: ' + str(path))


def contains_qa_evidence(cache):
    pending = [cache]
    device = cache.lstat().st_dev
    while pending:
        with os.scandir(pending.pop()) as entries:
            for entry in entries:
                if entry.name == '.git' or entry.name.endswith(QA_PROTECTED_SUFFIXES):
                    return True
                if entry.is_dir(follow_symlinks=False):
                    if entry.stat(follow_symlinks=False).st_dev != device:
                        return True
                    pending.append(entry.path)
    return False


def retire_finished_qa_caches(scratch, active):
    """Trim only generated caches from explicitly enrolled, finished QA builds."""
    completed = []
    for folder in scratch.iterdir():
        if folder == active or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,79}', folder.name):
            continue
        marker = folder / '.qa-build-finished'
        try:
            qa_directory(folder)
            stamp = marker.lstat()
        except (FileNotFoundError, StorageLimit):
            continue
        if stat.S_ISREG(stamp.st_mode) and stamp.st_uid == os.getuid() and stamp.st_nlink == 1:
            completed.append((stamp.st_mtime_ns, folder))
    for _, folder in sorted(completed):
        removed = []
        for relative in QA_COMPILER_CACHES:
            cache = folder / 'DerivedData' / relative
            try:
                qa_directory(cache)
            except (FileNotFoundError, StorageLimit):
                continue
            if contains_qa_evidence(cache):
                continue
            if not shutil.rmtree.avoids_symlink_attacks:
                raise StorageLimit('This Python cannot safely remove a directory tree')
            shutil.rmtree(cache)
            removed.append(str(cache))
        if removed:
            print('Elephanto QA cache retirement: ' + json.dumps(removed), file=sys.stderr, flush=True)
            if inventory(enforce_artifact_limit=False)['allocatedBytes'] <= QA_ARTIFACT_TARGET:
                break


@contextmanager
def qa_preflight(build_id):
    build = ROOT / 'build'
    qa_directory(build, create=True)
    scratch = build / 'qa-scratch'
    qa_directory(scratch, create=True)
    lock = os.open(scratch / '.guard.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock, 'r+') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise StorageLimit('Invalid QA storage lock')
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise StorageLimit('Another native QA command owns the managed QA scratch space') from error
        active = scratch / build_id if build_id else None
        marker = None
        if active:
            qa_directory(active, create=True)
            marker = active / '.qa-build-finished'
        before = inventory(enforce_artifact_limit=False)
        if before['allocatedBytes'] > QA_ARTIFACT_TARGET:
            retire_finished_qa_caches(scratch, active)
        if marker:
            # Reopening a previous build protects it throughout this command.
            marker.unlink(missing_ok=True)
        try:
            yield
        finally:
            if marker:
                with marker.open('x'):
                    pass


def stop_owned_group(child, grace=5):
    """Signal only a still-running child group created with start_new_session."""
    if child.poll() is None:
        try:
            os.killpg(child.pid, signal.SIGTERM)
            child.wait(timeout=grace)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait()
        except ProcessLookupError:
            child.wait()


def run_guarded(command, termination_grace=5):
    before = inventory()
    environment = dict(os.environ, ELEPHANTO_STORAGE_GUARD_ACTIVE='1')
    child = subprocess.Popen(command, start_new_session=True, env=environment)
    previous = {}
    def interrupted(signum, _frame):
        raise KeyboardInterrupt(f'Signal {signum}')
    try:
        for number in (signal.SIGINT, signal.SIGTERM):
            previous[number] = signal.signal(number, interrupted)
        last_inventory = time.monotonic()
        while True:
            try:
                result = child.wait(timeout=INTERVAL)
            except subprocess.TimeoutExpired:
                validate(free_bytes(), started_free=before['availableBytes'])
                if time.monotonic() - last_inventory >= INVENTORY_INTERVAL:
                    inventory(started_free=before['availableBytes'])
                    last_inventory = time.monotonic()
            else:
                # Even a quick command cannot claim success after exceeding a limit.
                after = inventory(started_free=before['availableBytes'])
                validate(after['availableBytes'], started_free=before['availableBytes'])
                return result
    finally:
        stop_owned_group(child, termination_grace)
        for number, handler in previous.items():
            signal.signal(number, handler)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--termination-grace-seconds', type=float, default=5,
                        help='Owned child shutdown grace (0 < seconds <= 20); default 5, opt in to 20 for nested shutdown')
    parser.add_argument('--qa-build-id', help='Enroll this QA build directory for later compiler-cache retirement')
    parser.add_argument('mode', choices=['check', 'free', 'run', 'qa-run'])
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    if not 0 < args.termination_grace_seconds <= 20:
        parser.error('Termination grace must be greater than zero and at most 20 seconds')
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if args.mode in ('run', 'qa-run') and not command:
        parser.error(args.mode + ' requires -- COMMAND')
    if args.qa_build_id and (args.mode != 'qa-run' or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,79}', args.qa_build_id)):
        parser.error('--qa-build-id requires qa-run and a simple folder name')
    if args.mode in ('check', 'free') and command:
        parser.error('Preflight modes do not run commands')
    try:
        if args.mode == 'check':
            inventory()
            return 0
        if args.mode == 'free':
            available = free_bytes()
            validate(available)
            print(f'Elephanto storage reserve: {available / GB:.2f} GB available; minimum {MIN_FREE_BYTES / GB:.0f} GB')
            return 0
        if args.mode == 'qa-run':
            with qa_preflight(args.qa_build_id):
                return run_guarded(command, args.termination_grace_seconds)
        return run_guarded(command, args.termination_grace_seconds)
    except (StorageLimit, OSError, subprocess.SubprocessError) as error:
        print('error: Elephanto generation stopped: ' + str(error) +
              '. Keep DMGs, source, backups and current QA evidence. Review generated leftovers before another run; do not auto-retry or raise limits without review.', file=sys.stderr)
        return BLOCKED
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    sys.exit(main())
