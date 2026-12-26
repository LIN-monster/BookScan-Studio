"""Local synthetic fixtures only. Extract embedded text without OCR."""
import sys
from pathlib import Path
from pypdf import PdfReader

root = Path(sys.argv[1])
for n in (1,10,15,16,17,31,32,33,50):
    pair = [PdfReader(root / f"{n}-{suffix}.pdf") for suffix in ("false","true")]
    assert all(len(doc.pages)==n and not doc.attachments for doc in pair)
    for number, (a,b) in enumerate(zip(*(doc.pages for doc in pair)),1):
        assert not a.extract_text() and a.mediabox == b.mediabox
        streams = [list(p["/Resources"]["/XObject"].values()) for p in (a,b)]
        assert all(len(s)==1 for s in streams)
        x,y = (s[0].get_object() for s in streams)
        assert x["/Filter"] == "/DCTDecode" and x.get_data()==y.get_data()
        assert (x["/Width"],x["/Height"]) == (1600,900)
        assert all(k not in x.get_data() for k in (b"\x88\x25\x00\x04",b"\xa4\x31\x00\x02",b"/Users/",b"xmpmeta"))
        text = b.extract_text()
        for word in ("BookScan Test","対称性","線形代数学","矩阵运算"):
            assert text.count(word)==1,(n,number,word)
        assert text.split()[-4:] == ["LEFT",str(number),"RIGHT",str(number)], (n,number,"labels")
    print(n, "verified")

# Optional local imaging dependency for marker/EXIF checks on all 50 distinct fixtures.
if "--markers" in sys.argv:
    import io
    from PIL import Image
    for search in ("false", "true"):
        path = root / f"50-{search}.pdf"
        fonts = {}
        for page in PdfReader(path).pages:
            resources = page["/Resources"]
            for value in resources.get("/Font", {}).values():
                font = value.get_object()
                if "/DescendantFonts" in font:
                    font = font["/DescendantFonts"][0].get_object()
                descriptor = font.get("/FontDescriptor")
                if descriptor:
                    for key in ("/FontFile","/FontFile2","/FontFile3"):
                        stream = descriptor.get_object().get(key)
                        if stream:
                            fonts[stream.idnum] = len(stream.get_object()._data)
            raw = next(iter(resources["/XObject"].values())).get_object().get_data()
            with Image.open(io.BytesIO(raw)) as image:
                exif = image.getexif()
                assert not {0x8825,0x112}.intersection(exif)
                assert 0xa431 not in exif.get_ifd(0x8769)
                gray = image.convert("L")
                for x in (12,1588):
                    for y in (12,888):
                        assert gray.getpixel((x,y)) < 35
                # The left slanted edge must still be left of the label area.
                for y in (120,450,780):
                    expected = round(170-(y-10)*162/882)
                    assert min(gray.getpixel((x,y)) for x in range(expected-3,expected+4)) < 170
        print(search, path.stat().st_size, "font streams",len(fonts),"bytes",sum(fonts.values()))

if "--han" in sys.argv:
    for n in (1, 17):
        doc = PdfReader(root / f"map-{n}.pdf")
        assert len(doc.pages) == n
        for i, page in enumerate(doc.pages, 1):
            assert page.extract_text().strip() == "防水 日月 山川", (n, i)
        print(n, "exact Han mapping verified")
