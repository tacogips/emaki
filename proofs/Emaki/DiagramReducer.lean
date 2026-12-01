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

theorem endpointValid_refValid (cat : Catalog) (s : Snapshot) (ep : Endpoint)
    (h : endpointValid cat s ep = true) : ep.RefValid s.elements := by
  cases ep with
  | free x y => trivial
  | attached eid pid pos =>
    cases he : lookupElement s eid with
    | none => simp [endpointValid, he] at h
    | some e =>
      have hf : s.elements.find? (fun el => el.id == eid) = some e := he
      have hm : e ∈ s.elements := List.mem_of_find?_eq_some hf
      have hp := List.find?_some hf
      exact ⟨e, hm, by simpa using hp⟩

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


theorem refAppend (es : List Element) (e : Element) (ep : Endpoint)
    (h : ep.RefValid es) : ep.RefValid (es ++ [e]) := by
  cases ep with
  | free x y => trivial
  | attached id port pos =>
    rcases h with ⟨el, hm, hi⟩
    exact ⟨el, List.mem_append_left _ hm, hi⟩

theorem addElementWf (s : Snapshot) (e : Element) (wf : s.Wf)
    (fresh : idUsed s e.id = false) :
    ({ s with elements := s.elements ++ [e] } : Snapshot).Wf := by
  simp only [Snapshot.Wf] at wf ⊢
  simp [idUsed] at fresh
  rcases wf with ⟨hEl, hCo, hDis, hRef⟩
  rcases fresh with ⟨freshEl, freshCo⟩
  simp only [List.map_append, List.map_cons, List.map_nil, List.nodup_append,
    List.nodup_cons, List.nodup_nil, List.mem_nil_iff, not_false_eq_true, and_true]
  refine ⟨⟨hEl, trivial, ?_⟩, hCo, ?_, ?_⟩
  · intro a ha b hb
    simp only [List.mem_singleton] at hb
    subst b
    obtain ⟨el, hm, eq⟩ := List.mem_map.mp ha
    subst a
    exact freshEl el hm
  · intro el hm c hc
    simp only [List.mem_append, List.mem_singleton] at hm
    rcases hm with hm | rfl
    · exact hDis el hm c hc
    · exact Ne.symm (freshCo c hc)
  · intro c hc
    exact ⟨refAppend _ _ _ (hRef c hc).1, refAppend _ _ _ (hRef c hc).2⟩

theorem addConnectorWf (cat : Catalog) (s : Snapshot) (c : Connector) (wf : s.Wf)
    (fresh : idUsed s c.id = false)
    (vf : endpointValid cat s c.fromEp = true) (vt : endpointValid cat s c.toEp = true) :
    ({ s with connectors := s.connectors ++ [c] } : Snapshot).Wf := by
  simp only [Snapshot.Wf] at wf ⊢
  simp [idUsed] at fresh
  rcases wf with ⟨hEl, hCo, hDis, hRef⟩
  rcases fresh with ⟨freshEl, freshCo⟩
  simp only [List.map_append, List.map_cons, List.map_nil, List.nodup_append,
    List.nodup_cons, List.nodup_nil, List.mem_nil_iff, not_false_eq_true, and_true]
  refine ⟨hEl, ⟨hCo, trivial, ?_⟩, ?_, ?_⟩
  · intro a ha b hb
    simp only [List.mem_singleton] at hb
    subst b
    obtain ⟨co, hm, eq⟩ := List.mem_map.mp ha
    subst a
    exact freshCo co hm
  · intro e he con hc
    simp only [List.mem_append, List.mem_singleton] at hc
    rcases hc with hc | rfl
    · exact hDis e he con hc
    · exact freshEl e he
  · intro con hc
    simp only [List.mem_append, List.mem_singleton] at hc
    rcases hc with hc | rfl
    · exact hRef con hc
    · exact ⟨endpointValid_refValid cat s con.fromEp vf, endpointValid_refValid cat s con.toEp vt⟩

theorem map_elements_wf (s : Snapshot) (f : Element → Element)
    (ids : ∀ e, (f e).id = e.id) (wf : s.Wf) :
    ({ s with elements := s.elements.map f } : Snapshot).Wf := by
  rcases wf with ⟨ne, nc, disjoint, refs⟩
  refine ⟨?_, nc, ?_, ?_⟩
  · simpa [List.map_map, Function.comp_def, ids] using ne
  · intro e he c hc
    obtain ⟨old, ho, rfl⟩ := List.mem_map.mp he
    simpa [ids] using disjoint old ho c hc
  · intro c hc
    have old := refs c hc
    have preserve : ∀ ep : Endpoint, ep.RefValid s.elements → ep.RefValid (s.elements.map f) := by
      intro ep hr
      cases ep with
      | free x y => trivial
      | attached id pid pos =>
        obtain ⟨e, he, hid⟩ := hr
        exact ⟨f e, List.mem_map.mpr ⟨e, he, rfl⟩, by simpa [ids] using hid⟩
    exact ⟨preserve c.fromEp old.1, preserve c.toEp old.2⟩

