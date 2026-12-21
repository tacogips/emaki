
// ---------------------------------------------------------------------------
// Comparison driver. check.py appends this file to the pinned machine.rs, which
// stays byte-for-byte unchanged above, so `Seq`'s private field is readable.
// The Odin consumer in tests/machine/consumer prints the same lines.

fn driver_value(r: u32) -> u64 {
    if r % 5 == 0 {
        u64::MAX - u64::from(r % 3)
    } else {
        u64::from(r % 1000)
    }
}

fn driver_show(ep: u32, step: u32, e: &Effects<u64>) -> String {
    let items: Vec<u64> = e.clone().into_iter().collect();
    let text: Vec<String> = items.iter().map(|v| v.to_string()).collect();
    format!("eff {ep} {step} {} {} {}", items.len(), e.is_empty(), text.join(","))
}

fn main() {
    let mut out = String::new();
    for seed in [0u64, 1, u64::MAX - 1, u64::MAX, 1 << 63, (1 << 63) - 1] {
        let mut s = Seq(seed);
        for _ in 0..5 {
            let before = s.current();
            let a = s.issue();
            out += &format!(
                "seq {seed} {} {} {} {} {}\n",
                a.0,
                s.current().0,
                s.is_current(a),
                s.is_current(before),
                before != a
            );
        }
    }
    let mut state = 0xb569_d52d_u32;
    let mut next = || {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        state
    };
    for ep in 0..64u32 {
        let mut e: Effects<u64> = match ep % 3 {
            0 => Effects::none(),
            1 => Effects::one(driver_value(next())),
            _ => {
                let a = driver_value(next());
                let b = driver_value(next());
                Effects::two(a, b)
            }
        };
        out += &driver_show(ep, 0, &e);
        out.push('\n');
        for step in 1..=12u32 {
            match next() % 3 {
                0 => e.push(driver_value(next())),
                1 => {
                    let k = next() % 5;
                    let xs: Vec<u64> = (0..k).map(|_| driver_value(next())).collect();
                    e.extend(xs);
                }
                _ => {}
            }
            out += &driver_show(ep, step, &e);
            out.push('\n');
        }
    }
    print!("{out}");
}
