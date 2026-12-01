import Emaki.DiagramPort

namespace Emaki.DiagramReducer

structure PortSpec where
  id : Nat
  x : Int
  y : Int
  span : Option (Int × Int × Int × Int)
  deriving Repr, DecidableEq

structure ShapeSpec where
  id : Nat
  ports : List PortSpec
  deriving Repr, DecidableEq

abbrev Catalog := List ShapeSpec

def lookupShape (cat : Catalog) (id : Nat) : Option ShapeSpec :=
  cat.find? (fun shape => shape.id == id)

def lookupPort (shape : ShapeSpec) (id : Nat) : Option PortSpec :=
  shape.ports.find? (fun port => port.id == id)

inductive Endpoint where
  | free (x y : Int)
  | attached (elId portId : Nat) (posFp : Option Nat)
  deriving Repr, DecidableEq

structure Element where
  id : Nat
  shapeId : Nat
  x : Int
  y : Int
  w : Int
  h : Int
  rot : Int
  flipX : Bool
  flipY : Bool
  deriving Repr, DecidableEq

structure Connector where
  id : Nat
  fromEp : Endpoint
  toEp : Endpoint
  deriving Repr, DecidableEq

structure Snapshot where
  elements : List Element
  connectors : List Connector
  styles : List Nat
  deriving Repr, DecidableEq

def Endpoint.RefValid (elements : List Element) : Endpoint → Prop
  | .free _ _ => True
  | .attached id _ _ => ∃ e ∈ elements, e.id = id

def Snapshot.Wf (s : Snapshot) : Prop :=
  (s.elements.map (·.id)).Nodup ∧
  (s.connectors.map (·.id)).Nodup ∧
  (∀ e ∈ s.elements, ∀ c ∈ s.connectors, e.id ≠ c.id) ∧
  (∀ c ∈ s.connectors, c.fromEp.RefValid s.elements ∧ c.toEp.RefValid s.elements)

structure DocState where
  current : Snapshot
  undo : List Snapshot
  redo : List Snapshot
  deriving Repr, DecidableEq

def DocState.Wf (doc : DocState) : Prop :=
  doc.current.Wf ∧ (∀ s ∈ doc.undo, s.Wf) ∧ (∀ s ∈ doc.redo, s.Wf)

inductive DeleteMode where
  | cascade | detach
  deriving Repr, DecidableEq

inductive Op where
  | addElement (element : Element)
  | updateElement (element : Element)
  | moveElement (id : Nat) (x y : Int)
  | deleteElement (id : Nat) (mode : DeleteMode)
  | addConnector (connector : Connector)
  | updateConnector (connector : Connector)
  | deleteConnector (id : Nat)
  | upsertStyle (id : Nat)
  | deleteStyle (id : Nat)
  deriving Repr, DecidableEq

inductive Err where
  | duplicateId | notFound | invalidShape | invalidPort | invalidGeometry
  deriving Repr, DecidableEq

def lookupElement (s : Snapshot) (id : Nat) : Option Element :=
  s.elements.find? (fun e => e.id == id)

def idUsed (s : Snapshot) (id : Nat) : Bool :=
  s.elements.any (fun e => e.id == id) || s.connectors.any (fun c => c.id == id)

def endpointValid (cat : Catalog) (s : Snapshot) : Endpoint → Bool
  | .free _ _ => true
  | .attached eid pid pos =>
    match lookupElement s eid with
    | none => false
    | some e => match lookupShape cat e.shapeId with
      | none => false
      | some shape => match lookupPort shape pid with
        | none => false
        | some port => match pos with
          | none => true
          | some p => p ≤ Emaki.DiagramPort.POS_SCALE && port.span.isSome

def endpointTargets (id : Nat) : Endpoint → Bool
  | .free _ _ => false
  | .attached eid _ _ => eid == id

def connectorTargets (id : Nat) (c : Connector) : Bool :=
  endpointTargets id c.fromEp || endpointTargets id c.toEp

def detachEndpoint (cat : Catalog) (e : Element) (ep : Endpoint) : Endpoint :=
  match ep with
  | .free _ _ => ep
  | .attached eid pid pos =>
    if eid != e.id then ep else
      let localPoint := match (lookupShape cat e.shapeId).bind (fun sh => lookupPort sh pid) with
        | none => (Int.tdiv e.w 2, Int.tdiv e.h 2)
        | some port => match pos, port.span with
          | some p, some (x1, y1, x2, y2) => Emaki.DiagramPort.lerpSpan x1 y1 x2 y2 p
          | _, _ => (port.x, port.y)
      let point := Emaki.DiagramPort.transformPort e.x e.y e.w e.h e.rot e.flipX e.flipY
        localPoint.1 localPoint.2
      .free point.1 point.2

def validChangedShape (cat : Catalog) (s : Snapshot) (e : Element) : Bool :=
  let next := { s with elements := s.elements.map (fun old => if old.id == e.id then e else old) }
  s.connectors.all (fun c =>
    (!endpointTargets e.id c.fromEp || endpointValid cat next c.fromEp) &&
    (!endpointTargets e.id c.toEp || endpointValid cat next c.toEp))

