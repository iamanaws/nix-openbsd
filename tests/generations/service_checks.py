"""Guest helpers for checking OpenBSD services across generations."""
import subprocess
import time


def run(*args, success=True, input=None, exit_code=None, env=None, timeout=120):
    result = subprocess.run(list(map(str, args)), input=input, capture_output=True,
                            text=True, env=env, timeout=timeout)
    print(result.stdout + result.stderr, end='', flush=True)
    assert (result.returncode == exit_code if exit_code is not None else
            (result.returncode == 0) == success), (args, result.returncode)
    return result.stdout.strip()


def eventually(check, timeout=30, *, retry=(AssertionError, OSError)):
    deadline = time.monotonic() + timeout
    while True:
        try:
            return check()
        except retry:
            if time.monotonic() >= deadline:
                raise
            time.sleep(.2)


def process(name):
    rows = subprocess.check_output(['ps', '-ax', '-o', 'pid=,ppid=,comm='], text=True)
    parents = [int(fields[0]) for line in rows.splitlines()
               if len(fields := line.split()) == 3 and fields[1:] == ['1', name]]
    assert len(parents) == 1, (name, parents)
    return parents[0]
