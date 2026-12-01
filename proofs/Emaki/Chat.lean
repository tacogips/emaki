/-
  Emaki/Chat.lean: Formal specification of Emaki Chat (History view + Composer input):
  - Append-only finalized message history (rich text, code, image/video/canvas attachments)
  - Streaming assistant chunks isolated to the active streaming message
  - Independent editable composer buffer (edits never mutate history)
  - Strictly monotonic unique message IDs & read-only Vim/Hop history navigation.
-/

import Emaki.Doc
import Emaki.Vim

namespace Emaki.Chat

open Emaki.Doc
open Emaki.Vim

inductive ChatRole where
  | system
  | user
  | assistant
  deriving Repr, DecidableEq

/-- A single message in the chat history. -/
structure ChatMessage where
  id        : Nat
  role      : ChatRole
  content   : List Char
  streaming : Bool
  deriving Repr, DecidableEq

/-- Full chat session state separating finalized/streaming history from the editable composer. -/
structure ChatState where
  history   : List ChatMessage
  nextId    : Nat
  composer  : List Char
  sel       : Selection
  navMsgIdx : Option Nat
  vimMode   : VimMode
  deriving Repr, DecidableEq

/-- Well-formedness: all message IDs are strictly below `nextId`, pairwise unique,
    and composer selection is within bounds. -/
def ChatState.Wf (s : ChatState) : Prop :=
  (∀ m ∈ s.history, m.id < s.nextId) ∧
  (s.history.map (·.id)).Nodup ∧
  s.sel.Wf s.composer.length

def ChatState.empty : ChatState :=
  { history := [], nextId := 0, composer := [], sel := { anchor := 0, head := 0 }
  , navMsgIdx := none, vimMode := .insert }

theorem ChatState.empty_wf : ChatState.empty.Wf := by
  refine ⟨by simp [ChatState.empty], by simp [ChatState.empty], ?_⟩
  simp [ChatState.empty, Selection.Wf]

/-- Edit the composer buffer (typing, paste, backspace, rich/media placeholder insertion). -/
def editComposer (s : ChatState) (e : Edit) (nextSel : Selection) : ChatState :=
  if e.fromPos ≤ e.toPos && e.toPos ≤ s.composer.length then
    let c' := applyEdit s.composer e
    { s with composer := c', sel := nextSel.clamp c'.length }
  else
    s

/-- Editing the composer NEVER modifies chat history or message IDs. -/
theorem editComposer_preserves_history (s : ChatState) (e : Edit) (nextSel : Selection) :
    (editComposer s e nextSel).history = s.history ∧
    (editComposer s e nextSel).nextId = s.nextId := by
  unfold editComposer
  split <;> simp

theorem editComposer_wf (s : ChatState) (e : Edit) (nextSel : Selection) (hwf : s.Wf) :
    (editComposer s e nextSel).Wf := by
  unfold editComposer
  split
  · refine ⟨hwf.1, hwf.2.1, Selection.clamp_wf _ _⟩
  · exact hwf

/-- Submit a non-empty composer as a new finalized user message and clear the composer. -/
def submitComposer (s : ChatState) : ChatState :=
  if s.composer.isEmpty then s
  else
    let msg : ChatMessage :=
      { id := s.nextId, role := .user, content := s.composer, streaming := false }
    { s with
      history  := s.history ++ [msg]
      nextId   := s.nextId + 1
      composer := []
      sel      := { anchor := 0, head := 0 } }

theorem nodup_append_singleton {α : Type} {xs : List α} {x : α}
    (hnd : xs.Nodup) (hnot : x ∉ xs) : (xs ++ [x]).Nodup := by
  rw [List.nodup_append]
  refine ⟨hnd, by simp, ?_⟩
  intro a ha b hb heq
  simp only [List.mem_singleton] at hb
  subst hb; subst heq
  exact hnot ha

