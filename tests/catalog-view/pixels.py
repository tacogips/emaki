"""Independent RGBA probes for the fractional catalog viewport on macOS."""
import hashlib
import stat

FRAMES = "paper image hover leave red forward reverse base stroke clipped cancel letterbox letterbox-clip".split()
MAIN_FRAMES = FRAMES[:11]
CLEAR = (51, 102, 153, 255)
FOCUS = (49, 95, 212, 255)
HOVER = (25, 156, 145, 255)


def blend(background, foreground, alpha=127):
    return tuple(round((a * (255-alpha) + b * alpha) / 255)
                 for a, b in zip(background[:3], foreground)) + (255,)


def audit(images, scale):
    # The clamped 120 point card contains a 3:4 image with top left
    # (10.5, 8.25). Its bottom is clipped at 128.75. Interior samples
    # stay clear of filtered texture boundaries and antialiased edges.
    width = 248 * scale
    probes = {}

    def require(ok, reason):
        if not ok:
            raise ValueError(f"{scale}x {reason}")

    def pixel(name, x, y):
        i = 4 * (int(y * scale) * width + int(x * scale))
        return tuple(images[name][i:i+4])

    def box(name, x, y, expected, size=4, tolerance=3):
        label = f"{name}@{x},{y}"
        probes[label] = dict(pixels=(size*scale)**2, rgba=pixel(name, x, y))
        for dy in range(size*scale):
            for dx in range(size*scale):
                actual = pixel(name, x + dx/scale, y + dy/scale)
                require(max(abs(a-b) for a,b in zip(actual, expected)) <= tolerance,
                        f"{label} offset {dx},{dy}: {actual} expected {expected}")

    for name in MAIN_FRAMES:
        for x, y in ((2, 2), (136, 66), (176, 40), (64, 130), (70, 150), (215, 173)):
            box(name, x, y, CLEAR)
    box("paper", 70, 77, (229, 229, 229, 255))
    ink = sum(1 for y in range(18*scale, 34*scale) for x in range(18*scale, 30*scale)
              if (p := pixel("paper", x/scale, y/scale))[0] == p[1] == p[2] < 200 and p[3] == 255)
    require(ink >= 10 * scale**2, "missing label ink")
    red, blue = (255, 0, 0), (0, 0, 255)
    for x, r in ((33, 32), (72, 96)):
        for y, g in ((34, 192), (78, 64)):
            patch = (r, g, 121, 255)
            for name in ("image", "hover", "leave"):
                box(name, x, y, patch)
            box("red", x, y, blend(patch, red))
            box("forward", x, y, blend(blend(patch, red), blue))
            box("reverse", x, y, blend(blend(patch, blue), red))
    for name in ("forward", "reverse"):
        box(name, 19, 66, blend((32, 64, 121, 255), red))
    for name in ("image", "hover", "leave"):
        box(name, 68, 12, FOCUS, 1)
    box("image", 68, 9, (96, 192, 121, 255), 1)
    box("hover", 68, 9, HOVER, 1)
    require(images["leave"] == images["image"], "hover remained after leave")
    require(images["base"] == images["reverse"], "mode altered the image")
    # Cancellation preserves hover. Compare the entire interior excluding
    # that outer band, including the formerly active stroke.
    for y in range(16 * scale, 128 * scale):
        start = (y * width + 18 * scale) * 4
        end = start + 104 * scale * 4
        require(images["cancel"][start:end] == images["base"][start:end], f"cancel row {y}")
    for name in ("stroke", "clipped"):
        for x, y in ((64, 40.25), (106.5, 76)):
            box(name, x, y, blend(pixel("base", x, y), (26, 132, 230), 230), 1, 6)
        box(name, 69, 75, blend(blend((96, 64, 121, 255), blue), red))
        for x, y in ((34.5, 40.25), (106.5, 112.25)):
            require(pixel(name, x, y)[2] > pixel("base", x, y)[2] + 25,
                    f"{name} missing endpoint {x},{y}")
    box("stroke", 106, 119, pixel("base", 106, 119), 1)
    require(pixel("clipped", 106.5, 128)[2] > 150, "stroke stopped before clip")
    box("clipped", 106, 129, CLEAR, 1)
    # Letterbox phase: 2:1 pages fit 120x60 into the 120x160 cell at
    # (10.5, 8.25), fitted image y in [58.25, 118.25]. Cell allocation
    # above/below the fit and the gutter at y in [168.25, 176.25] between
    # row 0 and row 1 must stay clear; the fitted image paints patches.
    for x, y in ((70, 30), (70, 140), (70, 172), (2, 2), (215, 190)):
        box("letterbox", x, y, CLEAR)
    box("letterbox", 60, 70, (96, 192, 121, 255))
    box("letterbox", 100, 100, (96, 64, 121, 255))
    # The inherited clip bottom (y=108.25) cuts the fitted image: its
    # portion at y=113 is clear, the patch inside the clip is unchanged.
    for x, y in ((70, 30), (70, 113), (70, 140), (70, 172)):
        box("letterbox-clip", x, y, CLEAR)
    box("letterbox-clip", 60, 70, (96, 192, 121, 255))
    box("letterbox-clip", 100, 100, (96, 64, 121, 255))
    # Outward integer clip cover permits the last fractional antialias sample.
    for name, data in images.items():
        bottom = (515*scale + 3)//4
        require(data[bottom*width*4:] == bytes(CLEAR) * ((200*scale-bottom)*width),
                f"{name} below clip")
    return dict(label_pixels=ink, probes=probes)


def verify(directory):
    names = {f"{s}x-{n}.rgba" for s in (1, 2) for n in FRAMES}
    if directory.is_symlink() or {p.name for p in directory.iterdir()} != names:
        raise ValueError("incomplete catalog capture inventory")
    evidence = {}
    for scale in (1, 2):
        images, files = {}, {}
        width, height = 248*scale, 200*scale
        for name in FRAMES:
            path = directory / f"{scale}x-{name}.rgba"
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size != width*height*4:
                raise ValueError(f"invalid capture {path.name}")
            data = path.read_bytes()
            images[name] = data
            files[name] = dict(path=path.name, sha256=hashlib.sha256(data).hexdigest())
        evidence[str(scale)] = dict(width=width, height=height, pixels=width*height,
                                    files=files, **audit(images, scale))
    return evidence
