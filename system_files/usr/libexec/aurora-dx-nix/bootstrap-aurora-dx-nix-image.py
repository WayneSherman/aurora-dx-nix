#!/usr/bin/python3 -I
"""Prepare, switch and maintain signed Aurora-DX project OS images."""

import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pwd
import re
import signal
import stat
import subprocess
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory, mkdtemp


MAIN = "ghcr.io/waynesherman/aurora-dx-nix"
TEST = MAIN + "-test"
REPOS = (MAIN, TEST)
CONTAINERS = Path("/etc/containers")
VENDOR = Path("/usr/share/containers")
LOCAL_POLICY = CONTAINERS / "policy.json"
VENDOR_POLICY = VENDOR / "policy.json"
FACTORY_POLICY = Path("/usr/etc/containers/policy.json")
LOCAL_KEY = Path("/etc/pki/containers/aurora-dx-nix.pub")
VENDOR_KEY = Path("/usr/lib/pki/containers") / LOCAL_KEY.name
KEY_SHA256 = "82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed"
POLICY_BACKUP = Path(f"{LOCAL_POLICY}.before-project-image-trust")
LOCAL_DIRS = (Path("/etc"), CONTAINERS, CONTAINERS / "registries.d",
              LOCAL_KEY.parent.parent, LOCAL_KEY.parent)
TIMERS = ("uupd.timer", "bootc-fetch-apply-updates.timer", "rpm-ostreed-automatic.timer")
SERVICES = (*(unit.removesuffix(".timer") + ".service" for unit in TIMERS), "uupd-manual.service")
MISSING = ("", "inactive")
MASKED = ("masked", "inactive")
NORMAL = {(state, activity) for state in ("enabled", "disabled")
          for activity in ("active", "inactive")}
UPDATE_RECORD = Path("/var/lib/aurora-dx-nix/automatic-updates.json")
AUTH_FILES = tuple(Path(base) / "ostree/auth.json" for base in ("/run", "/etc", "/usr/lib"))
AUTH_FILE = AUTH_FILES[1]
BLOCKED = "image-signature-validation.invalid"
PROBE = f"docker://{BLOCKED}/probe:latest"


class Error(Exception):
    """An operation stopped with a message for the operator."""


def notice(message):
    print(message, file=sys.stderr, flush=True)


def run(*args, capture=False, check=True):
    return subprocess.run(args, check=check, text=True, errors="replace", capture_output=capture)


def confirm(message, *, default_yes=False):
    # EOF cancels; Enter accepts the default. Migration still requires explicit consent.
    notice(f"{message} {'[Y/n]' if default_yes else '[y/N]'}")
    answer = sys.stdin.readline()
    return answer.endswith("\n") and (answer.strip().lower() in ("y", "yes")
                                       or (default_yes and not answer.strip()))


