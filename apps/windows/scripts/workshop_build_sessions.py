"""Read-only Codex session audit for the workshop build submission runner."""

import ctypes
from contextlib import closing
import datetime
import os
from pathlib import Path
import re
import sqlite3
import subprocess


def normalize(path):
    value = str(path)
    if value.startswith('\\\\?\\UNC\\'):
        value = '\\\\' + value[8:]
    elif value.startswith('\\\\?\\'):
        value = value[4:]
    return os.path.normcase(os.path.normpath(value)).rstrip('\\/').casefold()


def identity(directory):
    env = dict(os.environ)
    for key in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS'):
        env.pop(key, None)
    result = subprocess.run(['git', '-C', str(directory), 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                            capture_output=True, text=True, timeout=15, env=env)
    if result.returncode:
        raise ValueError('无法确认 Git 项目身份')
    return normalize(result.stdout.strip())


def writer_lock(path):
    # Open existing files only. Existence/timestamps alone are not lock evidence.
    if os.name != 'nt':
        return 'unknown-platform'
    from ctypes import wintypes as w

    class Overlapped(ctypes.Structure):
        _fields_ = [('Internal', ctypes.c_size_t), ('InternalHigh', ctypes.c_size_t),
                    ('Offset', w.DWORD), ('OffsetHigh', w.DWORD), ('hEvent', w.HANDLE)]

    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.CreateFileW.argtypes = [w.LPCWSTR, w.DWORD, w.DWORD, w.LPVOID, w.DWORD, w.DWORD, w.HANDLE]
    kernel.CreateFileW.restype = w.HANDLE
    kernel.LockFileEx.argtypes = [w.HANDLE, w.DWORD, w.DWORD, w.DWORD, w.DWORD, ctypes.POINTER(Overlapped)]
    kernel.UnlockFileEx.argtypes = [w.HANDLE, w.DWORD, w.DWORD, w.DWORD, ctypes.POINTER(Overlapped)]
    kernel.CloseHandle.argtypes = [w.HANDLE]
    handle = kernel.CreateFileW(str(path), 0xc0000000, 7, None, 3, 0x80, None)
    if handle == ctypes.c_void_p(-1).value:
        error = ctypes.get_last_error()
        return 'not-held' if error in (2, 3) else 'unknown-open-' + str(error)
    try:
        overlapped = Overlapped()
        if kernel.LockFileEx(handle, 3, 0, 1, 0, ctypes.byref(overlapped)):
            if not kernel.UnlockFileEx(handle, 0, 1, 0, ctypes.byref(overlapped)):
                return 'unknown-unlock'
            return 'not-held'
        error = ctypes.get_last_error()
        return 'held' if error == 33 else 'unknown-lock-' + str(error)
    finally:
        kernel.CloseHandle(handle)


def latest(home, prefix):
    files = [(int(match[1]), path) for path in home.glob(prefix + '_*.sqlite')
             if (match := re.fullmatch(prefix + r'_(\d+)\.sqlite', path.name))]
    if not files:
        raise ValueError('缺少 Codex ' + prefix + ' 数据库')
    return max(files)[1]


def audit(home, project, excluded, queue, identify=identity, read_lock=writer_lock):
    report = dict(checkedAt=datetime.datetime.now(datetime.timezone.utc).isoformat(), excludedThreadId=excluded,
                  project=project, running=[], unknown=[], candidates=[])
    try:
        project_id = identify(project)
        report['project'] = project_id
        history_path, state_path = latest(home, 'thread_history'), latest(home, 'state')
        with closing(sqlite3.connect(history_path.as_uri() + '?mode=ro', uri=True)) as history, \
                closing(sqlite3.connect(state_path.as_uri() + '?mode=ro', uri=True)) as state:
            if not {'thread_id', 'status', 'completed_at'} <= {r[1] for r in history.execute('pragma table_info(thread_turns)')}:
                raise ValueError('Codex thread_turns 表结构不支持会话检测')
            if not {'id', 'cwd', 'source', 'thread_source'} <= {r[1] for r in state.execute('pragma table_info(threads)')}:
                raise ValueError('Codex threads 表结构不支持项目检测')
            managed_running = {job['threadId'] for job in queue['running']}
            managed_waiting = {job['threadId'] for job in queue['waiting']}
            for (thread,) in history.execute("select distinct thread_id from thread_turns where status='inProgress' and completed_at is null"):
                if thread == excluded:
                    continue
                row = state.execute('select cwd,source,thread_source from threads where id=?', (thread,)).fetchone()
                if not row:
                    report['unknown'].append(dict(threadId=thread, reason='缺少会话元数据'))
                    continue
                cwd, source, thread_source = row
                if any(part in str(source) + ' ' + str(thread_source) for part in ('subagent', 'guardian')):
                    continue
                try:
                    if identify(cwd) != project_id:
                        continue
                except (OSError, ValueError, subprocess.SubprocessError):
                    report['unknown'].append(dict(threadId=thread, reason='项目归属未知'))
                    continue
                lock = read_lock(home / 'thread-writer-locks' / (thread + '.lock'))
                report['candidates'].append(dict(threadId=thread, lock=lock))
                if lock == 'not-held':
                    continue
                if lock != 'held':
                    report['unknown'].append(dict(threadId=thread, reason=lock))
                elif thread in managed_running:
                    report['running'].append(thread)
                elif thread not in managed_waiting:
                    report['unknown'].append(dict(threadId=thread, reason='持锁，但无法区分执行中与等待用户输入'))
    except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError) as error:
        report['unknown'].append(dict(reason=str(error)))
    report['maySubmit'] = not report['running'] and not report['unknown'] and queue['canBuild']
    return report
