#!/usr/bin/env python3
"""Bound Elephanto generation without touching live jobs.

check: report current usage and refuse new work above budget.
run -- COMMAND: retire eligible completed QA compiler caches to reach the 45 GB
startup target, then monitor only the process group we start.
qa-run -- COMMAND: reclaim older registered QA compiler caches when necessary,
then monitor the owned command. Release runs use run with the same startup target.
All sizes are decimal GB. This is a sampled guard, not a filesystem quota.
"""
import argparse
from contextlib import contextmanager
from decimal import Decimal, InvalidOperation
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
DEFAULT_QA_COMPILE_GROWTH = 5 * GB
QA_COMPILER_CACHES = (
    'Build/Intermediates.noindex',
    'Index.noindex',
    'ModuleCache.noindex',
    'SDKExplicitPrecompiledModules',
    'SDKStatCaches.noindex',
)
QA_PROTECTED_SUFFIXES = (
    '.app', '.dmg', '.dsym', '.xcarchive', '.xcresult', '.xctest',
    '.xctestrun', '.xcodeproj', '.zip', '.tar', '.tgz', '.gz',
    '.png', '.heic', '.jpg', '.jpeg', '.mov', '.mp4', '.log',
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
                if (entry.name == '.git'
                        or entry.name.casefold() in {'evidence', 'receipts', 'screenshots', 'receipt.json'}
                        or entry.name.lower().endswith(QA_PROTECTED_SUFFIXES)):
                    return True
                if entry.is_dir(follow_symlinks=False):
                    if entry.stat(follow_symlinks=False).st_dev != device:
                        return True
                    pending.append(entry.path)
    return False


def path_aliases(path):
    physical = str(path)
    return {physical, physical.removeprefix('/private') if physical.startswith('/private/tmp/') else physical}


def qa_cache_confirmed_idle(folder, cache):
    """The managed lock is necessary but not sufficient: a manually resumed
    build may hold an enrolled cache. Inspect only this validated cache with
    lsof, after a supplemental argv check; never print process details."""
    try:
        commands = subprocess.check_output(
            ['/bin/ps', '-Aww', '-o', 'command='], text=True, timeout=3)
        if any(candidate in commands for candidate in path_aliases(folder)):
            return False
        handles = subprocess.run(['/usr/sbin/lsof', '-nP', '-F', 'p', '+D', str(cache)],
                                 capture_output=True, timeout=8,
                                 env={**os.environ, 'LC_ALL': 'C'})
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return False
    # lsof reports no matches as exit 1. Warnings/errors, any matching
    # output, or another exit code are not proof of inactivity.
    return handles.returncode == 1 and not handles.stdout and not handles.stderr


def qa_pinned_products(scratch, command):
    """Keep any managed artifact named in this invocation (including xctestrun
    and exact app paths), plus the explicit --qa-build-id pinned separately."""
    protected = set()
    for alias in path_aliases(scratch):
        pattern = re.compile(re.escape(alias) + r'/([A-Za-z0-9][A-Za-z0-9_-]{0,79})(?=/|$|["\s])')
        for argument in command:
            protected.update(scratch / match[1] for match in pattern.finditer(argument))
    return protected


def qa_xcode_action(command):
    args = list(command)
    if args and Path(args[0]).name == 'xcrun':
        args.pop(0)
        while args and args[0].startswith('-'):
            option = args.pop(0)
            if option in ('--sdk', '-sdk', '--toolchain', '-toolchain') and args:
                args.pop(0)
            elif option not in ('--run', '-r'):
                return None
    if not args or Path(args[0]).name != 'xcodebuild':
        return None
    values = {'-project', '-workspace', '-scheme', '-target', '-configuration', '-destination',
              '-derivedDataPath', '-resultBundlePath', '-xctestrun', '-sdk', '-arch', '-xcconfig',
              '-toolchain', '-packagePath', '-testPlan', '-jobs', '-parallel-testing-enabled'}
    actions = set()
    options = iter(args[1:])
    for arg in options:
        if arg in values:
            next(options, None)
        elif arg in {'-dry-run', '-showBuildSettings', '-showdestinations', '-list', '-version'}:
            return 'read-only'
        elif arg in {'build', 'build-for-testing', 'test', 'analyze', 'archive', 'test-without-building'}:
            actions.add(arg)
    if actions - {'test-without-building'}:
        return 'compile'
    if 'test-without-building' in actions:
        return 'reuse'
    # Do not guess the action hidden inside unknown wrappers or option sets.
    return None


def qa_growth_bytes(value):
    try:
        gb = Decimal(value)
        if not gb.is_finite() or not 0 <= gb <= Decimal(MAX_COMMAND_GROWTH_BYTES) / GB:
            raise InvalidOperation
        return int((gb * GB).to_integral_value(rounding='ROUND_CEILING'))
    except (InvalidOperation, ValueError):
        raise argparse.ArgumentTypeError('QA growth forecast must be 0 through 10 decimal GB') from None


def retire_finished_qa_caches(scratch, protected, *, current, target):
    """Trim only generated caches from explicitly enrolled, finished QA builds."""
    completed = []
    for folder in scratch.iterdir():
        if folder in protected or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,79}', folder.name):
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
            if contains_qa_evidence(cache) or not qa_cache_confirmed_idle(folder, cache):
                continue
            qa_directory(cache)
            if not shutil.rmtree.avoids_symlink_attacks:
                raise StorageLimit('This Python cannot safely remove a directory tree')
            shutil.rmtree(cache)
            removed.append(str(cache))
        if removed:
            print('Elephanto QA cache retirement: ' + json.dumps(removed), file=sys.stderr, flush=True)
            current = inventory(enforce_artifact_limit=False)['allocatedBytes']
            if current <= target:
                break
    return current


