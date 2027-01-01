/- Centring on whole device pixels. `n` is the free length inside the padding, `k` the length
   of the ink group; the group starts at `start n k`. -/
namespace Controls

def start (n k : Int) : Int := (n - k) / 2

def trail (n k : Int) : Int := n - k - start n k

theorem centre_rests (n k : Int) (h : k ≤ n) :
    0 ≤ start n k ∧ start n k ≤ trail n k ∧ trail n k ≤ start n k + 1 := by
  unfold trail start
  omega

theorem centre_sum (n k : Int) : start n k + k + trail n k = n := by
  unfold trail
  omega

/- Icon, gap and label are one group: the rest after the label has the same bound. -/
theorem group_rests (n icon gap label : Int) (h : icon + gap + label ≤ n) :
    let s := start n (icon + gap + label)
    let after := n - (s + icon + gap + label)
    0 ≤ s ∧ s ≤ after ∧ after ≤ s + 1 := by
  simp only [start]
  omega

/- Padding on both sides adds the same length to both rests. -/
theorem padded_rests (n pad k : Int) (h : k + 2 * pad ≤ n) :
    let before := pad + start (n - 2 * pad) k
    let after := n - (before + k)
    pad ≤ before ∧ before ≤ after ∧ after ≤ before + 1 := by
  simp only [start]
  omega

end Controls
