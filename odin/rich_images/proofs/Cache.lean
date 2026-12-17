import Std
namespace ImageCache

-- Live slots are pinned. Every eviction removes only an inactive image.
theorem eviction (active resident amount limit : Nat)
    (ok : active ≤ resident) (fits : resident ≤ limit)
    (inactive : amount ≤ resident - active) :
    active ≤ resident - amount ∧ resident - amount ≤ limit := by omega

theorem admission (active resident amount : Nat)
    (ok : active ≤ resident) (fits : resident ≤ 67108864)
    (room : amount ≤ 67108864 - resident) :
    active + amount ≤ resident + amount ∧ resident + amount ≤ 67108864 := by omega

-- Once all stale entries have been removed, the same thumbnails as in
-- an empty cache fit. Image dimensions never exceed 1120 by 1120.
theorem capacity (active amount : Nat) (bound : amount ≤ 1120 * 1120 * 4)
    (room : amount ≤ 67108864 - active) :
    amount ≤ min (1120 * 1120 * 4) (67108864 - active) := by omega

theorem cursor (i : Nat) (valid : i < 64) :
    i + 1 ≤ 64 ∧ (i + 1) % 64 < 64 ∧ (i + 1) % 64 ≠ i := by omega
end ImageCache
