namespace AudioTail

-- Compare s/10 seconds with a positive-scale media end n/d.
def beforeEnd (s n d : Nat) : Prop := s * d < n * 10

def milliseconds (n d : Nat) : Nat := n * 1000 / d
def estimate (ms : Nat) : Nat := (ms * 10 + 999) / 1000 - 1
def seek (ms last : Nat) : Nat := min last (ms * 10 / 1000)

-- 22 contiguous blocks of 4800 mono PCM frames, two bytes per frame.
theorem media_times :
    22 * 4800 = 105600 ∧ 105600 * 2 = 211200 ∧
    105600 * 5 = 11 * 48000 ∧ 1000 * 48000 < 105600 * 1000 ∧
    milliseconds 105600 48000 = 2200 ∧ milliseconds 1000 1000 = 1000 ∧
    900 + 100 = 1000 ∧ 900 * 10 < 1000 * 10 ∧
    105600 < 2^62 ∧ 105600 * 1000 < 2^127 := by decide

-- Exact sample intervals [i*100, (i+1)*100) on the millisecond clock.
theorem sample_grid (s i : Nat) :
    (i * 100 * 10 ≤ s * 1000 ∧ beforeEnd s ((i + 1) * 100) 1000) ↔ s = i := by
  unfold beforeEnd
  omega

theorem video_slots (s : Nat) : beforeEnd s 1000 1000 ↔ s ≤ 9 := by
  unfold beforeEnd
  omega

theorem audio_only (s : Nat) :
    (¬ beforeEnd s 1000 1000 ∧ beforeEnd s 105600 48000) ↔
      10 ≤ s ∧ s ≤ 21 := by
  unfold beforeEnd
  omega

-- Equivalent encodings of the same measured times need no rounding tolerance.
theorem track_ms (v a : Nat) (hv : 0 < v) (ha : 0 < a)
    (n : Nat) (h : 5 * n = 11 * a) :
    milliseconds v v = 1000 ∧ milliseconds n a = 2200 := by
  unfold milliseconds
  constructor
  · apply Nat.div_eq_of_lt_le <;> omega
  · apply Nat.div_eq_of_lt_le <;> omega

theorem endpoint :
    estimate 1000 = 9 ∧ 2200 * 10 / 1000 = 22 ∧
    seek 2200 (estimate 1000) = 9 ∧ milliseconds 9 10 = 900 ∧
    seek 2200 9 = 9 := by decide

theorem asset_estimate :
    estimate 2200 = 21 ∧ seek 2200 (estimate 2200) = 21 ∧
    ¬ beforeEnd 21 1000 1000 ∧ estimate 2200 ≠ estimate 1000 := by
  unfold beforeEnd
  decide

end AudioTail
