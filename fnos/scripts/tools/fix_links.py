"""Normalise the links in a rootfs before it is archived for fnOS.

1. Hard links become relative symlinks to the first path of each inode. Mesa
   ships every *_dri.so as one hard-linked file (40+ names on arm64); copying
   them instead would add hundreds of MB, and fnOS shares may refuse hard links.
2. Absolute symlink targets ("/usr/bin/mawk") are rewritten relative to the
   link's own directory, and links that resolve nowhere inside the rootfs are
   deleted. Tools that follow links while walking the unpacked rootfs on the
   NAS (as root) then never leave it or trip over dangling links.

Usage: python3 fix_links.py ROOTFS   (prints a summary; exit 1 if any link escapes)
"""
import os
import sys


def resolve_inside(root, link_path, depth=0):
    """Resolve link_path as if ROOT were "/"; return the real path or None."""
    if depth > 40:
        return None
    rel = os.path.relpath(link_path, root)
    parts = [] if rel == "." else rel.split(os.sep)
    resolved = root
    for i, part in enumerate(parts):
        candidate = os.path.join(resolved, part)
        if os.path.islink(candidate):
            target = os.readlink(candidate)
            base = root if target.startswith("/") else resolved
            joined = os.path.normpath(os.path.join(base, target.lstrip("/") if target.startswith("/") else target))
            if os.path.relpath(joined, root).startswith(".."):
                # "../" past "/" stays at "/", as in the kernel.
                joined = root
            resolved = resolve_inside(root, joined, depth + 1)
            if resolved is None:
                return None
        else:
            resolved = candidate
        if i < len(parts) - 1 and not os.path.isdir(resolved):
            return None
    return resolved if os.path.lexists(resolved) else None


def hardlinks_to_symlinks(root):
    first = {}
    replaced = 0
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            path = os.path.join(dirpath, name)
            st = os.lstat(path)
            if not os.path.isfile(path) or os.path.islink(path) or st.st_nlink < 2:
                continue
            key = (st.st_dev, st.st_ino)
            if key not in first:
                first[key] = path
                continue
            os.unlink(path)
            os.symlink(os.path.relpath(first[key], dirpath), path)
            replaced += 1
    return replaced


def main(root):
    root = os.path.realpath(root)
    hardlinks = hardlinks_to_symlinks(root)
    rewritten = removed = 0
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames + filenames:
            path = os.path.join(dirpath, name)
            if not os.path.islink(path):
                continue
            target = os.readlink(path)
            if target.startswith("/"):
                new = os.path.relpath(os.path.join(root, target.lstrip("/")), dirpath)
                os.unlink(path)
                os.symlink(new, path)
                rewritten += 1
            if resolve_inside(root, path) is None:
                os.unlink(path)
                removed += 1

    escaping = []
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames + filenames:
            path = os.path.join(dirpath, name)
            if os.path.islink(path):
                real = os.path.realpath(path)
                if os.path.relpath(real, root).startswith("..") or os.readlink(path).startswith("/"):
                    escaping.append(path)
    print(f"links: {hardlinks} hard links -> symlinks, {rewritten} symlinks made relative,"
          f" {removed} dangling removed, {len(escaping)} escaping")
    for path in escaping[:20]:
        print(f"  escapes: {path} -> {os.readlink(path)}")
    return 1 if escaping else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
