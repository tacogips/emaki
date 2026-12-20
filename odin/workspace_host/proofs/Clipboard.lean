namespace Emaki.Workspace.Clipboard

inductive Board where
  | system
  | scoped
  | denied
  deriving DecidableEq

def select (attached provided supported : Bool) : Board :=
  if !attached then .denied else if provided then
    if supported then .scoped else .denied
  else .system

theorem isolated (attached supported : Bool) :
    select attached true supported ≠ .system := by
  cases attached <;> cases supported <;> decide

theorem missing_operation (attached : Bool) :
    select attached true false = .denied := by
  cases attached <;> decide

def cut (original remaining : String) (board : Board) (written : Bool) :=
  if board ≠ .denied ∧ written = true then remaining else original

theorem rejected_cut_keeps_text (original remaining : String) (board : Board) :
    cut original remaining board false = original := by
  simp [cut]

theorem unavailable_cut_keeps_text (original remaining : String) (written : Bool) :
    cut original remaining (select true true false) written = original := by
  simp [select, cut]

end Emaki.Workspace.Clipboard
