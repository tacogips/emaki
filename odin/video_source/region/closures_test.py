"""Reject imports of native APIs from replay and partial compiler evidence."""
import unittest
import closures as c


class BoundaryTests(unittest.TestCase):
    def test_vector_inputs(self):
        files = [str(c.ROOT / c.REGION / "vectors/main.odin")]
        files.extend(str(f) for f in (c.ROOT / c.DECISIONS).glob("*.odin") if not f.name.endswith("_test.odin"))
        def check(paths, loads):
            c.audit_files("vectors", {"source_files": paths, "load_files": loads}, c.ROOT / "toolchain")
        check(files, [])
        for paths, loads in ((files[:1], []), (files * 2, []),
                             (files + [str(c.ROOT / c.REGION / "consumer/main.odin")], []),
                             (files, [str(c.ROOT / shader) for shader in c.SHADERS])):
            with self.assertRaises(ValueError):
                check(paths, loads)

    def test_only_native_system_frameworks(self):
        base = "program:\n\t/usr/lib/libSystem.B.dylib (version)\n"
        gpu = base + "".join(f"\t/System/Library/Frameworks/{name}.framework/{name} (version)\n"
                             for name in ("Metal", "AVFoundation", "CoreVideo", "CoreMedia"))
        c.linkage("commands", base)
        c.linkage("consumer", gpu)
        for entry, output in (("replay", gpu), ("benchmark", base),
                              ("consumer", gpu + "\t@rpath/other.dylib\n"), ("commands", "")):
            with self.assertRaises(ValueError):
                c.linkage(entry, output)


if __name__ == "__main__":
    unittest.main()