/-- Submitting the composer preserves `Wf` (strictly increasing unique IDs, empty composer). -/
theorem submitComposer_wf (s : ChatState) (hwf : s.Wf) :
    (submitComposer s).Wf := by
  rcases hwf with ⟨hlt, hnd, hsel⟩
  unfold submitComposer
  split
  · exact ⟨hlt, hnd, hsel⟩
  · unfold ChatState.Wf
    dsimp only
    refine ⟨?_, ?_, by simp [Selection.Wf]⟩
    · intro m hm
      simp only [List.mem_append, List.mem_singleton] at hm
      rcases hm with hmem | rfl
      · have := hlt m hmem; omega
      · dsimp only; omega
    · rw [List.map_append, List.map_singleton]
      apply nodup_append_singleton hnd
      intro hmem
      rcases List.mem_map.mp hmem with ⟨m, hm, heq⟩
      have := hlt m hm
      dsimp only at heq
      omega

/-- Append a streaming chunk to the specific message `msgId` ONLY if it is currently streaming.
    This avoids losing chunks if the user submits a new message while an earlier assistant message
    is still streaming. -/
def appendStreamById (s : ChatState) (msgId : Nat) (chunk : List Char) : ChatState :=
  { s with
    history := s.history.map fun m =>
      if m.id == msgId && m.streaming then { m with content := m.content ++ chunk } else m }

/-- Finalize (finish or cancel) streaming on message `msgId`. -/
def finishStreamById (s : ChatState) (msgId : Nat) : ChatState :=
  { s with
    history := s.history.map fun m =>
      if m.id == msgId then { m with streaming := false } else m }

/-- Start a new streaming assistant message with strictly increasing ID `nextId`. -/
def startAssistantStream (s : ChatState) : ChatState × Nat :=
  let id := s.nextId
  let msg : ChatMessage := { id := id, role := .assistant, content := [], streaming := true }
  ({ s with history := s.history ++ [msg], nextId := id + 1 }, id)

theorem appendStreamById_preserves_ids (s : ChatState) (msgId : Nat) (chunk : List Char) :
    (appendStreamById s msgId chunk).history.map (·.id) = s.history.map (·.id) := by
  unfold appendStreamById
  simp only [List.map_map]
  congr 1
  funext m
  simp only [Function.comp_apply]
  split <;> rfl

/-- Streaming chunks NEVER modify the composer, any finalized message, or any message with `id ≠ msgId`. -/
theorem appendStreamById_preserves_composer_and_finalized
    (s : ChatState) (msgId : Nat) (chunk : List Char) :
    (appendStreamById s msgId chunk).composer = s.composer ∧
    ∀ m ∈ s.history, (m.id ≠ msgId ∨ m.streaming = false) →
      m ∈ (appendStreamById s msgId chunk).history := by
  refine ⟨rfl, ?_⟩
  intro m hm hguard
  unfold appendStreamById
  dsimp only
  rw [List.mem_map]
  refine ⟨m, hm, ?_⟩
  rcases hguard with hne | hfin
  · have : (m.id == msgId) = false := beq_false_of_ne hne
    simp [this]
  · simp [hfin]

theorem appendStreamById_wf (s : ChatState) (msgId : Nat) (chunk : List Char) (hwf : s.Wf) :
    (appendStreamById s msgId chunk).Wf := by
  rcases hwf with ⟨hlt, hnd, hsel⟩
  refine ⟨?_, ?_, hsel⟩
  · intro m hm
    unfold appendStreamById at hm
    dsimp only at hm
    rcases List.mem_map.mp hm with ⟨orig, horig, rfl⟩
    have := hlt orig horig
    unfold appendStreamById
    dsimp only
    split <;> simpa using this
  · rw [appendStreamById_preserves_ids]
    exact hnd

/-- Read-only Vim/Hop navigation over chat history messages. -/
def navigateHistory (s : ChatState) (msgIdx : Nat) : ChatState :=
  if s.history.isEmpty then s
  else
    { s with
      navMsgIdx := some (min msgIdx (s.history.length - 1))
      vimMode   := .normal }

theorem navigateHistory_readOnly (s : ChatState) (msgIdx : Nat) :
    (navigateHistory s msgIdx).history = s.history ∧
    (navigateHistory s msgIdx).composer = s.composer := by
  unfold navigateHistory
  split <;> simp

end Emaki.Chat