def applyOp (cat : Catalog) (s : Snapshot) : Op → Except Err Snapshot
  | .addElement e =>
    if idUsed s e.id then .error .duplicateId
    else if (lookupShape cat e.shapeId).isNone then .error .invalidShape
    else if e.w ≤ 0 || e.h ≤ 0 then .error .invalidGeometry
    else .ok { s with elements := s.elements ++ [e] }
  | .updateElement e =>
    match lookupElement s e.id with
    | none => .error .notFound
    | some old =>
      if e.w ≤ 0 || e.h ≤ 0 then .error .invalidGeometry
      else if old.shapeId != e.shapeId && (lookupShape cat e.shapeId).isNone then .error .invalidShape
      else if old.shapeId != e.shapeId && !validChangedShape cat s e then .error .invalidPort
      else .ok { s with elements := s.elements.map (fun old => if old.id == e.id then e else old) }
  | .moveElement id x y =>
    match lookupElement s id with
    | none => .error .notFound
    | some _ => .ok { s with elements := s.elements.map (fun e =>
        if e.id == id then { e with x := x, y := y } else e) }
  | .deleteElement id mode =>
    match lookupElement s id with
    | none => .error .notFound
    | some e =>
      let cs := match mode with
        | .cascade => s.connectors.filter (fun c => !connectorTargets id c)
        | .detach => s.connectors.map (fun c =>
            { c with fromEp := detachEndpoint cat e c.fromEp, toEp := detachEndpoint cat e c.toEp })
      .ok { s with elements := s.elements.filter (fun el => el.id != id), connectors := cs }
  | .addConnector c =>
    if idUsed s c.id then .error .duplicateId
    else if !endpointValid cat s c.fromEp || !endpointValid cat s c.toEp then .error .invalidPort
    else .ok { s with connectors := s.connectors ++ [c] }
  | .updateConnector c =>
    if !(s.connectors.any (fun old => old.id == c.id)) then .error .notFound
    else if !endpointValid cat s c.fromEp || !endpointValid cat s c.toEp then .error .invalidPort
    else .ok { s with connectors := s.connectors.map (fun old => if old.id == c.id then c else old) }
  | .deleteConnector id =>
    if !(s.connectors.any (fun c => c.id == id)) then .error .notFound
    else .ok { s with connectors := s.connectors.filter (fun c => c.id != id) }
  | .upsertStyle id => .ok { s with styles := if s.styles.contains id then s.styles else s.styles ++ [id] }
  | .deleteStyle id => .ok { s with styles := s.styles.filter (fun style => style != id) }

theorem applyOp_valid_touched_ports (cat : Catalog) (s result : Snapshot)
    (c : Connector) (isUpdate : Bool)
    (h : applyOp cat s (if isUpdate then .updateConnector c else .addConnector c) = .ok result) :
    endpointValid cat s c.fromEp = true ∧ endpointValid cat s c.toEp = true := by
  cases isUpdate <;> simp only [Bool.false_eq_true, ↓reduceIte, applyOp] at h
  all_goals
    split at h <;> simp_all
    split at h <;> simp_all

def applyOps (cat : Catalog) : Snapshot → List Op → Except Err Snapshot
  | s, [] => .ok s
  | s, op :: ops => do
    let next ← applyOp cat s op
    applyOps cat next ops

def applyBatch (cat : Catalog) (doc : DocState) : List Op → Except Err DocState
  | [] => .ok doc
  | op :: ops =>
    match applyOps cat doc.current (op :: ops) with
    | .error err => .error err
    | .ok next => .ok ⟨next, doc.current :: doc.undo, []⟩

theorem applyBatch_atomic_on_error (cat : Catalog) (doc : DocState) (op : Op)
    (ops : List Op) (err : Err)
    (h : applyOps cat doc.current (op :: ops) = .error err) :
    applyBatch cat doc (op :: ops) = .error err := by
  simp [applyBatch, h]

theorem applyBatch_one_undo_step (cat : Catalog) (doc result : DocState)
    (op : Op) (ops : List Op) (h : applyBatch cat doc (op :: ops) = .ok result) :
    result.undo = doc.current :: doc.undo ∧ result.redo = [] := by
  simp only [applyBatch] at h
  cases he : applyOps cat doc.current (op :: ops) with
  | error err => simp [he] at h
  | ok next =>
    simp [he] at h
    subst result
    exact ⟨rfl, rfl⟩

def undo (doc : DocState) : DocState :=
  match doc.undo with
  | [] => doc
  | s :: rest => ⟨s, rest, doc.current :: doc.redo⟩

def redo (doc : DocState) : DocState :=
  match doc.redo with
  | [] => doc
  | s :: rest => ⟨s, doc.current :: doc.undo, rest⟩

theorem undo_preserves_wf (doc : DocState) (h : doc.Wf) : (undo doc).Wf := by
  cases doc with
  | mk current us rs =>
    cases us with
    | nil => exact h
    | cons s rest =>
      simp only [DocState.Wf, undo, List.mem_cons, forall_eq_or_imp] at h ⊢
      exact ⟨h.2.1.1, h.2.1.2, h.1, h.2.2⟩

theorem redo_preserves_wf (doc : DocState) (h : doc.Wf) : (redo doc).Wf := by
  cases doc with
  | mk current us rs =>
    cases rs with
    | nil => exact h
    | cons s rest =>
      simp only [DocState.Wf, redo, List.mem_cons, forall_eq_or_imp] at h ⊢
      exact ⟨h.2.2.1, ⟨h.1, h.2.1⟩, h.2.2.2⟩

theorem redo_undo_inverse (doc : DocState) (h : doc.undo ≠ []) : redo (undo doc) = doc := by
  cases doc with
  | mk current us rs =>
    cases us with
    | nil => contradiction
    | cons s rest => rfl

theorem undo_redo_inverse (doc : DocState) (h : doc.redo ≠ []) : undo (redo doc) = doc := by
  cases doc with
  | mk current us rs =>
    cases rs with
    | nil => contradiction
    | cons s rest => rfl

end Emaki.DiagramReducer
