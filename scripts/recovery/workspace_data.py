"""Personal files and Podman volumes for a new installation of Linux.

wsl-backup.ps1 runs this as your Linux user, in the backup folder on Windows:
  list [PATH...]                 Show what a new installation gets back, and what it does not
  capture [PATH...]              Save Podman volumes and the list of files to bring back
  preview|restore TAR [PATH...]  Show or bring back what the list names
"""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time

# What comes back by itself. Add more with -Include.
ITEMS = (".ssh", ".gitconfig", ".config/git", ".config/gh", ".config/systemd/user", ".codex", ".claude", ".claude.json")
# Not worth a line in the list of files that stay behind
ORDINARY = {".bash_logout", ".bash_history", ".cache", ".sudo_as_admin_successful", ".motd_shown", ".lesshst", ".wget-hsts"}
SKIP = (PurePosixPath(".codex/tmp"),)
PATIENCE = 60  # Seconds that a session may take to start


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def keep(path, pieces):
    """Writes the pieces and waits until the drive has them. Returns the SHA-256 of what was given, not of what the drive made of it."""
    given = hashlib.sha256()
    with path.open("wb") as stream:
        for piece in pieces:
            given.update(piece)
            stream.write(piece)
        stream.flush()
        os.fsync(stream.fileno())
    return f"{given.hexdigest()}  {path.name}\n"


def podman(*args):
    """Podman works in the folder of your session. On a busy computer that folder can come later than the login."""
    session = os.environ.get("XDG_RUNTIME_DIR", "")
    end = time.monotonic() + PATIENCE
    while session and not os.path.isdir(session) and time.monotonic() < end:
        time.sleep(1)
    done = subprocess.run(["podman", *args], capture_output=True, text=True)
    if done.returncode:
        said = [line for line in done.stderr.splitlines() if line.strip()] or [f"code {done.returncode} and no reason"]
        why = ("your Linux session did not start completely. Close this Linux with wsl --terminate and its name, then start the same again"
               if session and not os.path.isdir(session) else "it reported a problem")
        raise ValueError(f"Podman does not work now, because {why}. Podman says: {said[-1]}")
    return done.stdout.strip()


def relative(name):
    path = PurePosixPath(name)
    require(path.parts and not path.is_absolute() and ".." not in path.parts,
            f"Name files inside your home folder, such as projects. This does not work: {name}")
    return path


def inside(path, roots):
    return any(path.is_relative_to(root) for root in roots)


# External disks. They are not in the backup, but a new installation doesn't know them.

def disks_here():
    try:
        saved = json.loads(Path("/etc/wsl-disks.json").read_text())["disks"]
        places = {item["folder"]: f"{item['path']}, with Auto-mount" for item in saved}
    except (OSError, ValueError, KeyError, TypeError):
        places = {}
    system = os.stat("/").st_dev
    for line in Path("/proc/self/mountinfo").read_text().splitlines():
        _, _, number, start, folder, *rest = line.split()
        source = rest[rest.index("-") + 2]
        if (source.startswith("/dev/sd") and start == "/" and not folder.startswith("/mnt/wsl")
                and os.makedev(*map(int, number.split(":"))) != system):
            places.setdefault(folder, "")
    return [f"{folder}  {file}".rstrip() for folder, file in sorted(places.items())]


def show_disks(bundle):
    listing = bundle / "disks"
    if listing.is_file() and listing.read_text():
        print("These external disks were connected. Connect them again, and turn Auto-mount on again where you use it:")
        for line in listing.read_text().splitlines():
            print(f"  {line}")


# Podman volumes

