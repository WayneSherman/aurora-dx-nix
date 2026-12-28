#!/usr/bin/env python3
"""Isolated bootstrap and lifecycle reliability regression checks.

Run with python3 tests/bootstrap/reliability-checks.py from the image repo.
Requires Bash, flock, jq, and standard Linux utilities; no sudo, systemd,
registry access or workstation changes. The actual system operations in
the lifecycle fixture and the bootstrap lock worker are replaced by mocks.
"""

import hashlib
import os
import pathlib
import runpy
import signal
import subprocess
import tempfile
import time
from unittest.mock import patch
from contextlib import redirect_stderr
from io import StringIO
P = pathlib.Path(__file__).resolve().parents[2]
W = P/"system_files/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-workstation"
H = P/"system_files/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py"
S = P/"tests/signing"
m = runpy.run_path(str(H))
check = m["check_update_services"]
with tempfile.TemporaryDirectory() as td:
    d = pathlib.Path(td); b = d/"bin"; b.mkdir()
    def script(name, content):
        f = b/name
        f.write_text("#!/bin/bash\nset -eu\n"+content)
        f.chmod(0o755)
    script("systemctl", '''
printf '%s\n' "$*" >> "$TRACE"
case "$1" in
  is-enabled) echo "${TIMER_ENABLED:-disabled}"; exit 1;;
  is-active) echo "${TIMER_ACTIVE:-inactive}"; exit 3;;
  show) printf '%s\n' "$STATE"; exit "${SHOW_EXIT:-0}";;
  *) exit 99;;
esac
''')
    env = dict(os.environ, PATH=str(b)+":"+os.environ["PATH"], TRACE=str(d/"trace"))
    cases = [
        ("inactive", "0", "0", True), ("failed", "0", "0", True),
        ("active", "0", "0", False), ("activating", "0", "0", False),
        ("deactivating", "0", "0", False), ("reloading", "0", "0", False),
        ("maintenance", "0", "0", False), ("unknown", "0", "0", False),
        ("failed", "42", "0", False), ("failed", "0", "42", False),
        ("inactive", "42", "0", False), ("failed", "", "0", False),
        ("", "0", "0", False)
    ]
    for state, main, control, expected in cases:
        e = dict(env, STATE=f"ActiveState={state}\nMainPID={main}\nControlPID={control}")
        stderr = StringIO()
        with patch.dict(os.environ,e,clear=True), redirect_stderr(stderr):
            try: check(); ok=True
            except m["Error"]: ok=False
        assert ok == expected, (state,main,control,ok)
        p = subprocess.run(["bash",str(S/"require-paused-updates.sh")],env=e,capture_output=True,text=True)
        assert (p.returncode==0)==expected,(state,main,control,p)
        if state=="failed" and expected:
            assert "failed but stopped" in stderr.getvalue() and "failed but stopped" in p.stderr
    # Command failure must fail closed in both paths.
    e=dict(env,STATE="ActiveState=inactive\nMainPID=0\nControlPID=0",SHOW_EXIT="1")
    with patch.dict(os.environ,e,clear=True):
        try: check(); raise AssertionError("accepted failed systemctl query")
        except subprocess.CalledProcessError: pass
    assert subprocess.run(["bash",str(S/"require-paused-updates.sh")],env=e,capture_output=True).returncode!=0
    for kw in [{"TIMER_ENABLED":"enabled"},{"TIMER_ACTIVE":"active"}]:
        assert subprocess.run(["bash",str(S/"require-paused-updates.sh")],env=dict(env,STATE="ActiveState=inactive\nMainPID=0\nControlPID=0",**kw),capture_output=True).returncode!=0
    assert all(line.split()[0] in ["show","is-active","is-enabled"] for line in (d/"trace").read_text().splitlines())
    print("PASS: 13 service states/PID cases in both checks, query failure, timer guards, no mutation")
    # Run the exact lock scope with only the actual workstation operations replaced
    # by controlled foreground and detached children.
    source=W.read_text()
    start=source.index('exec {lock_fd}<"$HOME"')
    end=source.index("alias_name=github-workstation",start)
    suffix=source[source.rindex(") {lock_fd}<&-"):]
    fixture=d/"lock.sh"
    fixture.write_text("set -euo pipefail\nfail() { echo \"$*\" >&2; exit 1; }\n"+source[start:end]+'''
sleep 60 </dev/null >/dev/null 2>&1 &
echo "$!" > "$HOME/child"
printf 'ready' > "$HOME/ready"
while [[ ! -e "$HOME/release" ]]; do sleep .05; done
exit "$1"
'''+suffix)
    def get_ready(home):
        for i in range(200):
            if (home/"ready").exists(): return
            time.sleep(.01)
        raise AssertionError("lock worker never ready")
    def locked(home):
        return subprocess.run(["flock","-n",str(home),"true"]).returncode!=0
    for case,status in [("success",0),("failure",1),("term_parent",143),("interrupt_group",130)]:
        home=d/case; home.mkdir()
        p=subprocess.Popen(["bash",str(fixture),str(status)],env=dict(env,HOME=str(home)),start_new_session=True)
        get_ready(home)
        child=int((home/"child").read_text())
        try:
            assert locked(home)
            other=subprocess.run(["bash",str(fixture),"0"],env=dict(env,HOME=str(home)),capture_output=True)
            assert other.returncode==1 and b"Another workstation bootstrap is running" in other.stderr
            if case=="term_parent":
                p.send_signal(signal.SIGTERM); time.sleep(.1); assert locked(home)
            if case=="interrupt_group":
                # Do not kill the detached-child fixture; signal the two shell processes
                # plus worker foreground sleep as a group. This tests real Ctrl-C semantics.
                os.killpg(p.pid,signal.SIGINT)
            else:
                (home/"release").touch()
            assert p.wait(timeout=5)==status,(case,p.returncode)
            assert not locked(home),case
            if case!="interrupt_group": os.kill(child,0)
        finally:
            try: os.kill(child,signal.SIGTERM)
            except ProcessLookupError: pass
            if p.poll() is None: os.killpg(p.pid,signal.SIGKILL); p.wait()
    print("PASS: real flock contention, normal exit, failed exit, TERM parent deferral, Ctrl-C group, surviving child release")
    # Use actual lifecycle preflight and digest code with mocks; remove only VM/root guard.
    v=d/"signing"; v.mkdir()
    for name in ["require-paused-updates.sh", "stage-lifecycle-upgrade.sh"]:
        t=(S/name).read_text()
        if name.startswith("stage"):
            t=t.replace('[[ $EUID -eq 0 && $(hostname) == aurora-dx-test ]]',": # isolated fixture only")
        (v/name).write_text(t)
    (v/"effective-policy.sh").write_text("exit 0\n")
    manifest=b'{"schemaVersion":2}'
    target="sha256:"+hashlib.sha256(manifest).hexdigest()
    before="sha256:"+"a"*64
    (d/"manifest").write_bytes(manifest)
    script("skopeo",'cat "$MANIFEST"')
    script("bootc", '''
if [[ "$1" == upgrade ]]; then
  echo "$3" > "$STAGED"; exit 0
fi
if [[ -f "$STAGED" ]]; then
  printf '{"status":{"booted":{"image":{"imageDigest":"%s","image":{"signature":"containerPolicy"}}},"staged":{"image":{"imageDigest":"%s","image":{"signature":"containerPolicy","image":"ghcr.io/waynesherman/aurora-dx-nix-test:%s"}}},"rollbackQueued":false}}' "$BEFORE" "$EXPECTED" "$(cat "$STAGED")"
else
  printf '{"status":{"booted":{"image":{"imageDigest":"%s","image":{"signature":"containerPolicy"}}},"staged":null,"rollbackQueued":false}}' "$BEFORE"
fi
''')
    e=dict(env,STATE="ActiveState=inactive\nMainPID=0\nControlPID=0",MANIFEST=str(d/"manifest"),STAGED=str(d/"staged"),BEFORE=before,EXPECTED=target)
    for tag, expected, wanted in [("test-"+"a"*40,target,True),("test-20261227-"+"a"*40,target,True),("test",target,False),("latest",target,False),("test-"+"A"*40,target,False),("test-"+"a"*39,target,False),("test-"+"a"*40,before,False),("test-"+"a"*40,"sha256:"+"b"*64,False)]:
        (d/"staged").unlink(missing_ok=True)
        r=subprocess.run(["bash","-x",str(v/"stage-lifecycle-upgrade.sh"),before,expected,tag],env=e,capture_output=True,text=True)
        assert (r.returncode==0)==wanted,(tag,expected,r.stderr,r.stdout)
        assert (d/"staged").exists()==wanted
    print("PASS: lifecycle current and legacy source tags, rejected malformed/mutable/equal/mismatch cases with mocked manifest/bootc and real jq")
    # Execute actual lint and format recipe bodies with stub binaries.
    recipes=(P/"Justfile").read_text()
    repo=d/"fixture"; repo.mkdir()
    ext=repo/"system_files/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-workstation"
    ext.parent.mkdir(parents=True); ext.touch(); (repo/"valid.sh").touch()
    for name in ["shellcheck","shfmt"]:
        script(name, 'printf "%s\\n" "$@" > "$TRACE"; exit "${LINT_STATUS:-0}"')
    for recipe,next_recipe in [("lint","format"),("format",None)]:
        block=recipes.split("\n"+recipe+":\n",1)[1]
        if next_recipe: block=block.split("\n# Runs shfmt",1)[0]
        body="\n".join(x[4:] for x in block.splitlines())
        for status in [0,1]:
            p=subprocess.run(["bash","-c",body],cwd=repo,env=dict(env,LINT_STATUS=str(status)),capture_output=True)
            assert (p.returncode==0)==(status==0),p
            args=(d/"trace").read_text()
            assert "valid.sh" in args and str(ext.relative_to(repo)) in args
    print("PASS: actual lint and format recipe bodies include extensionless script and propagate simulated failures")