theorem update_element_wf (cat : Catalog) (s result : Snapshot) (e : Element)
    (wf : s.Wf) (h : applyOp cat s (.updateElement e) = .ok result) : result.Wf := by
  simp only [applyOp] at h
  split at h
  · simp_all
  · split at h <;> simp_all
    split at h <;> simp_all
    split at h <;> simp_all
    subst result
    apply map_elements_wf s _ ?_ wf
    intro old
    split <;> simp_all

theorem move_element_wf (cat : Catalog) (s result : Snapshot) (id : Nat) (x y : Int)
    (wf : s.Wf) (h : applyOp cat s (.moveElement id x y) = .ok result) : result.Wf := by
  simp only [applyOp] at h
  split at h
  · simp_all
  · simp_all
    subst result
    apply map_elements_wf s _ ?_ wf
    intro old
    split <;> simp_all

theorem refValid_filter_nontarget (es : List Element) (id : Nat) (ep : Endpoint)
  (h : ep.RefValid es) (ht : endpointTargets id ep = false) :
  ep.RefValid (es.filter (fun e => e.id != id)) := by
  cases ep with
  | free x y => trivial
  | attached eid pid pos =>
    simp only [Endpoint.RefValid] at h ⊢
    simp only [endpointTargets, beq_eq_false_iff_ne] at ht
    obtain ⟨e, hm, he⟩ := h
    refine ⟨e, List.mem_filter.mpr ⟨hm, ?_⟩, he⟩
    simpa [he] using ht

theorem detach_refValid (cat : Catalog) (es : List Element) (e : Element) (id : Nat)
 (he : e.id = id) (ep : Endpoint) (h : ep.RefValid es) :
 (detachEndpoint cat e ep).RefValid (es.filter (fun el => el.id != id)) := by
  cases ep with
  | free x y => trivial
  | attached eid pid pos =>
    by_cases htarget : eid = id
    · subst eid
      simp [detachEndpoint, he, Endpoint.RefValid]
    · have htest : endpointTargets id (.attached eid pid pos) = false := by simp [endpointTargets, htarget]
      have hv := refValid_filter_nontarget es id (.attached eid pid pos) h htest
      simpa [detachEndpoint, he, htarget] using hv
theorem cascade_wf (s : Snapshot) (id : Nat) (wf : s.Wf) :
  ({ s with elements := s.elements.filter (fun el => el.id != id), connectors := s.connectors.filter (fun c => !connectorTargets id c) } : Snapshot).Wf := by
  have he := (List.filter_sublist (p := fun el : Element => el.id != id) (l := s.elements)).map (·.id)
  have hc := (List.filter_sublist (p := fun c : Connector => !connectorTargets id c) (l := s.connectors)).map (·.id)
  refine ⟨wf.1.sublist he, wf.2.1.sublist hc, ?_, ?_⟩
  · intro e em c cm
    exact wf.2.2.1 e (List.mem_filter.mp em).1 c (List.mem_filter.mp cm).1
  · intro c cm
    have co := (List.mem_filter.mp cm)
    have hv := wf.2.2.2 c co.1
    have ht : endpointTargets id c.fromEp = false ∧ endpointTargets id c.toEp = false := by
      simpa [connectorTargets, Bool.or_eq_false_iff] using co.2
    exact ⟨refValid_filter_nontarget s.elements id c.fromEp hv.1 ht.1,
      refValid_filter_nontarget s.elements id c.toEp hv.2 ht.2⟩
