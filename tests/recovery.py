"""Checks the helper for personal files alone, with a temporary home folder and a made-up Podman."""
import hashlib
import io
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

SOURCE = Path(__file__).resolve().parents[1] / "scripts/recovery/workspace_data.py"
PODMAN = r'''#!/usr/bin/env bash
set -eu
dir=$HOME/.volumes
if [[ -n ${XDG_RUNTIME_DIR:-} && ! -d $XDG_RUNTIME_DIR ]]; then echo "Error: lstat $XDG_RUNTIME_DIR: no such file or directory" >&2; exit 125; fi
if [[ $1 == ps ]]; then exit 0; fi
[[ $1 == volume ]]
case "$2" in
  ls) if [[ -d $dir ]]; then ls "$dir"; fi ;;
  inspect)
    case "$4" in
      *Driver*) echo local ;;
      *Options*) echo 0 ;;
      *Labels*) cat "$dir/$5/labels" ;;
      *) exit 77 ;;
    esac ;;
  export)
    if [[ -e "$HOME/fail-export" ]]; then head -c 600 "$dir/$3/content.tar"; echo "Error: no space" >&2; exit 125; fi
    if [[ ${4:-} == --output ]]; then cp "$dir/$3/content.tar" "$5"; else cat "$dir/$3/content.tar"; fi ;;
  create)
    [[ $3 == --label && $4 == "project=test suite" ]]
    mkdir -p "$dir/$5"
    echo '{"project":"test suite"}' > "$dir/$5/labels" ;;
  import)
    if [[ -e "$HOME/fail-import" ]]; then exit 23; fi
    cp "$4" "$dir/$3/content.tar" ;;
  rm) rm -r "${dir:?}/$3" ;;
  *) exit 77 ;;
esac
'''