def volumes_here():
    require(not podman("ps", "-q"), "Stop your running containers first: podman stop --all")
    names = podman("volume", "ls", "--format", "{{.Name}}").splitlines()
    require(all(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", name) for name in names), "A Podman volume has an unusual name")
    return names


def volume_labels(name):
    def field(template):
        return podman("volume", "inspect", "--format", template, name)

    require(field("{{.Driver}}") == "local" and field("{{len .Options}}") == "0",
            f"The Podman volume {name} uses its own driver or options. Back it up yourself first.")
    return json.loads(field("{{json .Labels}}")) or {}


def volume_contents(path):
    # The order and times in an archive change with each export. Compare what counts.
    contents = {}
    with tarfile.open(path, "r:") as archive:
        for member in archive:
            data = None
            if member.isfile():
                with archive.extractfile(member) as stream:
                    data = hashlib.file_digest(stream, "sha256").digest()
            elif member.issym() or member.islnk():
                data = member.linkname
            contents[PurePosixPath(member.name)] = (member.type, member.uid, member.gid, member.mode, data)
    contents.pop(PurePosixPath("."), None)
    return contents


def volume_archive(name):
    with subprocess.Popen(["podman", "volume", "export", name], stdout=subprocess.PIPE) as run:
        yield from iter(lambda: run.stdout.read(1 << 20), b"")
    require(run.returncode == 0, f"Podman could not save the volume {name}. Its message stands above.")


def save_volumes(bundle):
    folder = bundle / "volumes"
    folder.mkdir()
    names = volumes_here() if shutil.which("podman") else []
    for name in names:
        data, meta = folder / f"{name}.tar", folder / f"{name}.labels.json"
        labels = json.dumps(volume_labels(name)).encode()
        keep(folder / f"{name}.sha256", [(keep(data, volume_archive(name)) + keep(meta, [labels])).encode()])
        volume_contents(data)
    return names


def restore_volumes(bundle, preview):
    listing = bundle / "volume-names"
    names = listing.read_text().splitlines() if listing.is_file() else []
    if not names:
        return
    require(shutil.which("podman"), "The backup has Podman volumes, but Podman is not installed. Install Full first.")
    here = volumes_here()
    print("Podman volumes in the backup:")
    for name in names:
        data, meta = (bundle / "volumes" / f"{name}{end}" for end in (".tar", ".labels.json"))
        proof = (bundle / "volumes" / f"{name}.sha256").read_text().splitlines()
        require(proof == [f"{checksum(p)}  {p.name}" for p in (data, meta)], f"The saved volume {name} is damaged")
        if name in here:
            print(f"  {name} exists already and stays as it is. The saved one is {data}")
            continue
        print(f"  {name} " + ("would come back" if preview else "comes back"))
        if preview:
            continue
        labels = [part for key, value in json.loads(meta.read_text()).items() for part in ("--label", f"{key}={value}")]
        podman("volume", "create", *labels, name)
        try:
            podman("volume", "import", name, data)
            with tempfile.TemporaryDirectory() as scratch:
                check = Path(scratch) / "check.tar"
                podman("volume", "export", name, "--output", check)
                require(volume_contents(data) == volume_contents(check), f"The volume {name} differs from the backup after the import")
        except BaseException:
            # A half-filled volume would look finished next time.
            subprocess.run(["podman", "volume", "rm", name], stdout=subprocess.DEVNULL, check=False)
            raise


# Personal files

def left_behind(home, folder, items):
    for path in sorted(folder.iterdir()):
        name = PurePosixPath(path.relative_to(home))
        if path.name in ORDINARY or inside(name, items):
            continue
        if any(item.is_relative_to(name) for item in items):
            yield from left_behind(home, path, items)
        else:
            yield name


def chosen(home, extra):
    for item in extra:
        require(os.path.lexists(home / relative(item)), f"There is no {item} in {home}")
    return [relative(item) for item in dict.fromkeys((*ITEMS, *extra)) if os.path.lexists(home / item)]


def capture(home, bundle, extra):
    items = chosen(home, extra)
    # If WSL cannot reach the Windows folder, it starts somewhere else. That folder is not empty.
    require(not any(bundle.iterdir()), f"Linux cannot reach the backup folder on Windows. It opened {bundle} instead.")
    lists = {"home-paths": (home, *items), "volume-names": save_volumes(bundle), "disks": disks_here()}
    keep(bundle / "lists.sha256", ["".join(keep(bundle / name, [f"{line}\n".encode() for line in lines])
                                           for name, lines in lists.items()).encode()])


def show_plan(home, extra):
    items, disks, names = chosen(home, extra), disks_here(), []
    if shutil.which("podman"):
        names = volumes_here()
        for name in names:
            volume_labels(name)
    elif (home / ".local/share/containers/storage/volumes").exists():
        print("Podman is not installed, but its volumes are still here. They are in the backup and do not come back by themselves.")
    if disks:
        print("These external disks are not in the backup and stay as they are:")
        for line in disks:
            print(f"  {line}")
    print("These come back after the new installation:")
    for line in (*items, *(f"Podman volume {name}" for name in names)):
        print(f"  {line}")
    rest = list(left_behind(home, home, items))
    if rest:
        print("These are in the backup, but do not come back by themselves. Add them with -Include:")
        for name in rest:
            print(f"  {name}")


def extract(archive, source_home, items, stage):
    """Copies the named items out of the backup. Returns what was left out."""
    def plain(name):
        return PurePosixPath(*(part for part in PurePosixPath(name).parts if part not in ("/", ".")))

    def place(member):
        path = plain(member.name)
        if ".." in path.parts or not path.is_relative_to(plain(source_home)):
            return None
        path = path.relative_to(plain(source_home))
        return path if inside(path, items) and not inside(path, SKIP) else None

    def members():
        with tarfile.open(archive, "r:") as source:
            for member in source:
                source.members = []  # A whole Linux system has too many to remember.
                yield source, member

    # A chosen file can be stored as a second name of any other file. Find those first.
    originals = {plain(member.linkname): None for _, member in members() if member.islnk() and place(member)}
    files, others = stage / "home", stage / "others"
    files.mkdir()
    others.mkdir()
    skipped, folders, found = [], [], set()
    for source, member in members():
        path, name = place(member), plain(member.name)
        if path is not None:
            require(not any((files / parent).is_symlink() for parent in path.parents), f"{path} is stored behind a link")
            found.add(path)
            target = files / path
            target.parent.mkdir(parents=True, exist_ok=True)
        elif member.isfile() and name in originals:
            target = others / str(member.offset)
        else:
            continue
        if member.isdir():
            target.mkdir(exist_ok=True)
            folders.append((target, member))
        elif member.isfile():
            with source.extractfile(member) as stream, target.open("xb") as output:
                shutil.copyfileobj(stream, output, 1 << 20)
            target.chmod(member.mode & 0o777)
            os.utime(target, (member.mtime, member.mtime))
            if name in originals:
                originals[name] = target
        elif member.issym():
            target.symlink_to(member.linkname)
        elif member.islnk() and originals.get(plain(member.linkname)):
            shutil.copy2(originals[plain(member.linkname)], target)
        else:
            skipped.append(path)
    for folder, member in reversed(folders):
        folder.chmod(member.mode & 0o777 | 0o700)
        os.utime(folder, (member.mtime, member.mtime))
    return skipped, [item for item in items if not any(path.is_relative_to(item) for path in found)]


def same(one, two):
    a, b = one.lstat(), two.lstat()
    if stat.S_IFMT(a.st_mode) != stat.S_IFMT(b.st_mode):
        return False
    if one.is_symlink():
        return os.readlink(one) == os.readlink(two)
    return one.is_file() and a.st_size == b.st_size and checksum(one) == checksum(two)


def merge(source, target, aside, preview, result):
    if not os.path.lexists(target):
        result["new"].append(target)
        if not preview:
            target.parent.mkdir(parents=True, exist_ok=True)
            source.rename(target)
    elif all(path.is_dir() and not path.is_symlink() for path in (source, target)):
        for child in sorted(source.iterdir()):
            merge(child, target / child.name, aside / child.name, preview, result)
    elif not same(source, target):
        result["aside"].append(target)
        if not preview:
            aside.parent.mkdir(parents=True, exist_ok=True)
            source.rename(aside)


def restore(home, bundle, name, extra, preview):
    archive = bundle / name
    require("/" not in name and archive.is_file(), f"Linux cannot reach {name} on Windows. It opened {bundle} instead.")
    proof = bundle / "lists.sha256"
    if proof.is_file():
        damaged = [line[66:] for line in proof.read_text().splitlines() if checksum(bundle / line[66:]) != line[:64]]
        require(not damaged, f"In the backup folder {', '.join(damaged)} is damaged")
    listing = bundle / "home-paths"
    lines = listing.read_text().splitlines() if listing.is_file() else [str(home), *ITEMS]
    items = [relative(item) for item in dict.fromkeys((*lines[1:], *extra))]
    result = {"new": [], "aside": []}
    aside = home / time.strftime("recovered-%Y%m%d-%H%M%S")
    print("Reading the backup. This takes a few minutes.")
    with tempfile.TemporaryDirectory(prefix=".wsl-recovery.", dir=home) as scratch:
        skipped, missing = extract(archive, PurePosixPath(lines[0]), items, Path(scratch))
        require(not any(str(item) in extra for item in missing), f"The backup has no {', '.join(map(str, missing))} in {lines[0]}")
        restore_volumes(bundle, preview)
        for child in sorted((Path(scratch) / "home").iterdir()):
            merge(child, home / child.name, aside / child.name, preview, result)
        print("This would come back:" if preview else "Back in your home folder:")
        for path in result["new"]:
            print(f"  {path.relative_to(home)}")
    if result["aside"]:
        print("These are different now. The current ones stay. The saved ones "
              + ("would go" if preview else "are") + f" in {aside}:")
        for path in result["aside"]:
            print(f"  {path.relative_to(home)}")
    if skipped:
        print(f"{len(skipped)} special files, such as sockets, were left out.")
    show_disks(bundle)
    print("Nothing was changed." if preview else "Your files are back.")


def main(args):
    os.umask(0o077)
    require(os.getuid() != 0, "Run this as your own Linux user, not as root")
    home, bundle = Path(os.environ["HOME"]).resolve(), Path.cwd()
    if args and args[0] == "list":
        show_plan(home, args[1:])
    elif args and args[0] == "capture":
        capture(home, bundle, args[1:])
    elif len(args) > 1 and args[0] in ("preview", "restore"):
        restore(home, bundle, args[1], args[2:], args[0] == "preview")
    else:
        raise ValueError("Use list, capture, preview TAR or restore TAR")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError, EOFError) as error:
        sys.exit(f"[recovery] {error}")