theorem detach_wf (cat : Catalog) (s : Snapshot) (id : Nat) (e : Element)
    (he : e.id = id) (wf : s.Wf) :
  ({ s with elements := s.elements.filter (fun el => el.id != id), connectors := s.connectors.map (fun c => { c with fromEp := detachEndpoint cat e c.fromEp, toEp := detachEndpoint cat e c.toEp }) } : Snapshot).Wf := by
  have hs := (List.filter_sublist (p := fun el : Element => el.id != id) (l := s.elements)).map (·.id)
  refine ⟨wf.1.sublist hs, ?_, ?_, ?_⟩
  · simpa [List.map_map, Function.comp_def] using wf.2.1
  · intro el hm c hc
    obtain ⟨c', cm, rfl⟩ := List.mem_map.mp hc
    exact wf.2.2.1 el (List.mem_filter.mp hm).1 c' cm
  · intro c hc
    obtain ⟨c', cm, rfl⟩ := List.mem_map.mp hc
    have hv := wf.2.2.2 c' cm
    exact ⟨detach_refValid cat s.elements e id he c'.fromEp hv.1,
      detach_refValid cat s.elements e id he c'.toEp hv.2⟩


theorem applyOp_valid_touched_ports (cat : Catalog) (s result : Snapshot)
    (c : Connector) (isUpdate : Bool)
    (h : applyOp cat s (if isUpdate then .updateConnector c else .addConnector c) = .ok result) :
    endpointValid cat s c.fromEp = true ∧ endpointValid cat s c.toEp = true := by
  cases isUpdate <;> simp only [Bool.false_eq_true, ↓reduceIte, applyOp] at h
  all_goals
    split at h <;> simp_all
    split at h <;> simp_all

theorem applyOp_deleteElement_wf (cat : Catalog) (s result : Snapshot) (id : Nat)
    (mode : DeleteMode) (wf : s.Wf)
    (h : applyOp cat s (.deleteElement id mode) = .ok result) : result.Wf := by
  cases hf : lookupElement s id with
  | none => simp [applyOp, hf] at h
  | some e =>
    have he : e.id = id := by
      have hfind : s.elements.find? (fun el => el.id == id) = some e := hf
      simpa using List.find?_some hfind
    cases mode with
    | cascade =>
      simp [applyOp, hf] at h
      subst result
      exact cascade_wf s id wf
    | detach =>
      simp [applyOp, hf] at h
      subst result
      exact detach_wf cat s id e he wf
theorem applyOp_deleteConnector_wf (cat : Catalog) (s result : Snapshot) (id : Nat)
    (wf : s.Wf) (h : applyOp cat s (.deleteConnector id) = .ok result) : result.Wf := by
  simp only [applyOp] at h
  split at h
  · cases h
  · cases h
    have hc := (List.filter_sublist (p := fun c : Connector => c.id != id) (l := s.connectors)).map (·.id)
    refine ⟨wf.1, wf.2.1.sublist hc, ?_, ?_⟩
    · intro e em c cm
      exact wf.2.2.1 e em c (List.mem_filter.mp cm).1
    · intro c cm
      exact wf.2.2.2 c (List.mem_filter.mp cm).1

theorem applyOp_style_wf (cat : Catalog) (s result : Snapshot) (id : Nat)
    (del : Bool) (wf : s.Wf)
    (h : applyOp cat s (if del then .deleteStyle id else .upsertStyle id) = .ok result) : result.Wf := by
  cases del <;> simp [applyOp] at h <;> subst result <;> exact wf

theorem mapConnectorWf (s : Snapshot) (f : Connector → Connector)
    (fid : ∀ c, (f c).id = c.id)
    (fref : ∀ c ∈ s.connectors, (f c).fromEp.RefValid s.elements ∧ (f c).toEp.RefValid s.elements)
    (wf : s.Wf) : ({ s with connectors := s.connectors.map f } : Snapshot).Wf := by
  simp only [Snapshot.Wf] at wf ⊢
  rcases wf with ⟨hEl, hCo, hDis, _⟩
  refine ⟨hEl, ?_, ?_, ?_⟩
  · simpa only [List.map_map, Function.comp_def, fid] using hCo
  · intro e he c hc
    obtain ⟨old, ho, rfl⟩ := List.mem_map.mp hc
    rw [fid]
    exact hDis e he old ho
  · intro c hc
    obtain ⟨old, ho, rfl⟩ := List.mem_map.mp hc
    exact fref old ho

theorem addElementOpWf (cat : Catalog) (s result : Snapshot) (e : Element) (wf : s.Wf)
    (h : applyOp cat s (.addElement e) = .ok result) : result.Wf := by
  simp only [applyOp] at h
  split at h
  · contradiction
  next hf =>
    split at h
    · contradiction
    · split at h
      · contradiction
      · cases h
        exact addElementWf s e wf (by simpa using hf)

