#!/usr/bin/env python3
"""Interactive behaviour of cdc in a real bash and zsh on a pseudo-terminal (stdlib only).

Ctrl-C during a slow scan must behave like an interrupted `cd`: $PWD unchanged, no cache/history written,
no temp files left, shell still usable. Run: python3 tests/test_interactive.py
"""
import os, pty, select, shutil, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCAN = os.environ.get("CDC_SCAN") or os.path.join(ROOT, "scanner/target/release/cdc-scan")
fails = 0


def check(name, got, want):
    global fails
    if got != want:
        print(f"FAIL {name}: got {got!r} want {want!r}")
        fails += 1


def read_until(fd, marker, timeout=10.0):
    buf, end = b"", time.time() + timeout
    while marker not in buf and time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                b = os.read(fd, 4096)
            except OSError:  # Linux: EIO once the shell has exited
                break
            if not b:  # macOS: EOF
                break
            buf += b
    return buf


def run(sh):
    with tempfile.TemporaryDirectory() as w:
        w = os.path.realpath(w)  # macOS: $TMPDIR is under /var -> /private/var; a shell started there sees the latter
        home, cache = os.path.join(w, "h"), os.path.join(w, "c")
        start = os.path.join(home, "start")
        os.makedirs(start); os.makedirs(cache); os.makedirs(os.path.join(home, "p", "foo.1"))
        os.makedirs(os.path.join(home, "p", "bar.2"))
        started = os.path.join(w, "started")
        fake = os.path.join(w, "slow-scan")  # stands in for a long walk; tells us when it runs
        with open(fake, "w") as f:
            f.write(f"#!/bin/sh\ntouch '{started}'\nexec sleep 30\n")
        os.chmod(fake, 0o755)
        env = {"HOME": home, "PATH": os.environ["PATH"], "TERM": "dumb", "PS1": "$ ",
               "CDC_SCAN": fake, "CDC_CACHE": os.path.join(cache, "dirs"), "CDC_HISTORY": os.path.join(cache, "hist"),
               "CDC_IGNORE": os.path.join(cache, "ignore")}
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(start)
            os.execvpe(sh, [sh, "--norc", "--noprofile", "-i"] if sh == "bash" else [sh, "-f", "-i"], env)
        init = "autoload -Uz compinit && compinit -u -D; " if sh == "zsh" else ""  # glue registers only after compinit
        # READ""Y: the tty echoes the typed line, so only the command's output may match
        os.write(fd, f"{init}. '{ROOT}/shell/cdc.{sh}'; echo READ\"\"Y\n".encode())
        out = read_until(fd, b"READY\r\n")
        if b"$ " not in out.partition(b"READY\r\n")[2]:  # ...and the next prompt: input typed before the line
            read_until(fd, b"$ ")                         # editor is up is lost (zsh pads before it: PROMPT_SP)
        os.write(fd, b"cdc foo\n")
        end = time.time() + 10
        while not os.path.exists(started) and time.time() < end:
            read_until(fd, b"\0", 0.05)  # drain the pty: macOS holds the shell until its echo has been read
        check(f"{sh}:scan-started", os.path.exists(started), True)
        os.write(fd, b"\x03")  # Ctrl-C, as typed
        time.sleep(0.3)
        os.write(fd, b'echo "PWD=<$PWD>"\n')
        out = read_until(fd, b">\r\n").decode(errors="replace")
        check(f"{sh}:ctrl-c-keeps-pwd", f"PWD=<{start}>" in out, True)
        check(f"{sh}:ctrl-c-no-cache-write", sorted(os.listdir(cache)), [])
        # the same shell still works: a lookup with the real engine
        os.write(fd, f'_CDC_SCAN={SCAN}; cdc foo; echo "PWD=<$PWD>"\n'.encode())
        out = read_until(fd, b"foo.1>\r\n").decode(errors="replace")
        check(f"{sh}:shell-usable-after", f"PWD=<{os.path.join(home, 'p', 'foo.1')}>" in out, True)
        # TAB through the shell's own completion system: `cdc ba` alone finds nothing (no `ba` or `ba.*`)
        os.write(fd, b'cdc ba\t')
        time.sleep(0.5)
        os.write(fd, b'\necho "PWD=<$PWD>"\n')
        out = read_until(fd, b"bar.2>\r\n").decode(errors="replace")
        check(f"{sh}:tab-completes", f"PWD=<{os.path.join(home, 'p', 'bar.2')}>" in out, True)
        os.write(fd, b"exit\n")
        read_until(fd, b"\0")  # until EOF: macOS holds the shell until its output has been read
        os.waitpid(pid, 0)



for sh in ["bash"] + (["zsh"] if shutil.which("zsh") else []):
    run(sh)
if not shutil.which("zsh"):
    print("note: zsh not installed, only bash was tested")
print("interactive: all tests passed" if not fails else f"interactive: {fails} failed")
sys.exit(1 if fails else 0)
