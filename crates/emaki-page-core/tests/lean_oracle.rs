use emaki_page_core::NormRect;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

fn compare(family: &str, cases: &[(String, String)]) {
    let path = std::env::var_os("EMAKI_ORACLE_PATH").map_or_else(
        || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../proofs/.lake/build/bin/oracle"),
        PathBuf::from,
    );
    let mut child = match Command::new(&path)
        .arg(family)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
    {
        Ok(child) => child,
        Err(err)
            if err.kind() == std::io::ErrorKind::NotFound
                && std::env::var("EMAKI_REQUIRE_ORACLE").as_deref() != Ok("1") =>
        {
            eprintln!(
                "lean_oracle: SKIPPED family={family} — proofs/.lake/build/bin/oracle not found; run 'mise run formal:verify'"
            );
            return;
        }
        Err(err) => panic!("cannot start oracle {}: {err}", path.display()),
    };
    let mut stdin = child.stdin.take().unwrap();
    let input = cases
        .iter()
        .map(|(input, _)| format!("{input}\n"))
        .collect::<String>();
    let writer = std::thread::spawn(move || stdin.write_all(input.as_bytes()));
    let output = child.wait_with_output().unwrap();
    writer.join().unwrap().unwrap();
    assert!(
        output.status.success(),
        "oracle {family} exited {}",
        output.status
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<_> = stdout.lines().collect();
    assert_eq!(lines.len(), cases.len(), "oracle {family} line count");
    for (index, ((input, expected), actual)) in cases.iter().zip(lines).enumerate() {
        assert_eq!(
            actual, expected,
            "family={family} seed=0x123456789abcdef case={index} input={input}"
        );
    }
    assert!(cases.len() >= 200);
    println!(
        "lean_oracle: COMPARED family={family} cases={} mismatches=0",
        cases.len()
    );
}

#[test]
fn pageview() {
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..260 {
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        let (a, b, c, d) = (
            (next() % 10001) as u16,
            (next() % 10001) as u16,
            (next() % 10001) as u16,
            (next() % 10001) as u16,
        );
        let r = if i < 3 {
            NormRect {
                x0: 0,
                y0: 0,
                x1: 10000,
                y1: 10000,
            }
        } else if i < 6 {
            NormRect {
                x0: a,
                y0: b,
                x1: a,
                y1: b,
            }
        } else {
            NormRect {
                x0: a.min(c),
                y0: b.min(d),
                x1: a.max(c),
                y1: b.max(d),
            }
        };
        let (w, h) = if i < 6 {
            let n = [1, 120, 4000][i % 3];
            (n, n)
        } else {
            ((next() % 4000 + 1) as u32, (next() % 4000 + 1) as u32)
        };
        let p = r.to_px(w, h);
        cases.push((
            format!("{} {} {} {} {w} {h}", r.x0, r.y0, r.x1, r.y1),
            format!("{} {} {} {}", p.x0, p.y0, p.x1, p.y1),
        ));
    }
    compare("pageview", &cases);
}
