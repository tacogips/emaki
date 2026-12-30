/-! Model of `place` in odin/media_access/place.odin on component lists.

A document string reaches a file only through this decision. Proved: an accepted component
list holds no empty, `.` or `..` component; walking the original components from a root,
where `..` pops, ends at `root ++ accepted`, so the root is a prefix of the result; and
prefix matching on components accepts `src` only if `src = root ++ rest`. The file-system
walk (links, file types) is not modelled; tests cover it. `main` prints the vectors that
odin/media_access/place_test.odin compares with production. -/
namespace Access

def clean : List String → Option (List String)
  | [] => some []
  | c :: cs =>
    if c = ".." then none
    else if c = "" ∨ c = "." then clean cs
    else (clean cs).map (c :: ·)

def walk : List String → List String → List String
  | here, [] => here
  | here, c :: cs =>
    if c = ".." then walk here.dropLast cs
    else if c = "" ∨ c = "." then walk here cs
    else walk (here ++ [c]) cs

def strip : List String → List String → Option (List String)
  | [], s => some s
  | _ :: _, [] => none
  | a :: r, b :: s => if a = b then strip r s else none

theorem clean_components {cs r : List String} (h : clean cs = some r) :
    ∀ c ∈ r, c ≠ "" ∧ c ≠ "." ∧ c ≠ ".." := by
  induction cs generalizing r with
  | nil =>
    simp [clean] at h
    subst h
    simp
  | cons x xs ih =>
    simp only [clean] at h
    split at h
    · contradiction
    · split at h
      · exact ih h
      · rename_i hp hs
        cases hx : clean xs with
        | none => simp [hx] at h
        | some t =>
          simp [hx] at h
          subst h
          intro c hc
          rcases List.mem_cons.mp hc with rfl | hc
          · exact ⟨fun e => hs (Or.inl e), fun e => hs (Or.inr e), hp⟩
          · exact ih hx c hc

theorem walk_clean {cs r : List String} (root : List String) (h : clean cs = some r) :
    walk root cs = root ++ r := by
  induction cs generalizing root r with
  | nil =>
    simp [clean] at h
    subst h
    simp [walk]
  | cons x xs ih =>
    simp only [clean] at h
    unfold walk
    split at h
    · contradiction
    · rename_i hp
      split at h
      · rename_i hs
        simp only [hp, hs, ite_true, ite_false]
        exact ih root h
      · rename_i hs
        cases hx : clean xs with
        | none => simp [hx] at h
        | some t =>
          simp [hx] at h
          subst h
          simp only [hp, hs, ite_false]
          rw [ih (root ++ [x]) hx]
          simp

theorem walk_stays_below {cs r : List String} (root : List String) (h : clean cs = some r) :
    root <+: walk root cs := by
  rw [walk_clean root h]
  exact List.prefix_append root r

theorem strip_sound {root src rest : List String} (h : strip root src = some rest) :
    src = root ++ rest := by
  induction root generalizing src with
  | nil =>
    simp [strip] at h
    simp [h]
  | cons a r ih =>
    cases src with
    | nil => simp [strip] at h
    | cons b s =>
      simp only [strip] at h
      split at h
      · rename_i hab
        subst hab
        simp [ih h]
      · contradiction

/-! ## Vectors -/

structure Root where
  given : String
  real : String

structure Answer where
  refusal : String
  root : Nat := 0
  rest : String := ""

def parts (s : String) : List String := (s.splitOn "/").filter (fun c => c ≠ "")

def stripRoot (root : Root) (src : List String) : Option (List String) :=
  match strip (parts root.given) src with
  | some rest => some rest
  | none => strip (parts root.real) src

def firstRoot (src : List String) : List Root → Nat → Option (Nat × List String)
  | [], _ => none
  | r :: rs, i =>
    match stripRoot r src with
    | some rest => some (i, rest)
    | none => firstRoot src rs (i + 1)

def joined (i : Nat) (rest : List String) : Answer :=
  if rest.isEmpty then ⟨"Not_A_File", 0, ""⟩ else ⟨"None", i, "/".intercalate rest⟩

def place (roots : List Root) (src : String) : Answer :=
  if roots.isEmpty then ⟨"No_Root", 0, ""⟩
  else if src.utf8ByteSize > 4096 then ⟨"Too_Long", 0, ""⟩
  else if src.toList.contains (Char.ofNat 0) then ⟨"Invalid", 0, ""⟩
  else if src.isEmpty then ⟨"Empty", 0, ""⟩
  else
    match clean (src.splitOn "/") with
    | none => ⟨"Parent", 0, ""⟩
    | some cs =>
      if src.startsWith "/" then
        match firstRoot cs roots 0 with
        | none => ⟨"Outside", 0, ""⟩
        | some (i, rest) => joined i rest
      else joined 0 cs

def rootSets : List (List Root) :=
  [ [⟨"/a/b", "/private/a/b"⟩],
    [⟨"/n", "/n"⟩, ⟨"/a/b", "/a/b"⟩],
    [⟨"/a", "/a"⟩, ⟨"/a/b", "/a/b"⟩],
    [],
    [⟨"/", "/"⟩] ]

/-- A source and the field that names it: NUL and long inputs are written as markers. -/
def sources : List (String × String) :=
  [ "", ".", "./", "/", "x.png", "./x.png", "d//x.png", "d/./x.png", "d/x.png/",
    "..", "../x", "d/../x", "/a/b/../x", "/a/b", "/a/b/", "/a/b/x", "/a/bc/x",
    "/private/a/b/x", "/private/a/x", "/a/x", "/a//b/x", "/n/x", "/elsewhere/x",
    "https://x/y", "a b/c d.png", "é/x.png", "...", ".hidden", "d\\..\\x" ].map (fun s => (s, s))
  ++ [ (String.singleton (Char.ofNat 0), "\\0"),
       ("a" ++ String.singleton (Char.ofNat 0), "a\\0"),
       (String.ofList (List.replicate 4096 'a'), "@4096"),
       (String.ofList (List.replicate 4097 'a'), "@4097") ]

def rootsField (roots : List Root) : String :=
  ";".intercalate (roots.map fun r => r.given ++ "|" ++ r.real)

def rows : List String :=
  rootSets.flatMap fun roots =>
    sources.map fun (src, field) =>
      let a := place roots src
      "\t".intercalate [rootsField roots, field, a.refusal, toString a.root, a.rest]

end Access

def main : IO Unit := do
  for row in Access.rows do
    IO.println row