@contextmanager
def qa_preflight(build_id, expected_growth=0, command=()):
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
            raise StorageLimit('Another guarded generation or native QA command owns the managed QA scratch space') from error
        active = scratch / build_id if build_id else None
        marker = None
        if active:
            qa_directory(active, create=True)
            marker = active / '.qa-build-finished'
        protected = qa_pinned_products(scratch, command)
        if active is not None:
            protected.add(active)
        allocated = inventory(enforce_artifact_limit=False)['allocatedBytes']
        if allocated + expected_growth > QA_ARTIFACT_TARGET:
            allocated = retire_finished_qa_caches(
                scratch, protected, current=allocated, target=QA_ARTIFACT_TARGET - expected_growth)
        projected = allocated + expected_growth
        print('Elephanto QA projection: ' + json.dumps({
            'allocatedBytes': allocated, 'expectedGrowthBytes': expected_growth,
            'projectedBytes': projected, 'softTargetBytes': QA_ARTIFACT_TARGET,
            'hardCapBytes': MAX_ARTIFACT_BYTES, 'softTargetMet': projected <= QA_ARTIFACT_TARGET,
        }), file=sys.stderr, flush=True)
        if allocated > QA_ARTIFACT_TARGET:
            raise StorageLimit(f'Generated use is {allocated / GB:.2f} GB after eligible cache retirement; '
                               f'new work must start at or below {QA_ARTIFACT_TARGET / GB:.0f} GB')
        if projected >= MAX_ARTIFACT_BYTES:
            raise StorageLimit(f'Projected QA use is {projected / GB:.2f} GB after eligible cache retirement; '
                               f'budget is {MAX_ARTIFACT_BYTES / GB:.0f} GB')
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
    parser.add_argument('--qa-expected-growth-gb', type=qa_growth_bytes, metavar='GB',
                        help='qa-run only: declare wrapper compile growth (decimal GB, 0–10); direct Xcode compiles default to 5')
    parser.add_argument('--expected-growth-gb', type=qa_growth_bytes, metavar='GB',
                        help='run only: measured packaging or other generation growth (decimal GB, 0–10)')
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
    if args.qa_expected_growth_gb is not None and args.mode != 'qa-run':
        parser.error('--qa-expected-growth-gb requires qa-run')
    if args.expected_growth_gb is not None and args.mode != 'run':
        parser.error('--expected-growth-gb requires run')
    if args.mode in ('check', 'free') and command:
        parser.error('Preflight modes do not run commands')
    xcode_action = qa_xcode_action(command) if args.mode == 'qa-run' else None
    if xcode_action in ('reuse', 'read-only') and args.qa_expected_growth_gb:
        parser.error('Recognized Xcode reuse/read-only commands require a zero QA growth forecast')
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
            growth = args.qa_expected_growth_gb
            if growth is None:
                growth = DEFAULT_QA_COMPILE_GROWTH if xcode_action == 'compile' else 0
            with qa_preflight(args.qa_build_id, growth, command):
                return run_guarded(command, args.termination_grace_seconds)
        with qa_preflight(None, args.expected_growth_gb or 0, command):
            return run_guarded(command, args.termination_grace_seconds)
    except (StorageLimit, OSError, subprocess.SubprocessError) as error:
        print('error: Elephanto generation stopped: ' + str(error) +
              '. Keep DMGs, source, backups and current QA evidence. Review generated leftovers before another run; do not auto-retry or raise limits without review.', file=sys.stderr)
        return BLOCKED
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    sys.exit(main())
