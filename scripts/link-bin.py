"""Give Dot and Muse one per-user path to the signed CLI installation."""
import os
from pathlib import Path
import stat

BIN = Path(__file__).resolve().parents[1] / "bin"
DIRECTORY = Path.home() / "Library/Application Support/Narwal Status"


def link_bin(source, directory):
    if source.is_symlink() or not source.is_dir():
        raise SystemExit("Install the CLI in bin/ first.")
    for name in ("narwal-reader", "narwal-status", "narwal-remote"):
        path = source / name
        if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
            raise SystemExit(f"Install {name} first.")
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = directory.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise SystemExit("Expected a private Narwal Status directory owned by this user.")
    link = directory / "bin"
    try:
        link.symlink_to(source, target_is_directory=True)
    except FileExistsError:
        if not link.is_symlink() or link.resolve() != source:
            raise SystemExit("A different bin entry already exists. Check it before changing installations.")


if __name__ == "__main__":
    link_bin(BIN, DIRECTORY)
    print("Local CLI link ready for Dot and Muse.")
