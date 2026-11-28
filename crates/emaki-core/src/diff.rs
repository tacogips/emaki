//! Myers shortest edit script, diff application, and split-pane alignment.
//! Ported from `proofs/Emaki/Diff.lean`, `src/diff/myers.ts`, and `src/diff/split.ts`.

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiffOp<T> {
    Equal(T),
    Delete(T),
    Insert(T),
}

/// Compute a shortest edit script between `a` and `b` within `max_cost` (`src/diff/myers.ts`).
pub fn myers_diff<T: PartialEq + Clone>(
    a: &[T],
    b: &[T],
    max_cost: usize,
) -> Option<Vec<DiffOp<T>>> {
    let limit = max_cost.min(a.len() + b.len());
    let offset = (limit + 1) as isize;
    let mut v = vec![0isize; 2 * limit + 3];
    let mut trace: Vec<Vec<isize>> = Vec::with_capacity(limit + 1);

    for d in 0..=limit {
        trace.push(v.clone());
        let d_i = d as isize;
        let mut k = -d_i;
        while k <= d_i {
            let idx = (offset + k) as usize;
            let mut x = if k == -d_i || (k != d_i && v[idx - 1] < v[idx + 1]) {
                v[idx + 1]
            } else {
                v[idx - 1] + 1
            };
            let mut y = x - k;
            while (x as usize) < a.len() && (y as usize) < b.len() && a[x as usize] == b[y as usize]
            {
                x += 1;
                y += 1;
            }
            v[idx] = x;
            if x as usize >= a.len() && y as usize >= b.len() {
                let mut ops = Vec::new();
                let mut cx = x;
                let mut cy = y;
                for step in (1..=d).rev() {
                    let prev = &trace[step];
                    let diag = cx - cy;
                    let step_i = step as isize;
                    let prev_k = if diag == -step_i
                        || (diag != step_i
                            && prev[(offset + diag - 1) as usize]
                                < prev[(offset + diag + 1) as usize])
                    {
                        diag + 1
                    } else {
                        diag - 1
                    };
                    let prev_x = prev[(offset + prev_k) as usize];
                    let prev_y = prev_x - prev_k;
                    while cx > prev_x && cy > prev_y {
                        cx -= 1;
                        cy -= 1;
                        ops.push(DiffOp::Equal(a[cx as usize].clone()));
                    }
                    if cx == prev_x {
                        cy -= 1;
                        ops.push(DiffOp::Insert(b[cy as usize].clone()));
                    } else {
                        cx -= 1;
                        ops.push(DiffOp::Delete(a[cx as usize].clone()));
                    }
                }
                while cx > 0 && cy > 0 {
                    cx -= 1;
                    cy -= 1;
                    ops.push(DiffOp::Equal(a[cx as usize].clone()));
                }
                ops.reverse();
                return Some(ops);
            }
            k += 2;
        }
    }
    None
}

/// Apply an edit script to `a` (`Emaki.Diff.applyDiff`).
pub fn apply_diff<T: PartialEq + Clone>(ops: &[DiffOp<T>], a: &[T]) -> Option<Vec<T>> {
    let mut out = Vec::new();
    let mut idx = 0;
    for op in ops {
        match op {
            DiffOp::Equal(x) => {
                if a.get(idx)? != x {
                    return None;
                }
                out.push(x.clone());
                idx += 1;
            }
            DiffOp::Delete(x) => {
                if a.get(idx)? != x {
                    return None;
                }
                idx += 1;
            }
            DiffOp::Insert(x) => {
                out.push(x.clone());
            }
        }
    }
    if idx == a.len() {
        Some(out)
    } else {
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hunk {
    pub a_from: usize,
    pub a_to: usize,
    pub b_from: usize,
    pub b_to: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SplitHunkAlignment {
    pub paired: usize,
    pub removed: usize,
    pub added: usize,
    pub a_fillers: usize,
    pub b_fillers: usize,
}

/// Compute balanced split-pane filler counts for a hunk (`Emaki.Diff.alignHunk`).
pub fn align_hunk(h: Hunk) -> SplitHunkAlignment {
    let deleted = h.a_to.saturating_sub(h.a_from);
    let inserted = h.b_to.saturating_sub(h.b_from);
    let paired = deleted.min(inserted);
    SplitHunkAlignment {
        paired,
        removed: deleted - paired,
        added: inserted - paired,
        a_fillers: inserted.saturating_sub(deleted),
        b_fillers: deleted.saturating_sub(inserted),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn myers_and_apply_diff_roundtrip() {
        let a = vec!["a", "b", "c", "d"];
        let b = vec!["a", "x", "c", "y", "d"];
        let ops = myers_diff(&a, &b, 16).expect("edit script");
        assert_eq!(apply_diff(&ops, &a), Some(b));
    }

    #[test]
    fn split_alignment_balanced() {
        let h = Hunk {
            a_from: 2,
            a_to: 7,
            b_from: 2,
            b_to: 4,
        };
        let al = align_hunk(h);
        assert_eq!(
            (h.a_to - h.a_from) + al.a_fillers,
            (h.b_to - h.b_from) + al.b_fillers
        );
        assert_eq!(al.paired, 2);
        assert_eq!(al.removed, 3);
        assert_eq!(al.b_fillers, 3);
    }
}