def write(path, text, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


def helper(home, folder, *args, error=None, session=None):
    # The disks of this computer are none of the test's business.
    code = SOURCE.read_text().replace("/etc/wsl-disks.json", f"{work}/disks.json").replace("/proc/self/mountinfo", f"{work}/mounts").replace("PATIENCE = 60", "PATIENCE = 2")
    result = subprocess.run(["python3", "-I", "-B", "-", *args], input=code, cwd=folder, capture_output=True, text=True,
                            env={"HOME": str(home), "PATH": f"{tools}:/usr/bin:/bin", "LC_ALL": "C.UTF-8", **({"XDG_RUNTIME_DIR": str(session)} if session else {})})
    if error is None:
        assert result.returncode == 0, result.stderr
    else:
        assert result.returncode and error in result.stderr, result.stdout + result.stderr
    assert not list(home.glob(".wsl-recovery.*"))
    return result.stdout


def tree(folder):
    return {str(p.relative_to(folder)): os.readlink(p) if p.is_symlink() else p.read_text() if p.is_file() else None
            for p in folder.rglob("*") if ".volumes" not in p.parts and p.name != "fail-import"}


with tempfile.TemporaryDirectory() as work:
    work = Path(work)
    tools = work / "tools"
    write(tools / "podman", PODMAN, 0o700)
    home = work / "home/tester"
    for name, text in {".ssh/id_ed25519": "key", ".ssh/known_hosts": "hosts", ".claude/settings.json": "claude", ".claude.json": "state",
                       ".codex/config.toml": "codex", ".codex/tmp/stale": "no", ".config/gh/hosts.yml": "login", ".config/other/file": "other",
                       ".config/systemd/user/a.service": "unit", "projects/app/main.py": "code", "notes with space.txt": "notes",
                       ".cache/big": "no", ".bashrc": "own"}.items():
        write(home / name, text)
    (home / "projects/link").symlink_to("app/main.py")
    os.link(home / "notes with space.txt", home / "projects/second-name")  # One file with two names
    write(home / ".volumes/db/labels", '{"project":"test suite"}')
    with tarfile.open(home / ".volumes/db/content.tar", "w") as volume:
        entry = tarfile.TarInfo("data")
        entry.size = 8
        volume.addfile(entry, io.BytesIO(b"database"))

    # Two external disks are connected, and Linux knows the file of one of them.
    system = os.stat("/").st_dev
    row = "1 1 {} {} {} rw - ext4 {} rw\n".format
    write(work / "mounts", row(f"{os.major(system)}:{os.minor(system)}", "/", "/", "/dev/sdc") + row("0:9", "/", "/dev/shm", "none")
          + row("250:1", "/", "/data", "/dev/sde") + row("250:2", "/", "/other", "/dev/sdf") + row("250:3", "/part", "/bound", "/dev/sdg")
          + row("250:4", "/", "/mnt/wsl/tool", "/dev/sdh"))
    write(work / "disks.json", '{"disks": [{"folder": "/data", "path": "D:/data.vhdx"}]}')

    # Saving
    saved = work / "saved"
    saved.mkdir()
    helper(home, saved, "capture", "missing", error="There is no missing in")
    shutil.rmtree(saved)
    saved.mkdir()
    helper(home, saved, "list", "missing", error="There is no missing in")
    said = helper(home, saved, "list", "projects")
    assert not any(saved.iterdir()) and "Podman volume db" in said, said
    assert not helper(home, saved, "capture", "projects")
    assert (saved / "home-paths").read_text().splitlines()[1:] == [
        ".ssh", ".config/gh", ".config/systemd/user", ".codex", ".claude", ".claude.json", "projects"], said
    behind = said.split("Add them with -Include:")[1].split("\n")
    assert (saved / "disks").read_text() == "/data  D:/data.vhdx, with Auto-mount\n/other\n" and "disks are not in the backup" in said, said
    assert [line.strip() for line in behind if line] == [".bashrc", ".config/other", ".volumes", "notes with space.txt"], said
    helper(home, saved, "capture", error="Linux cannot reach the backup folder")
    # Each file has the SHA-256 of what was given to the drive.
    for proof in saved / "lists.sha256", saved / "volumes/db.sha256":
        rows = [line.split("  ") for line in proof.read_text().splitlines()]
        assert len(rows) > 1 and all(hashlib.sha256((proof.parent / name).read_bytes()).hexdigest() == digest for digest, name in rows), rows
    broken = work / "broken"
    broken.mkdir()
    write(home / "fail-export", "")
    helper(home, broken, "capture", error="Podman could not save the volume db")
    (home / "fail-export").unlink()
    helper(home, saved, "capture", "../other", error="Name files inside your home folder")

    # Podman needs the folder of the session. One that comes late is waited for. Without one, a person learns what to do.
    session = work / "session"
    said = helper(home, saved, "list", session=session, error="your Linux session did not start completely. Close this Linux with wsl --terminate")
    late = subprocess.Popen(["bash", "-c", 'sleep 0.7; mkdir "$0"', str(session)])
    assert "Podman volume db" in helper(home, saved, "list", session=session)
    late.wait()

    # What wsl --export writes: the whole system with its paths from the root
    archive = saved / "CentOS10.tar"
    with tarfile.open(archive, "w") as system:
        system.add(home, arcname="./" + str(home.relative_to("/")))
        pipe = tarfile.TarInfo("./" + str(home.relative_to("/")) + "/projects/pipe")
        pipe.type = tarfile.FIFOTYPE
        system.addfile(pipe)
    new = work / "new/tester"
    write(new / ".ssh/known_hosts", "new hosts")
    write(new / ".claude.json", "state")
    write(new / ".config/gh/own", "keep")
    before = tree(new)
    # The new login can have another home folder. The list says where the files were.
    said = helper(new, saved, "preview", "CentOS10.tar")
    assert tree(new) == before and not (new / ".volumes").exists() and "projects" in said and "db would come back" in said, said
    helper(new, saved, "restore", "other.tar", error="Linux cannot reach other.tar")
    helper(new, saved, "restore", "CentOS10.tar", "typo", error="The backup has no typo")
    before, listed = tree(new), (saved / "home-paths").read_text()
    (saved / "home-paths").write_text(listed.replace(".claude.json", ".claude.jsoo"))
    helper(new, saved, "restore", "CentOS10.tar", error="In the backup folder home-paths is damaged")
    (saved / "home-paths").write_text(listed)
    assert tree(new) == before
    assert tree(new) == before

    # A failed volume does not look finished.
    (new / "fail-import").touch()
    helper(new, saved, "restore", "CentOS10.tar", error="Podman says: code 23 and no reason")
    assert not (new / ".volumes/db").exists() and tree(new) == before
    (new / "fail-import").unlink()
    said = helper(new, saved, "restore", "CentOS10.tar", "notes with space.txt")
    assert (new / ".volumes/db/content.tar").read_bytes() == (home / ".volumes/db/content.tar").read_bytes()
    after = tree(new)
    assert after[".ssh/known_hosts"] == "new hosts" and after[".config/gh/own"] == "keep", after
    assert after["projects/link"] == "app/main.py" and after["projects/second-name"] == "notes", after
    assert (new / ".ssh/id_ed25519").stat().st_mode & 0o777 == 0o600
    aside = [name for name in after if name.startswith("recovered-") and after[name]]
    assert [name.split("/", 1)[1] for name in aside] == [".ssh/known_hosts"] and after[aside[0]] == "hosts" and ".ssh/known_hosts" in said, said
    assert not any(part in name for name in after for part in ("stale", ".cache", ".config/other", "pipe")), after
    assert "1 special files" in said and "turn Auto-mount on again" in said and "D:/data.vhdx" in said, said

    # Again: everything is there, and nothing changes.
    shutil.rmtree(next(new.glob("recovered-*")))
    before = tree(new)
    said = helper(new, saved, "preview", "CentOS10.tar")
    assert tree(new) == before and "exists already and stays" in said

    # A damaged volume
    volume = saved / "volumes/db.tar"
    volume.write_bytes(volume.read_bytes() + b"x")
    shutil.rmtree(new / ".volumes")
    helper(new, saved, "restore", "CentOS10.tar", error="The saved volume db is damaged")
print("[recovery][OK] Personal files and Podman volumes come back, and nothing is replaced")
