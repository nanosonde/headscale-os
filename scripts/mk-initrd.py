#!/usr/bin/env python3
"""Convert an OpenWrt rootfs tarball into a newc cpio initramfs.

    mk-initrd.py <rootfs.tar.gz> <out> [gzip|none]

Compression defaults to gzip. Use "none" for kernels built without any
CONFIG_RD_* decompressor (e.g. OpenWrt armsr/armv8); every kernel with
CONFIG_BLK_DEV_INITRD can unpack an uncompressed cpio.

Works without root/fakeroot: ownership and modes are taken from the tar
headers (the Image Builder writes them as 0:0), and the /dev/console node the
kernel needs before /init runs is synthesised. Output is reproducible for a
given input (sorted entries, fixed inode numbers, gzip mtime 0).
"""
import gzip
import stat
import sys
import tarfile

ALIGN = 4


def pad(n):
    return (ALIGN - n % ALIGN) % ALIGN


class CpioWriter:
    def __init__(self, fh):
        self.fh = fh
        self.ino = 1

    def add(self, name, mode, uid=0, gid=0, mtime=0, data=b"", rdev=(0, 0)):
        name_b = name.encode() + b"\0"
        hdr = "070701" + "".join(
            "%08X" % v
            for v in (
                self.ino, mode, uid, gid, 1, int(mtime), len(data),
                0, 0, rdev[0], rdev[1], len(name_b), 0,
            )
        )
        self.ino += 1
        out = hdr.encode() + name_b
        out += b"\0" * pad(len(out))
        out += data + b"\0" * pad(len(data))
        self.fh.write(out)

    def trailer(self):
        self.ino = 0
        self.add("TRAILER!!!", 0)


def main(src, dst, compression="gzip"):
    entries = {}
    with tarfile.open(src, "r:*") as tf:
        for m in tf.getmembers():
            name = m.name
            while name.startswith("./"):
                name = name[2:]
            name = name.strip("/")
            if not name or name == ".":
                continue
            perm = m.mode & 0o7777
            if m.isdir():
                entries[name] = (stat.S_IFDIR | perm, m, b"")
            elif m.issym():
                entries[name] = (stat.S_IFLNK | 0o777, m, m.linkname.encode())
            elif m.isfile() or m.islnk():
                # hard links are stored as independent copies
                data = tf.extractfile(m).read()
                entries[name] = (stat.S_IFREG | perm, m, data)
            elif m.ischr() or m.isblk():
                kind = stat.S_IFCHR if m.ischr() else stat.S_IFBLK
                entries[name] = (kind | perm, m, b"", (m.devmajor, m.devminor))
            elif m.isfifo():
                entries[name] = (stat.S_IFIFO | perm, m, b"")
            else:
                print("skipping unsupported member %s" % m.name, file=sys.stderr)

    if "init" not in entries or not entries["init"][0] & 0o111:
        sys.exit("error: rootfs has no executable /init (missing from files/ overlay?)")

    with open(dst, "wb") as raw:
        if compression == "gzip":
            out = gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9, mtime=0)
        elif compression == "none":
            out = raw
        else:
            sys.exit("error: unknown compression %r" % compression)
        with out:
            w = CpioWriter(out)
            if "dev" not in entries:
                w.add("dev", stat.S_IFDIR | 0o755)
            for name in sorted(entries):
                e = entries[name]
                mode, m, data = e[0], e[1], e[2]
                rdev = e[3] if len(e) > 3 else (0, 0)
                w.add(name, mode, m.uid, m.gid, m.mtime, data, rdev)
            if "dev/console" not in entries:
                w.add("dev/console", stat.S_IFCHR | 0o600, rdev=(5, 1))
            w.trailer()


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    main(*sys.argv[1:])
