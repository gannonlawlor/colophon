"""Generate small, self-authored test files (no downloads): a text PDF and a minimal EPUB.

Used by seed.py (PDF-only book) and by the spike (throwaway books for upload/delete tests).
"""
from __future__ import annotations

import io
import zipfile
from datetime import datetime, timezone

GETTYSBURG = [
    "Four score and seven years ago our fathers brought forth on this continent, a new nation,",
    "conceived in Liberty, and dedicated to the proposition that all men are created equal.",
    "Now we are engaged in a great civil war, testing whether that nation, or any nation so",
    "conceived and so dedicated, can long endure. We are met on a great battle-field of that war.",
    "We have come to dedicate a portion of that field, as a final resting place for those who",
    "here gave their lives that that nation might live. It is altogether fitting and proper",
    "that we should do this.",
    "But, in a larger sense, we can not dedicate -- we can not consecrate -- we can not hallow",
    "-- this ground. The brave men, living and dead, who struggled here, have consecrated it,",
    "far above our poor power to add or detract. The world will little note, nor long remember",
    "what we say here, but it can never forget what they did here. It is for us the living,",
    "rather, to be dedicated here to the unfinished work which they who fought here have thus",
    "far so nobly advanced. It is rather for us to be here dedicated to the great task",
    "remaining before us -- that from these honored dead we take increased devotion to that",
    "cause for which they gave the last full measure of devotion -- that we here highly resolve",
    "that these dead shall not have died in vain -- that this nation, under God, shall have a",
    "new birth of freedom -- and that government of the people, by the people, for the people,",
    "shall not perish from the earth.",
    "",
    "Abraham Lincoln, November 19, 1863",
]


def _pdf_str(s: str) -> str:
    return s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def make_pdf(title: str, author: str, lines: list[str]) -> bytes:
    """A valid single-page PDF 1.4 with Helvetica text and an Info dictionary."""
    content = ["BT", "/F1 18 Tf", "72 740 Td", f"({_pdf_str(title)}) Tj", "/F1 11 Tf", "0 -30 Td", "14 TL"]
    for line in lines:
        content.append(f"({_pdf_str(line)}) '")
    content.append("ET")
    stream = "\n".join(content).encode("latin-1")
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> "
        b"/Contents 4 0 R >>",
        b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n" + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        f"<< /Title ({_pdf_str(title)}) /Author ({_pdf_str(author)}) /Producer (colophon test-server gen.py) >>"
        .encode("latin-1"),
    ]
    out = io.BytesIO()
    out.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, body in enumerate(objs, start=1):
        offsets.append(out.tell())
        out.write(f"{i} 0 obj\n".encode() + body + b"\nendobj\n")
    xref = out.tell()
    out.write(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets:
        out.write(f"{off:010d} 00000 n \n".encode())
    out.write(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R /Info {len(objs)} 0 R >>\nstartxref\n{xref}\n%%EOF\n"
              .encode())
    return out.getvalue()


def make_epub(title: str, author: str, lang: str = "en", body: str = "Test content.",
              ident: str | None = None) -> bytes:
    """Minimal valid EPUB 2 with no cover, no description and no subjects."""
    ident = ident or "urn:uuid:colophon-" + datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S%f")
    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>{title}</dc:title>
    <dc:creator opf:role="aut">{author}</dc:creator>
    <dc:language>{lang}</dc:language>
    <dc:identifier id="bookid">{ident}</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx"><itemref idref="c1"/></spine>
</package>"""
    ncx = f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="{ident}"/></head>
  <docTitle><text>{title}</text></docTitle>
  <navMap><navPoint id="n1" playOrder="1"><navLabel><text>Start</text></navLabel><content src="c1.xhtml"/></navPoint></navMap>
</ncx>"""
    xhtml = f"""<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head>
<body><h1>{title}</h1><p>{body}</p></body></html>"""
    container = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", container, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("c1.xhtml", xhtml, compress_type=zipfile.ZIP_DEFLATED)
    return buf.getvalue()


def make_png(width: int = 600, height: int = 900, rgb=(40, 90, 160)) -> bytes:
    """Solid-colour PNG (for cover upload tests)."""
    import struct
    import zlib

    def chunk(t: bytes, d: bytes) -> bytes:
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    row = b"\x00" + bytes(rgb) * width
    raw = zlib.compress(row * height, 9)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", raw) + chunk(b"IEND", b""))
