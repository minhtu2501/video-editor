"""Makes zips that must never be unpacked, for the tests of the installer and of the app.

Arguments: a good release zip, and a folder for the results. Every one is the good zip with a single thing wrong.
A file too many would also break the signature, but only after unpacking, so the tests look at what happens before that.
"""
import io
import pathlib
import struct
import sys
import warnings
import zipfile

good, folder = pathlib.Path(sys.argv[1]).read_bytes(), pathlib.Path(sys.argv[2])
warnings.simplefilter("ignore")  # about the names that are there twice
FILE, LINK = 0o100644, 0o120777


def write(name, entries, patch=lambda data: data):
    buffer = io.BytesIO(good)
    with zipfile.ZipFile(buffer, "a", zipfile.ZIP_DEFLATED) as archive:
        for path, data, mode in entries:
            entry = zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0))
            entry.create_system, entry.external_attr, entry.compress_type = 3, mode << 16, zipfile.ZIP_DEFLATED
            archive.writestr(entry, data)
    (folder / f"{name}.zip").write_bytes(patch(buffer.getvalue()))


def claim(real, size):
    """Lies about how large a file will be once it is unpacked."""
    return lambda data: data.replace(struct.pack("<I", real), struct.pack("<I", size))


inside = "My Video.app/Contents/"
write("path that leads out", [(inside + "../../../escaped", b"x", FILE)])
write("absolute path", [("/tmp/my-video-escaped", b"x", FILE)])
write("second item", [("Other.app/Contents/Info.plist", b"x", FILE)])
write("link", [(inside + "link", b"/tmp", LINK)])
write("special permission", [(inside + "special", b"x", 0o104755)])
write("same name twice", [(inside + "INFO.PLIST", b"x", FILE)])
write("hidden companion", [(inside + "._Info.plist", b"x", FILE)])
write("odd name", [(inside + "a\nb", b"x", FILE)])
write("too large", [(inside + "large", b"x" * 1_234_567, FILE)], claim(1_234_567, 600_000_000))
write("larger than it says", [(inside + "large", bytes(50_000_000), FILE)], claim(50_000_000, 10))
write("too many files", [(f"{inside}{number}", b"", FILE) for number in range(1001)])