def metadata(path, *, directory=False):
    # Check file type, root user ownership, permissions and links; reject unsafe entries.
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    correct_type = stat.S_ISDIR if directory else stat.S_ISREG
    if (not correct_type(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022
            or (not directory and info.st_nlink != 1)):
        raise Error(f"Unsafe file type, ownership, permissions or links at {path}")
    return info


def present(path):
    # Check whether a path exists, including a symbolic link whose target is missing.
    try:
        path.lstat()
    except FileNotFoundError:
        return False
    return True


def atomic_write(path, data, mode=0o600):
    # Write and sync a temporary file with the required ownership and permissions before replacing the original.
    with NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as output:
        candidate = Path(output.name)
        try:
            output.write(data)
            output.flush()
            os.fchown(output.fileno(), 0, 0)
            os.fchmod(output.fileno(), mode)
            os.fsync(output.fileno())
            candidate.replace(path)
        finally:
            candidate.unlink(missing_ok=True)


def discovery_paths(base):
    # Return the registries.d YAML file path for each project image repository.
    return {repo: base / "registries.d" / (repo.rsplit("/", 1)[1] + ".yaml") for repo in REPOS}


LEGACY_FILES = (LOCAL_POLICY, LOCAL_KEY, *discovery_paths(CONTAINERS).values())


def inspect_local_trust():
    # Look for locally installed image-signature verification files without requiring sudo.
    # This reports possible overrides of the image's settings; it does not verify signature enforcement.
    legacy = uncertain = False
    for path in LOCAL_DIRS:
        try:
            if present(path) and (not path.is_dir() or not os.access(path, os.X_OK)):
                uncertain = True
        except OSError:
            uncertain = True
    for path in LEGACY_FILES[1:]:
        try:
            legacy |= present(path)
        except OSError:
            uncertain = True
    try:
        if present(LOCAL_POLICY):
            if LOCAL_POLICY.is_symlink() or not LOCAL_POLICY.is_file():
                uncertain = True
            else:
                policy = LOCAL_POLICY.read_bytes()
                legacy |= any(value.encode() in policy for value in (*REPOS, str(LOCAL_KEY)))
    except OSError:
        uncertain = True
    return legacy, uncertain


def inspect_image_trust():
    # Detect project-specific vendor files or policy references, not generic Aurora trust.
    found = uncertain = False
    for path in (VENDOR_KEY, *discovery_paths(VENDOR).values(), VENDOR_POLICY):
        try:
            if not present(path):
                continue
            if path == VENDOR_POLICY:
                if path.is_symlink() or not path.is_file():
                    uncertain = True
                else:
                    found |= any(value.encode() in path.read_bytes()
                                 for value in (*REPOS, str(VENDOR_KEY)))
            else:
                found = True
        except OSError:
            uncertain = True
    return found, uncertain


def trust_presence(found, uncertain):
    if found:
        return "Present (inspection incomplete)" if uncertain else "Present"
    return "Unknown" if uncertain else "Absent"


def effective_trust_status():
    # Only the root context can validate the policy used by bootc; never elevate automatically.
    if os.geteuid() != 0:
        return "Not verified (run with sudo -H for effective policy validation)"
    os.umask(0o077)
    os.environ.update(PATH="/usr/sbin:/usr/bin:/sbin:/bin", LC_ALL="C")
    try:
        validate_root_settings()
    except (Error, OSError, subprocess.SubprocessError) as error:
        return f"Not verified ({error})"
    try:
        base, key = (CONTAINERS, LOCAL_KEY) if present(LOCAL_POLICY) else (VENDOR, VENDOR_KEY)
        with TemporaryDirectory(prefix=".aurora-image-trust-check.", dir="/var/tmp") as scratch:
            validate_trust_files(base, key)
            verify_discovery(native_probe(Path(scratch)), discovery_paths(base))
    except (Error, ValueError, KeyError, TypeError) as error:
        return f"Invalid ({error})"
    except (OSError, subprocess.SubprocessError) as error:
        return f"Not verified ({error})"
    return "Validated (effective project policy and discovery; not a registry signature or bootc deployment test)"


def check_trust(*, quiet=False):
    local, uncertain = inspect_local_trust()
    if not quiet:
        image, image_uncertain = inspect_image_trust()
        if uncertain or image_uncertain:
            migration = "Unknown (inspection incomplete)"
        elif local and image:
            migration = "Yes (validate image-managed trust before migration)"
        elif local:
            migration = "No (local trust only; switch to the project image first)"
        else:
            migration = "No"
        print(f"Local trust: {trust_presence(local, uncertain)}")
        print(f"Image-managed trust: {trust_presence(image, image_uncertain)}")
        print(f"Effective signature verification: {effective_trust_status()}")
        print(f"Migration needed: {migration}")
    if local:
        notice("NOTICE: Potential legacy project OS image trust configuration detected.")
    if uncertain:
        notice("NOTICE: The local OS image trust configuration could not be fully inspected.")
        return 2
    return int(local)


def read_timers():
    # Read whether each systemd OS update timer is enabled at boot and currently active.
    states = {}
    for timer in TIMERS:
        output = run("systemctl", "show", "-p", "LoadState", "-p", "UnitFileState",
                     "-p", "ActiveState", timer, capture=True).stdout
        fields = dict(line.split("=", 1) for line in output.splitlines() if line)
        load = fields.get("LoadState")
        state = fields.get("UnitFileState", ""), fields.get("ActiveState")
        if not ((load == "not-found" and state == MISSING)
                or (load in ("loaded", "masked") and state == MASKED)
                or (load == "loaded" and state in NORMAL)):
            raise Error(f"Unexpected update timer state for {timer}: {load}, {state}. Review manually.")
        states[timer] = state
    return states


def check_update_services():
    # Failed services can be stopped. Preserve their diagnostics, but reject running
    # or transitioning services and any remaining systemd-tracked service processes.
    for service in SERVICES:
        output = run("systemctl", "show", "--all", "-p", "ActiveState", "-p", "MainPID",
                     "-p", "ControlPID", service, capture=True).stdout
        fields = dict(line.split("=", 1) for line in output.splitlines() if line)
        state = fields.get("ActiveState")
        if (state not in ("inactive", "failed") or fields.get("MainPID") != "0"
                or fields.get("ControlPID") != "0"):
            raise Error(f"Update service {service} is not confirmed stopped ({state!r}). "
                        "Wait for it to finish safely and retry.")
        if state == "failed":
            notice(f"Update service {service} is failed but stopped. Review its failure with systemctl status.")


def suspended(states):
    # Calculate the settings needed to disable and stop OS update timers without changing missing or masked timers.
    return {unit: ("disabled", "inactive") if state in NORMAL else state
            for unit, state in states.items()}


def set_timers(target):
    # Set and verify the enabled and active states of the systemd OS update timers.
    # Leave missing or masked timer units unchanged.
    current = read_timers()
    for timer, state in current.items():
        wanted = target[timer]
        if state != wanted and (state not in NORMAL or wanted not in NORMAL):
            raise Error(f"Installed or masked state changed for {timer}. Review manually.")

    for timer, (enabled, active) in target.items():
        old_enabled, old_active = current[timer]
        if old_active == "active" and active == "inactive":
            run("systemctl", "stop", timer)
        if old_enabled != enabled:
            run("systemctl", "enable" if enabled == "enabled" else "disable", timer)
    for timer, (_, active) in target.items():
        if active == "active" and current[timer][1] != "active":
            run("systemctl", "start", timer)
    actual = read_timers()
    if actual != target:
        show_timers("Observed automatic update timer states", actual)
        raise Error("Automatic update timer settings do not match the requested state.")


def show_timers(title, states):
    notice(title)
    for timer, (enabled, active) in states.items():
        notice(f"  {timer}: {enabled or 'not installed'}, {active}")


def recover_timers(original, *, persistent=False):
    # After a failure, try to disable and stop automatic OS update timers and report how to restore them.
    try:
        set_timers(suspended(original))
        check_update_services()
        notice("Automatic update timers are suspended.")
    except (Error, OSError, subprocess.SubprocessError) as error:
        notice(f"Could not confirm automatic update suspension: {error}")
        try:
            show_timers("Observed update timers", read_timers())
        except (Error, OSError, subprocess.SubprocessError) as inspection:
            notice(f"Inspect timer states manually: {inspection}")
    if persistent:
        notice(f"Original timer states are retained at {UPDATE_RECORD}.")
        notice("After resolving the problem, rerun disable-updates to suspend or restore-updates to resume.")
    else:
        show_timers("Original update timer states", original)
        notice("Review the failure and validate effective trust before restoring those settings manually.")


def read_update_record():
    # Read saved OS update timer settings from /var/lib/aurora-dx-nix/automatic-updates.json.
    # Validate the file's ownership, permissions and contents before using them for restoration.
    metadata(UPDATE_RECORD.parent, directory=True)
    info = metadata(UPDATE_RECORD)
    if info is None:
        return None
    if info.st_gid != 0 or stat.S_IMODE(info.st_mode) != 0o600:
        raise Error(f"Expected root:root mode 0600 at {UPDATE_RECORD}")
    record = json.loads(UPDATE_RECORD.read_text())
    allowed = [list(state) for state in NORMAL | {MASKED, MISSING}]
    if (not isinstance(record, dict) or record.keys() != set(TIMERS)
            or any(value not in allowed for value in record.values())):
        raise Error(f"Invalid timer state record at {UPDATE_RECORD}. Review manually.")
    return {unit: tuple(record[unit]) for unit in TIMERS}


def manage_updates(*, disable):
    # Disable automatic OS updates and save the original timer settings across reboots,
    # or restore those settings and remove the saved file.
    original = read_update_record()
    if original is None and not disable:
        print("No saved automatic update settings to restore.")
        return
    check_update_services()
    if original is None:
        original = read_timers()
        UPDATE_RECORD.parent.mkdir(mode=0o700, exist_ok=True)
        atomic_write(UPDATE_RECORD, (json.dumps(original, indent=2) + "\n").encode())
        directory = os.open(UPDATE_RECORD.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    show_timers("Saved automatic update timer states", original)
    try:
        set_timers(suspended(original) if disable else original)
        if disable:
            check_update_services()
    except BaseException:
        recover_timers(original, persistent=True)
        raise
    if not disable:
        UPDATE_RECORD.unlink()
    print("Automatic updates suspended." if disable else "Automatic update timer settings restored.")


@contextmanager
def pause_updates():
    # Temporarily stop and disable automatic OS update timers during a trust or image-switch operation.
    # Restore the previous settings on success; attempt to keep updates disabled on failure.
    check_update_services()
    original = read_timers()
    if (saved := read_update_record()) is not None and original != suspended(saved):
        raise Error("The saved suspension differs from this deployment. Review and rerun disable-updates.")
    show_timers("Original automatic update timer states", original)
    try:
        set_timers(suspended(original))
        check_update_services()
        yield
        set_timers(original)
    except BaseException:
        recover_timers(saved if saved is not None else original, persistent=saved is not None)
        raise


def ensure_switch_suspension():
    # A stock-to-project switch needs persistent suspension across the reboot.
    # A saved suspension is checked by pause_updates before any switch takes place.
    if read_update_record() is not None:
        return True
    status = json.loads(run("bootc", "status", "--json", capture=True).stdout)
    booted = status["status"]["booted"]
    if not booted or not booted.get("image"):
        raise Error("Cannot identify the booted OS image. Review bootc status before switching.")
    ref = booted["image"]["image"]
    if not isinstance(ref, str) or not ref:
        raise Error("Cannot identify the booted OS image. Review bootc status before switching.")
    if ref.split("@")[0].split(":")[0] in REPOS:
        return True

    notice("Initial project OS image switch detected.")
    notice("Automatic OS updates should remain suspended until the new OS image and its")
    notice("signature verification configuration have been validated.")
    if not confirm("Suspend automatic OS updates and continue?", default_yes=True):
        notice("Image switch cancelled. No update settings were changed or image staged.")
        return False
    manage_updates(disable=True)
    return True


def remind_restore_updates():
    if read_update_record() is not None:
        notice("Automatic OS updates remain suspended.")
        notice("After validating the booted image and effective trust, restore the previous")
        notice("settings if normal updates should resume:")
        notice("  sudo -H /usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py restore-updates")
        notice("Keep updates suspended if required for controlled testing.")


def validate_root_settings():
    # Require HOME to point to the root user's normal home directory and reject container configuration overrides.
    # Check local configuration directory ownership and permissions, and require SELinux enforcing.
    overrides = ("XDG_CONFIG_HOME", "CONTAINERS_POLICY_JSON", "CONTAINERS_POLICY",
                 "CONTAINERS_REGISTRIES_CONF", "CONTAINERS_REGISTRIES_CONF_DIR",
                 "REGISTRY_AUTH_FILE", "CONTAINER_HOST", "CONTAINER_CONNECTION")
    root_home = Path(pwd.getpwuid(0).pw_dir)
    if os.environ.get("HOME") != str(root_home) or any(os.environ.get(var) for var in overrides):
        raise Error("Review nonstandard root container settings before running this command (use sudo -H).")
    for name in ("policy.json", "registries.d"):
        if present(root_home / ".config/containers" / name):
            raise Error(f"Review the root container override for {name} first.")
    for directory in LOCAL_DIRS:
        metadata(directory, directory=True)
    if run("getenforce", capture=True).stdout.strip() != "Enforcing":
        raise Error("SELinux must be enforcing.")


def verify_key(data):
    # Check the image-signing public key against the approved SHA-256 checksum.
    if hashlib.sha256(data).hexdigest() != KEY_SHA256:
        raise Error("Public key does not match the approved SHA-256.")


def scoped(scope, repo):
    # Check whether a container configuration rule applies to the repository or a specific tag, digest or subpath.
    return scope == repo or scope.startswith((repo + ":", repo + "@", repo + "/"))


def docker_policy(policy):
    # Check Aurora's default container signature rules and return the rules for Docker-format registries.
    docker = policy["transports"]["docker"]
    if (not isinstance(docker, dict) or policy.get("default") != [{"type": "reject"}]
            or docker.get("") != [{"type": "insecureAcceptAnything"}]):
        raise Error("Expected Aurora global reject and Docker fallback policy.")
    return docker


def project_rule(key):
    # Create a rule requiring a Sigstore signature from the approved key and a matching image repository.
    return [{"type": "sigstoreSigned", "keyPath": str(key),
             "signedIdentity": {"type": "matchRepository"}}]


def verify_project_rules(docker, key, *, allow_missing=False):
    # Check signature rules for both project image repositories and reject conflicting tag, digest or subpath rules.
    for repo in REPOS:
        if any(scope != repo and scoped(scope, repo) for scope in docker):
            raise Error(f"Conflicting scoped signature policy for {repo}")
        if docker.get(repo) != project_rule(key) and (not allow_missing or repo in docker):
            raise Error(f"Unexpected signature policy for {repo}")


def verify_discovery_file(path, repo):
    # Check that this YAML file enables Sigstore attachments for exactly the expected image repository.
    # Accept ordinary YAML formatting differences after Skopeo has validated the configuration.
    text = path.read_text()
    lines = [line.split("#", 1)[0].rstrip() for line in text.splitlines()]
    document = "\n".join(line for line in lines if line.strip())
    document = document.removeprefix("---\n").removesuffix("\n...")
    keys = [rf"""(?:{re.escape(key)}|"{re.escape(key)}"|'{re.escape(key)}')"""
            for key in ("docker", repo, "use-sigstore-attachments")]
    pattern = rf"{keys[0]} *:\n( +){keys[1]} *:\n\1 +{keys[2]} *: +(?:true|True|TRUE)"
    if not re.fullmatch(pattern, document):
        raise Error(f"Unexpected project discovery configuration at {path}")


def native_probe(work, *, policy=None, prefix=()):
    # Use Skopeo to check that the container signature policy and registries.d configuration can be loaded.
    # Block the test registry so the check does not contact the network.
    config = work / "registries.conf"
    config.write_text(f'[[registry]]\nlocation = "{BLOCKED}"\nblocked = true\n')
    option = ("--policy", policy) if policy else ()
    result = run(*prefix, "skopeo", "--registries-conf", config, *option, "--debug",
                 "--command-timeout", "5s", "copy", "--src-no-creds", PROBE,
                 f"dir:{work / 'probe'}", capture=True, check=False)
    messages = []
    for line in result.stderr.splitlines():
        quoted = re.search(r'\blevel=(?:debug|fatal) msg=("(?:\\.|[^"\\])*")$', line)
        messages.append(json.loads(quoted[1]) if quoted else line)
    terminal = re.sub(r"^(?:Error: |FATA\[\d+\]\s+)", "", messages[-1]) if messages else ""
    expected = f"initializing source {PROBE}: registry {BLOCKED} is blocked in "
    location = terminal.removeprefix(expected)
    paths = re.fullmatch(r'one of \[("(?:\\.|[^"\\])*")(?: "(?:\\.|[^"\\])*")*\]', location)
    correct_source = (json.loads(paths[1]) == str(config) if paths else
                      location == str(config) or location.startswith(f"{config} or /"))
    if not result.returncode or not terminal.startswith(expected) or not correct_source:
        raise Error(f"Native policy or registry discovery validation failed: {terminal or 'no diagnostic'}")
    return messages


def verify_discovery(messages, expected, *, allow_missing=False):
    # Use Skopeo diagnostics to identify the signature-discovery files it loaded and check for conflicting repository rules.
    loaded = set()
    dirs = set()
    for line in messages:
        _, marker, path = line.partition("Reading registries signature storage configuration from ")
        if marker:
            loaded.add(Path(json.loads(path)))
        _, marker, path = line.partition("Using registries.d directory ")
        if marker:
            dirs.add(Path(json.loads(path) if path.startswith('"') else path))
    if not loaded:
        # Older Skopeo versions report the registries.d directory instead of individual YAML files.
        if len(dirs) != 1 or not dirs <= {base / "registries.d" for base in (CONTAINERS, VENDOR)}:
            raise Error("Cannot identify native registry signature discovery configuration.")
        loaded = set(next(iter(dirs)).glob("*.yaml"))

    required = set(expected.values())
    if not allow_missing and not required <= loaded:
        raise Error("Native discovery did not load: " + ", ".join(map(str, sorted(required - loaded))))
    for repo, path in expected.items():
        if path in loaded:
            verify_discovery_file(path, repo)

    # Skopeo rejects malformed YAML and duplicate repository entries. Also reject project repository
    # entries in other loaded files, including tag or digest overrides, and YAML encodings
    # that could conceal such entries from a text search.
    scopes = "|".join(map(re.escape, REPOS))
    for path in sorted(loaded - required):
        content = "\n".join(line for line in path.read_text().splitlines()
                            if not line.lstrip().startswith("#"))
        if re.search(rf"(?:{scopes})(?![\w.-])", content) or "\\" in content or "!" in content:
            raise Error(f"Review possible conflicting or encoded project discovery in {path}")


def validate_trust_files(base, key):
    # Check image-signature verification files for safe permissions, correct SELinux labels,
    # the approved public key and the required repository signature rules.
    policy = base / "policy.json"
    paths = (policy, key, *discovery_paths(base).values())
    for path in paths:
        info = metadata(path)
        if not info or (base == VENDOR and (info.st_gid != 0 or stat.S_IMODE(info.st_mode) != 0o644)):
            raise Error(f"Missing or unexpected signature verification file: {path}")
    run("matchpathcon", "-V", *paths)
    verify_key(key.read_bytes())
    config = json.loads(policy.read_text())
    verify_project_rules(docker_policy(config), key)
    if base == VENDOR and str(LOCAL_KEY) in json.dumps(config):
        raise Error("Image policy references the legacy local public key.")


def backup_file(source, target):
    # Copy a file with its attributes intact and verify that the backup matches the original contents.
    run("cp", "-a", "--", source, target)
    if target.read_bytes() != source.read_bytes():
        raise Error(f"Backup verification failed for {source}")


def install_trust(key, work):
    # Install or validate local image-signature verification on Aurora systems without image-provided trust.
    # Install the signature policy only after validating signature discovery with the approved key.
    if any(present(path) for path in (VENDOR_KEY, *discovery_paths(VENDOR).values())):
        raise Error("Built-in signature verification configuration is present. Use image-managed trust.")
    for path in (*LEGACY_FILES, POLICY_BACKUP):
        metadata(path)
    source = LOCAL_POLICY if present(LOCAL_POLICY) else VENDOR_POLICY
    if not metadata(source):
        raise Error("No supported container signature policy found.")
    for path in (VENDOR_POLICY, FACTORY_POLICY):
        if metadata(path):
            docker = json.loads(path.read_text())["transports"]["docker"]
            if not isinstance(docker, dict) or any(scoped(scope, repo) for scope in docker for repo in REPOS):
                raise Error(f"Review built-in project signature policy at {path}")

    if present(LOCAL_KEY) and LOCAL_KEY.read_bytes() != key:
        raise Error(f"Conflicting public key at {LOCAL_KEY}")

    expected = discovery_paths(CONTAINERS)
    verify_discovery(native_probe(work), expected, allow_missing=True)
    for repo, path in expected.items():
        if present(path):
            verify_discovery_file(path, repo)

    original = json.loads(source.read_text())
    docker = docker_policy(original)
    verify_project_rules(docker, LOCAL_KEY, allow_missing=True)
    docker.update({repo: project_rule(LOCAL_KEY) for repo in REPOS})
    candidate = work / "policy.json"
    candidate.write_text(json.dumps(original, indent=4) + "\n")

    files = {path: f"docker:\n  {repo}:\n    use-sigstore-attachments: true\n".encode()
             for repo, path in expected.items()}
    for path, data in {LOCAL_KEY: key, **files}.items():
        if not present(path):
            if not path.parent.is_dir():
                run("install", "-d", "-m", "0755", path.parent)
            atomic_write(path, data, 0o644)
        run("restorecon", path)
    verify_discovery(native_probe(work, policy=candidate), expected)

    # Install the checked signature policy last and retain the first backup of the administrator's local policy.
    if json.loads(source.read_text()) != original or not present(LOCAL_POLICY):
        if present(LOCAL_POLICY) and not present(POLICY_BACKUP):
            backup_file(LOCAL_POLICY, POLICY_BACKUP)
        atomic_write(LOCAL_POLICY, candidate.read_bytes(), 0o644)
    run("restorecon", LOCAL_POLICY)
    validate_trust_files(CONTAINERS, LOCAL_KEY)
    if json.loads(LOCAL_POLICY.read_text()) != original:
        raise Error("Installed signature policy differs from the validated policy.")
    verify_discovery(native_probe(work), expected)
    print("Installed and validated local signature verification for both project repositories.")


def deployment_state():
    # Read the running and configured OS image references from bootc status.
    # Require project images with signature enforcement and no staged deployment or queued rollback.
    status = json.loads(run("bootc", "status", "--json", capture=True).stdout)
    configured, state = status["spec"]["image"], status["status"]
    booted = state["booted"]["image"]
    for ref in (configured, booted["image"]):
        if (ref["transport"] != "registry" or ref["signature"] != "containerPolicy"
                or ref["image"].split("@")[0].split(":")[0] not in REPOS):
            raise Error("Boot and configure a project registry image in containerPolicy mode first.")
    digest = booted["imageDigest"]
    if (state["staged"] is not None or state["rollbackQueued"] is not False
            or not re.fullmatch(r"sha256:[a-f0-9]{64}", digest)):
        raise Error("Migration requires a valid booted digest with no staged deployment or queued rollback.")
    return configured, booted["image"], digest


def isolated_view(work, paths):
    # Use copied configuration directories in a private mount namespace to simulate removing local trust files.
    # This leaves the actual files untouched while validating the image-provided settings.
    mounts = []
    for directory in (CONTAINERS, LOCAL_KEY.parent):
        if directory.is_dir():
            copy = work / ("copy-" + directory.parent.name + "-" + directory.name)
            run("cp", "-a", "--", directory, copy)
            for path in paths:
                if path.is_relative_to(directory):
                    (copy / path.relative_to(directory)).unlink()
            mounts += [copy, directory]
    return ("unshare", "--mount", "--propagation", "private", "--", "bash", "-ec",
            'while [ "$1" != -- ]; do mount --bind -- "$1" "$2"; shift 2; done; shift; exec "$@"',
            "bash", *mounts, "--")


def migrate_to_image_trust(work):
    # Validate the image-provided signature verification settings before asking permission to remove local overrides.
    # Back up local files before removal and attempt to restore them if migration fails.
    if present(FACTORY_POLICY):
        raise Error(f"Review the factory policy at {FACTORY_POLICY} first.")
    initial = deployment_state()
    validate_trust_files(VENDOR, VENDOR_KEY)
    paths = [path for path in LEGACY_FILES if metadata(path)]
    expected = discovery_paths(VENDOR)
    if not paths:
        verify_discovery(native_probe(work), expected)
        if deployment_state() != initial:
            raise Error("Deployment state changed during validation.")
        print(f"Image-managed signature verification validated on {initial[2]}.")
        return True

    verify_discovery(native_probe(work, prefix=isolated_view(work, paths)), expected)
    notice("Migration uses the signature verification settings maintained by your signed OS image.")
    notice("These local files will be backed up and removed. Their customizations will cease to apply:")
    for path in paths:
        notice(f"  {path}")
    if not confirm("Continue with migration?"):
        notice("Migration cancelled. Local trust files were left in place.")
        return False

    if deployment_state() != initial:
        raise Error("Deployment state changed during confirmation.")
    backup = Path(mkdtemp(prefix="aurora-image-trust-migration.", dir="/var/lib"))
    copies = {path: backup / path.relative_to("/") for path in paths}
    for path, copy in copies.items():
        metadata(path)
        copy.parent.mkdir(parents=True, exist_ok=True)
        backup_file(path, copy)
    print(f"Signature verification configuration backup: {backup}", flush=True)

    removing = []
    try:
        for path, copy in copies.items():
            if not metadata(path) or path.read_bytes() != copy.read_bytes():
                raise Error(f"Local verification file changed before removal: {path}")
            removing.append(path)
            path.unlink()
        verify_discovery(native_probe(work), expected)
        if any(map(present, LEGACY_FILES)):
            raise Error("Unexpected remaining local trust override.")
        if deployment_state() != initial:
            raise Error("Deployment state changed during migration.")
    except BaseException:
        for path in reversed(removing):
            try:
                if not present(path):
                    run("cp", "-a", "--", copies[path], path)
                if not metadata(path) or path.read_bytes() != copies[path].read_bytes():
                    raise Error(f"Original contents not restored at {path}")
            except (Error, OSError, subprocess.SubprocessError) as error:
                notice(f"Could not restore {path}: {error}. Use the backup at {backup}.")
        notice(f"Migration recovery backup: {backup}")
        raise
    print(f"Image-managed signature verification validated on {initial[2]}.")
    return True


def private_access(image):
    # Check private GHCR image access using bootc's credential-file search order.
    # If authorization is missing, offer Podman login and save credentials to /etc/ostree/auth.json.
    auth = next((path for path in AUTH_FILES if present(path)), None)

    def authorized(authfile):
        # Check whether Skopeo can read the private image manifest; distinguish authorization failures from other errors.
        option = ("--authfile", authfile) if authfile else ("--no-creds",)
        result = run("skopeo", "--command-timeout", "30s", "inspect", "--raw",
                     "--tls-verify=true", *option, f"docker://{image}", capture=True, check=False)
        if result.returncode == 0:
            return True
        # Do not print Skopeo error output because it might contain credentials.
        if re.search(r"\b(?:unauthorized|authentication required|insufficient[_ ]scope|"
                     r"denied:|requested access to the resource is denied|"
                     r"status(?: code)?[: ]+40[13]\b)", result.stderr, re.I):
            return False
        raise Error("Could not read the private image manifest. Check registry connectivity, TLS and the image tag.")

    if auth and auth == AUTH_FILE:
        metadata(auth.parent, directory=True)
        info = metadata(auth)
        if not info or info.st_gid != 0 or stat.S_IMODE(info.st_mode) != 0o600:
            raise Error(f"Review {auth}. Expected a root:root authentication file with mode 0600.")
    if authorized(auth):
        return
    if auth == AUTH_FILES[0]:
        raise Error(f"Private GHCR authorization failed. Resolve the credential source at {auth} first.")
    notice("GHCR authorization is required for the private project image.")
    if not sys.stdin.isatty():
        raise Error("Interactive GHCR login requires a terminal. Run the image switch interactively.")

    metadata(AUTH_FILE.parent, directory=True)
    if not AUTH_FILE.parent.is_dir():
        run("install", "-d", "-m", "0755", AUTH_FILE.parent)
    if not present(AUTH_FILE):
        atomic_write(AUTH_FILE, b'{"auths":{}}\n')
    notice(f"Starting interactive GHCR login. Authorization will be saved to {AUTH_FILE}.")
    notice("At the Password: prompt, enter the approved GitHub personal access token (classic)")
    notice("for WayneSherman with only the read:packages scope, not the GitHub account password.")
    notice("This token is for accessing the private bootc image in the GitHub Container Registry")
    notice("(GHCR), not for accessing the workstation Git repository.")
    run("podman", "login", "--tls-verify=true", "--authfile", AUTH_FILE,
        "--username", "WayneSherman", "ghcr.io")
    run("chown", "root:root", AUTH_FILE)
    run("chmod", "0600", AUTH_FILE)
    if not authorized(AUTH_FILE):
        raise Error("GHCR login did not grant access to the private project image.")


def switch(image, work):
    # Validate the active image-signature verification configuration, check private registry access if needed,
    # and use bootc to stage the selected OS image with signature enforcement.
    base, key = (CONTAINERS, LOCAL_KEY) if metadata(LOCAL_POLICY) else (VENDOR, VENDOR_KEY)
    validate_trust_files(base, key)
    verify_discovery(native_probe(work), discovery_paths(base))
    if image == f"{TEST}:test":
        private_access(image)
    check_update_services()
    run("bootc", "switch", "--enforce-container-sigpolicy", image)


def interrupted(signum, _frame):
    # Exit on SIGHUP, SIGINT or SIGTERM so pending recovery and cleanup can run.
    notice(f"Interrupted by {signal.Signals(signum).name}.")
    raise SystemExit(128 + signum)


def main():
    # Parse subcommands, require administrative privileges where needed, and prevent concurrent bootstrap changes.
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    install = commands.add_parser("install-trust", help="Install the approved local image trust configuration")
    install.add_argument("public_key", type=Path)
    for command, help_text in (
        ("switch-main", "Stage the signed public project image"),
        ("switch-test", "Stage the signed private project image"),
        ("disable-updates", "Save and suspend automatic OS updates"),
        ("restore-updates", "Restore the saved automatic update timer settings"),
        ("migrate-to-image-trust", "Validate image-managed trust and offer to remove local overrides"),
        ("check-trust", "Report project trust status without modifying the system"),
    ):
        subcommand = commands.add_parser(command, help=help_text)
        if command == "check-trust":
            subcommand.add_argument("--quiet", action="store_true", help="Only report legacy trust warnings and exit status")
    args = parser.parse_args()
    if args.command == "check-trust":
        return check_trust(quiet=args.quiet)

    try:
        if os.geteuid() != 0:
            raise Error(f"Run {args.command} with administrative authorization (sudo -H).")
        os.umask(0o077)
        os.environ.update(PATH="/usr/sbin:/usr/bin:/sbin:/bin", LC_ALL="C")
        for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            signal.signal(sig, interrupted)
        # Use the existing lock file to prevent simultaneous changes by this helper and older versions.
        lock_path = Path("/run/aurora-dx-nix-image-trust.lock")
        with os.fdopen(os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600), "r+") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Error("Another OS image bootstrap operation is running.") from None
            if args.command in ("disable-updates", "restore-updates"):
                manage_updates(disable=args.command == "disable-updates")
                return 0
            validate_root_settings()
            key = None
            if args.command == "install-trust":
                if not args.public_key.is_file():
                    raise Error("Provide the approved project public key as a readable file.")
                key = args.public_key.read_bytes()
                verify_key(key)
            switching = args.command in ("switch-main", "switch-test")
            if switching and not ensure_switch_suspension():
                return 0
            migrated = False
            with TemporaryDirectory(prefix=".aurora-image-trust.", dir="/var/tmp") as scratch:
                work = Path(scratch)
                with pause_updates():
                    if switching:
                        switch(f"{TEST}:test" if args.command == "switch-test" else f"{MAIN}:latest", work)
                    elif key is not None:
                        install_trust(key, work)
                    else:
                        migrated = migrate_to_image_trust(work)
            if migrated:
                remind_restore_updates()
    except (Error, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        notice(f"OS image bootstrap: {error}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
