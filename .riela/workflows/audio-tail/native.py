"""Cross-check the movie without relying on the AVFoundation adapter or writer."""
from fractions import Fraction
from pathlib import Path
import subprocess
import sys


def number(data, offset, size=4):
    if offset + size > len(data):
        raise ValueError("truncated field")
    return int.from_bytes(data[offset:offset+size], "big")


def boxes(data, kind):
    i = 0
    while i < len(data):
        size = number(data, i)
        header = 8
        if size == 1:
            size = number(data, i+8, 8)
            header = 16
        elif size == 0:
            size = len(data)-i
        if size < header or i+size > len(data):
            raise ValueError("bad atom size")
        if data[i+4:i+8] == kind:
            yield data[i+header:i+size]
        i += size


def only(data, kind):
    item, = boxes(data, kind)
    return item


def duration(header):
    version = number(header, 0, 1)
    if version not in (0, 1):
        raise ValueError("unsupported time header")
    offset = 12 if version == 0 else 20
    return Fraction(number(header, offset+4, 4 if version == 0 else 8), number(header, offset))


def inspect_movie(data):
    movie = only(data, b"moov")
    if not any(len(body) for body in boxes(data, b"mdat")):
        raise ValueError("missing media payload")
    tracks = {}
    for track in boxes(movie, b"trak"):
        media = only(track, b"mdia")
        kind = only(media, b"hdlr")[8:12]
        table = only(only(media, b"minf"), b"stbl")
        samples = number(only(table, b"stsz"), 8)
        if not samples or kind in tracks:
            raise ValueError("empty or duplicate track")
        tracks[kind] = duration(only(media, b"mdhd")), samples
    if (tracks.get(b"vide") != (1, 10) or set(tracks) != {b"vide", b"soun"}
            or tracks[b"soun"][0] < Fraction(11, 5)
            or duration(only(movie, b"mvhd")) < Fraction(11, 5)):
        raise ValueError(f"incorrect movie timing {tracks}")
    return tracks


def main(out):
    for mode in ("none", "speed"):
        folder = out / mode
        folder.mkdir()
        binary = out / ("native-" + mode)
        subprocess.run(["odin", "build", "odin/media_playback/native_smoke", "-vet",
                        "-o:"+mode, "-out:"+str(binary)], check=True, timeout=600)
        run = subprocess.run([str(binary), str(folder)], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, timeout=300)
        print(run.stdout, flush=True)
        run.check_returncode()
        for label in ("audio tail: track durations", "audio tail: video probe",
                      "audio tail: final pixels", "audio tail: cached seek",
                      "tail: recovered frame 9 at 900 ms", "native handles balanced after all streams closed"):
            if run.stdout.splitlines().count("NATIVE PASS " + label) != 1:
                raise ValueError(label)
        clip = folder / "audio-tail.mov"
        if clip.is_symlink() or not clip.is_file() or clip.stat().st_size > 32 * 1024 * 1024:
            raise ValueError("missing or oversized movie")
        print(mode, inspect_movie(clip.read_bytes()))
    print("AUDIO_TAIL_NATIVE_OK")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
