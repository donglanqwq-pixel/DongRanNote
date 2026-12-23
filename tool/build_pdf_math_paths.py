"""Rebuild the offline PDF symbol paths with matplotlib's DejaVu Sans and fontTools."""
from pathlib import Path
import struct
from shutil import copyfile

from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont
from matplotlib import get_data_path

assets = Path(__file__).resolve().parents[1] / "assets"
source = Path(get_data_path()) / "fonts/ttf"
font = TTFont(source / "DejaVuSans.ttf")
glyphs = font.getGlyphSet()
cmap = font.getBestCmap()
# No text font or original glyph indices. Store standalone, unhinted outlines
# for supplementing both quadratic and cubic system faces in memory.
ranges = [(0x2070, 0x209F), (0x2200, 0x22FF), (0x2190, 0x21FF),
          (0x0391, 0x03C9), (0x2100, 0x214F)]
output = bytearray()
for start, end in ranges:
    for code in range(start, end + 1):
        if code not in cmap:
            continue
        glyph = glyphs[cmap[code]]
        path = DecomposingRecordingPen(glyphs)
        glyph.draw(path)
        if not path.value:
            continue
        parts = []
        for em in (1000, 2048):
            scale = em / font["head"].unitsPerEm
            transform = (scale, 0, 0, scale, 0, 0)
            pen = TTGlyphPen(None)
            path.replay(TransformPen(pen, transform))
            parts.append(pen.glyph().compile(font["glyf"]))
            if em == 1000:
                cubic = T2CharStringPen(None, None)
                path.replay(TransformPen(cubic, transform))
                program = cubic.getCharString()
                program.compile()
                assert program.bytecode[-1] == 14
                parts.append(program.bytecode[:-1])  # endchar is CFF1-only
        output.extend(struct.pack(">HHHHH", code, glyph.width, *map(len, parts)))
        output.extend(b"".join(parts))
(assets / "fonts/pdf-math-paths.bin").write_bytes(output)
copyfile(source / "LICENSE_DEJAVU", assets / "licenses/DejaVu-LICENSE.txt")
