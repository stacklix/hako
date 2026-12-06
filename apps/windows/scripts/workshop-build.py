#!/usr/bin/env python3
"""Persist an iOS build request in the live Agent, then submit only when its project is ready."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

from workshop_build_sessions import audit, identity, normalize

DEFER = 75
UNCERTAIN = 76


def run_json(command, timeout=60):
    result = subprocess.run(command, capture_output=True, text=True, encoding='utf-8', timeout=timeout)
    if result.returncode:
        raise RuntimeError('命令执行失败：' + Path(command[0]).name + ' ' + ' '.join(command[1:3]))
    return json.loads(result.stdout)


def agent_call(agent, profile, command, *arguments):
    reply = run_json([agent, 'workshop', command, *arguments, '--data-dir', profile, '--json'])
    if not reply['ok']:
        raise RuntimeError(reply['error']['message'])
    return reply['data']


def queue_read(agent, profile, project, excluded):
    arguments = ['--project', str(project)]
    if excluded:
        arguments += ['--thread', excluded]
    return agent_call(agent, profile, 'queue', *arguments)


def save(path, value):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding='utf-8')
    os.replace(temporary, path)


@contextmanager
def submission_lock(path):
    # Serialize the final check and submission across Agent profiles/worktrees.
    stream = path.open('a+b')
    held = False
    try:
        if stream.seek(0, 2) == 0:
            stream.write(b'0')
            stream.flush()
        stream.seek(0)
        try:
            if os.name == 'nt':
                import msvcrt
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            held = True
        except OSError:
            pass
        yield held
    finally:
        if held:
            stream.seek(0)
            if os.name == 'nt':
                import msvcrt
                msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                import fcntl
                fcntl.flock(stream.fileno(), fcntl.LOCK_UN)
        stream.close()


def option(arguments, name, default=None):
    return arguments[arguments.index(name) + 1] if name in arguments else default


def validate_arguments(arguments):
    if '--project' in arguments or '--summary' in arguments:
        raise ValueError('--project 和 --summary 由入口统一传入，不能在透传参数中重复')
    if option(arguments, '--configuration') != 'Release' or option(arguments, '--optimization') != 'none':
        raise ValueError('本机交付需要显式传入 --configuration Release --optimization none')
    if arguments.count('--target') != 1 or not option(arguments, '--target'):
        raise ValueError('本机交付需要显式传入一个 --target，分别保存不同 App 的构建请求')


def blocked_xkode_tasks(payload, project):
    return [task['id'] for task in payload['tasks'] if task['state'] in ('queued', 'running', 'stalled') and
            normalize(task['application']['project']) == normalize(project)]


def submit(args):
    attempt_path = Path(os.environ['HAKO_BUILD_ATTEMPT'])
    attempt = json.loads(attempt_path.read_text(encoding='utf-8'))
    record = attempt['request']
    project = Path(record['project'])
    if normalize(args.project) != normalize(record['buildKey']):
        raise ValueError('提交目标与已保存的请求不一致')
    profile = os.environ['HAKO_BUILD_PROFILE']
    excluded = attempt['excludedThreadId']
    home = Path(os.environ.get('CODEX_HOME', Path.home() / '.codex'))
    folder = attempt_path.parent
    arguments = args.arguments
    validate_arguments(arguments)
    if option(arguments, '--target') != record['target']:
        raise ValueError('提交目标与已保存的 App target 不一致')

    def check():
        queue = queue_read(args.agent, profile, project, excluded)
        host = audit(home, project, excluded, queue)
        save(folder / 'final-session-check.json', dict(workshop=queue, host=host))
        return record.get('immediate', False) or (queue['canBuild'] and host['maySubmit'])

    with submission_lock(Path(identity(project)) / 'hako-build-submit.lock') as held:
        if not held or not check():
            print(json.dumps(dict(state='deferred', reason='同项目仍有执行、排队任务或会话状态未知'), ensure_ascii=False))
            return DEFER
        tasks = run_json([args.xkode, 'tasks', 'list'])
        active = blocked_xkode_tasks(tasks, args.project)
        if active:
            print(json.dumps(dict(state='deferred', existingTaskIds=active)))
            return DEFER
        number = project / 'apps/ios/scripts/build-number.py'
        if not number.is_file():
            raise ValueError('缺少项目的 iOS 本机构建号入口')
        subprocess.run([sys.executable, str(number), '--local'], check=True, stdout=subprocess.DEVNULL)
        inspect = [args.xkode, 'project', 'inspect', '--project', args.project, '--configuration', 'Release',
                   '--output', str(folder / 'release-inspect.json')]
        if '--target' in arguments:
            inspect += ['--target', option(arguments, '--target')]
        inspect += [flag for flag in ('--experimental-features', '--omit-previews', '--skip-localization-extraction') if flag in arguments]
        report = run_json(inspect, timeout=180)
        config = report['config']
        if not report['build_ready'] or config['debug_information'] or config['debug_information_format']:
            raise ValueError('Release 工程未就绪或仍生成调试信息，未提交构建')
        # Preparation can take time; take another live snapshot immediately before submitting.
        if not check():
            return DEFER
        try:
            result = subprocess.run([args.xkode, 'tasks', 'submit', '--project', args.project,
                                     '--summary', attempt['summary'], *arguments],
                                    capture_output=True, text=True, encoding='utf-8')
        except OSError:
            # Process creation failed, so no command was submitted.
            raise
        # Persist the exact receipt before interpreting it. A malformed success
        # response is uncertain, not permission to submit a second build.
        try:
            (folder / 'xkode-receipt.json').write_text(result.stdout, encoding='utf-8')
            (folder / 'xkode-submit.log').write_text(result.stderr, encoding='utf-8')
        except OSError:
            return UNCERTAIN
        if result.returncode:
            return UNCERTAIN
        try:
            receipt = json.loads(result.stdout)
            if not receipt.get('id'):
                return UNCERTAIN
        except json.JSONDecodeError:
            return UNCERTAIN
        print(json.dumps(receipt, ensure_ascii=False))
        return 0


def request(args):
    validate_arguments(args.arguments)
    project_file = Path(args.project).resolve()
    if project_file.suffix != '.xcodeproj' or not project_file.is_dir():
        raise ValueError('--project 需要已有的 .xcodeproj 工程')
    project = subprocess.check_output(['git', '-C', str(project_file.parent), 'rev-parse', '--show-toplevel'], text=True).strip()
    record = dict(id=str(uuid.UUID(args.id)) if args.id else str(uuid.uuid4()), project=str(Path(project).resolve()),
                  buildKey=str(project_file), threadId=str(uuid.UUID(args.thread or os.environ['CODEX_THREAD_ID'])),
                  target=option(args.arguments, '--target'),
                  executable=sys.executable,
                  arguments=[str(Path(__file__).resolve()), 'run', '--agent', args.agent, '--xkode', args.xkode,
                             '--project', str(project_file), '--', *args.arguments], summary=args.summary, immediate=args.immediate)
    path = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', encoding='utf-8', delete=False) as stream:
            path = Path(stream.name)
            json.dump(record, stream, ensure_ascii=False)
        print(json.dumps(agent_call(args.agent, args.data_dir, 'build', '--request', str(path)), ensure_ascii=False))
    finally:
        if path:
            path.unlink(missing_ok=True)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['request', 'run'])
    parser.add_argument('--project', required=True)
    parser.add_argument('--agent', default=str(Path(os.environ.get('LOCALAPPDATA', '')) / 'Programs/Kage/Kage.exe'))
    parser.add_argument('--xkode', default=shutil.which('xkode'))
    parser.add_argument('--data-dir', default=str(Path(os.environ.get('LOCALAPPDATA', '')) / 'Kage'))
    parser.add_argument('--summary')
    parser.add_argument('--thread')
    parser.add_argument('--id')
    parser.add_argument('--immediate', action='store_true', help='仅在用户明确授权本轮立即构建时使用')
    command = sys.argv[1:]
    separator = command.index('--') if '--' in command else len(command)
    args = parser.parse_args(command[:separator])
    args.arguments = command[separator + 1:]
    if not args.xkode:
        parser.error('未找到已配置的 xkode')
    if args.action == 'request' and not args.summary:
        parser.error('request 需要 --summary')
    try:
        return request(args) if args.action == 'request' else submit(args)
    except Exception as error:
        print(json.dumps(dict(error=str(error)), ensure_ascii=False), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