theorem addConnectorOpWf (cat : Catalog) (s result : Snapshot) (c : Connector) (wf : s.Wf)
    (h : applyOp cat s (.addConnector c) = .ok result) : result.Wf := by
  simp only [applyOp] at h
  split at h
  · contradiction
  next hf =>
    split at h
    · contradiction
    next hv =>
      cases h
      have hv' : endpointValid cat s c.fromEp = true ∧ endpointValid cat s c.toEp = true := by
        simpa using hv
      exact addConnectorWf cat s c wf (by simpa using hf) hv'.1 hv'.2

theorem update_connector_wf (cat : Catalog) (s result : Snapshot) (c : Connector)
    (wf : s.Wf) (h : applyOp cat s (.updateConnector c) = .ok result) : result.Wf := by
  have valid := applyOp_valid_touched_ports cat s result c true h
  simp only [applyOp] at h
  split at h <;> simp_all
  subst result
  apply mapConnectorWf s _ ?_ ?_ wf
  · intro old
    split <;> simp_all
  · intro old ho
    split
    · exact ⟨endpointValid_refValid cat s c.fromEp valid.1,
        endpointValid_refValid cat s c.toEp valid.2⟩
    · exact wf.2.2.2 old ho

theorem applyOp_preserves_wf (cat : Catalog) (s result : Snapshot) (op : Op)
    (wf : s.Wf) (h : applyOp cat s op = .ok result) : result.Wf := by
  cases op with
  | addElement e => exact addElementOpWf cat s result e wf h
  | updateElement e => exact update_element_wf cat s result e wf h
  | moveElement id x y => exact move_element_wf cat s result id x y wf h
  | deleteElement id mode => exact applyOp_deleteElement_wf cat s result id mode wf h
  | addConnector c => exact addConnectorOpWf cat s result c wf h
  | updateConnector c => exact update_connector_wf cat s result c wf h
  | deleteConnector id => exact applyOp_deleteConnector_wf cat s result id wf h
  | upsertStyle id => exact applyOp_style_wf cat s result id false wf h
  | deleteStyle id => exact applyOp_style_wf cat s result id true wf h


def applyOps (cat : Catalog) : Snapshot → List Op → Except Err Snapshot
  | s, [] => .ok s
  | s, op :: ops => do
    let next ← applyOp cat s op
    applyOps cat next ops

theorem applyOps_preserves_wf_given_step (cat : Catalog)
    (step : ∀ s result op, s.Wf → applyOp cat s op = .ok result → result.Wf)
    (ops : List Op) (s result : Snapshot) (wf : s.Wf)
    (h : applyOps cat s ops = .ok result) : result.Wf := by
  induction ops generalizing s with
  | nil =>
    simp [applyOps] at h
    subst result
    exact wf
  | cons op ops ih =>
    simp only [applyOps] at h
    cases he : applyOp cat s op with
    | error err =>
      rw [he] at h
      cases h
    | ok next =>
      simp [he] at h
      exact ih next (step s next op wf he) h

def applyBatch (cat : Catalog) (doc : DocState) : List Op → Except Err DocState
  | [] => .ok doc
  | op :: ops =>
    match applyOps cat doc.current (op :: ops) with
    | .error err => .error err
    | .ok next => .ok ⟨next, doc.current :: doc.undo, []⟩

theorem applyBatch_preserves_wf_given_step (cat : Catalog)
    (step : ∀ s result op, s.Wf → applyOp cat s op = .ok result → result.Wf)
    (doc result : DocState) (ops : List Op) (wf : doc.Wf)
    (h : applyBatch cat doc ops = .ok result) : result.Wf := by
  cases ops with
  | nil =>
    simp [applyBatch] at h
    subst result
    exact wf
  | cons op ops =>
    simp only [applyBatch] at h
    cases he : applyOps cat doc.current (op :: ops) with
    | error err => simp [he] at h
    | ok next =>
      simp [he] at h
      subst result
      change next.Wf ∧ (∀ s ∈ doc.current :: doc.undo, s.Wf) ∧
        (∀ s ∈ ([] : List Snapshot), s.Wf)
      refine ⟨applyOps_preserves_wf_given_step cat step (op :: ops) doc.current next wf.1 he, ?_, ?_⟩
      · intro s hs
        simp only [List.mem_cons] at hs
        rcases hs with rfl | hs
        · exact wf.1
        · exact wf.2.1 s hs
      · simp

theorem applyBatch_preserves_wf (cat : Catalog) (doc result : DocState)
    (ops : List Op) (wf : doc.Wf) (h : applyBatch cat doc ops = .ok result) : result.Wf :=
  applyBatch_preserves_wf_given_step cat (applyOp_preserves_wf cat) doc result ops wf h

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
