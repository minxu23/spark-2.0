"""Copy a private attachment for publication without its metadata.

Photos can carry a location, device names, comments and an embedded original. Only the parts that
draw the picture are copied. Unknown or damaged files are refused.
"""
import base64
import hashlib
import struct
import zlib

from .workspace import Problem, require

LIMIT = 32
PNG = b"\x89PNG\r\n\x1a\n"
PNG_CHUNKS = {b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"gAMA", b"cHRM", b"sRGB", b"iCCP", b"cICP",
              b"sBIT", b"bKGD", b"pHYs", b"acTL", b"fcTL", b"fdAT"}
HEIC = {b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx", b"mif1", b"msf1"}
WEBP_CHUNKS = {b"VP8 ", b"VP8L", b"VP8X", b"ALPH", b"ANIM", b"ANMF", b"ICCP"}
WEBP_FRAME = {b"ALPH", b"VP8 ", b"VP8L"}


def media_type(raw):
    if raw.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if raw.startswith(PNG):
        return "image/png"
    if raw[:4] == b"RIFF" and raw[8:12] == b"WEBP":
        return "image/webp"
    return ""


def orientation(exif):
    """A phone photo is often stored sideways. Keep that one number from the discarded block."""
    try:
        order = {b"II": "<", b"MM": ">"}[exif[:2]]
        start = struct.unpack_from(order + "I", exif, 4)[0]
        for index in range(struct.unpack_from(order + "H", exif, start)[0]):
            tag, _, _, value = struct.unpack_from(order + "HHIH", exif, start + 2 + index*12)
            if tag == 0x112:
                return value if 2 <= value <= 8 else 0
    except (KeyError, struct.error):
        pass
    return 0


def upright(turned):
    """An EXIF block that holds the orientation and nothing else."""
    return b"MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01" + struct.pack(">HHI", turned, 0, 0)


def jpeg(raw):
    out, at, turned = [], 2, 0
    while True:
        require(raw[at] == 0xff)
        while raw[at] == 0xff:
            at += 1
        marker = raw[at]
        at += 1
        if marker == 0xd9:
            break
        size = struct.unpack_from(">H", raw, at)[0]
        require(size >= 2 and at + size <= len(raw))
        body = raw[at+2:at+size]
        at += size
        if marker == 0xe1 and body.startswith(b"Exif\0\0"):
            turned = turned or orientation(body[6:])
        keep = not (0xe0 <= marker <= 0xef or marker == 0xfe)
        keep |= marker == 0xe0 and body.startswith(b"JFIF\0") and len(body) == 14
        keep |= marker == 0xe2 and body.startswith(b"ICC_PROFILE\0")
        keep |= marker == 0xee and body.startswith(b"Adobe")
        if keep:
            out.append(bytes((0xff, marker)) + struct.pack(">H", size) + body)
        if marker == 0xda:
            start = at
            while True:
                at = raw.index(b"\xff", at)
                if raw[at+1] == 0xff:
                    at += 1
                elif raw[at+1] == 0 or 0xd0 <= raw[at+1] <= 0xd7:
                    at += 2
                else:
                    break
            out.append(raw[start:at])
    require(any(part[1] == 0xda for part in out if part[:1] == b"\xff"))
    head = b"\xff\xd8"
    if turned:
        tiff = b"Exif\0\0" + upright(turned)
        head += b"\xff\xe1" + struct.pack(">H", len(tiff) + 2) + tiff
    return head + b"".join(out) + b"\xff\xd9"


def png(raw):
    out, at, turned, picture = [PNG], 8, 0, 0
    while True:
        size, name = struct.unpack_from(">I4s", raw, at)
        end = at + 12 + size
        require(end <= len(raw))
        if name == b"eXIf":
            turned = turned or orientation(raw[at+8:end-4])
        if name == b"IDAT":
            picture = picture or len(out)
        if name in PNG_CHUNKS:
            out.append(raw[at:end])
        at = end
        if name == b"IEND":
            if turned and picture:
                body = b"eXIf" + upright(turned)
                out.insert(picture, struct.pack(">I", len(body) - 4) + body + struct.pack(">I", zlib.crc32(body)))
            return b"".join(out)


def webp(raw):
    end = 8 + struct.unpack_from("<I", raw, 4)[0]
    require(end <= len(raw))
    found = []
    content = b"WEBP" + webp_chunks(raw, 12, end, WEBP_CHUNKS, found)
    turned = next(filter(None, map(orientation, found)), 0)
    # Only the extended format, which starts with VP8X, can carry the block.
    if turned and content[4:8] == b"VP8X":
        body = upright(turned)
        content = (content[:12] + bytes((content[12] | 0x08,)) + content[13:]
                   + struct.pack("<4sI", b"EXIF", len(body)) + body)
    return b"RIFF" + struct.pack("<I", len(content)) + content


def webp_chunks(raw, at, end, kept, exif=None):
    out = []
    while at < end:
        name, size = struct.unpack_from("<4sI", raw, at)
        body = raw[at+8:at+8+size]
        require(len(body) == size)
        if name == b"EXIF" and exif is not None:
            exif.append(body.removeprefix(b"Exif\0\0"))
        if name == b"VP8X":
            # Clear the flags that announce the removed EXIF and XMP blocks.
            body = bytes((body[0] & ~0x0c,)) + body[1:]
        if name == b"ANMF" and name in kept:
            # A frame starts with 16 bytes of position and timing, then holds chunks of its own.
            require(size > 16)
            body = body[:16] + webp_chunks(body, 16, size, WEBP_FRAME)
        if name in kept:
            out.append(struct.pack("<4sI", name, len(body)) + body + b"\0" * (len(body) % 2))
        at += 8 + size + size % 2
    require(out)
    return b"".join(out)


def clean(raw):
    kind = media_type(raw)
    require(kind, 415, "unsupported_picture")
    try:
        return kind, {"image/jpeg": jpeg, "image/png": png, "image/webp": webp}[kind](raw)
    except (IndexError, ValueError, struct.error, Problem):
        require(False, 415, "unsupported_picture")


def available(c, doc):
    return [dict(name=row["name"], type=media_type(row["body"]), bytes=len(row["body"])) for row in c.execute(
        "SELECT name,body FROM assets WHERE doc=? ORDER BY name", (doc,)) if media_type(row["body"])]


def heic_count(c, doc):
    """HEIC files cannot be published. The client says so instead of silently omitting them."""
    return sum(head[4:8] == b"ftyp" and head[8:12] in HEIC for (head,) in c.execute(
        "SELECT substr(body,1,12) FROM assets WHERE doc=?", (doc,)))


def load(c, doc, name):
    row = c.execute("SELECT body,digest FROM assets WHERE doc=? AND name=?", (doc, name)).fetchone()
    require(row, 404, "picture_not_found")
    require(hashlib.sha256(row["body"]).hexdigest() == row["digest"], 500, "attachment_corrupt")
    return clean(row["body"])


def encoded(kind, raw):
    return dict(type=kind, data=base64.b64encode(raw).decode())
