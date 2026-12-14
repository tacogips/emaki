// Bounded, implementation-independent model of the diagram presenter cache.
//
// Host side: one session that can be edited, undone, redone and replaced (a fresh session
// epoch and generation 1, as when a destroyed session is re-created at the same address) and
// one catalog that can be swapped (a fresh catalog epoch, generation + 1, new paint) or whose
// replacement fails. The document is one integer, the label text of element "a"; the catalog
// is one integer, the default paint of shape "flowchart/rect".
//
// Presenter side: at most one published entry (key, label, paint), a descriptor (scene and
// family selectors; 0 is the empty string) and a revision counter. `present` is the cache
// decision: an exact hit changes nothing; a failed build changes nothing; otherwise the
// revision advances once, metadata is rebuilt unless the key is unchanged, and the descriptor
// is replaced.
//
// Every step records its action and inputs in the post-state together with witness copies of
// the pre-state, so each transition property is a state predicate. The model knows nothing
// about the production code. The Odin replay builds a fresh real session, catalog and
// presenter from the decoded (op, input) fields, injects real allocation failures and
// compares every variable below after init and after every step.
module presenter {
  pure val CONTENTS: Set[int] = Set(1, 2)
  pure val PAINTS: Set[int] = Set(1, 2)
  pure val SELECTORS: Set[int] = Set(0, 1)
  pure val BOOLS: Set[bool] = Set(false, true)
  pure val MAX_GEN: int = 7
  pure val MAX_EPOCH: int = 4
  pure val MAX_REV: int = 10
  pure val MAX_UNDO: int = 2

  var op: str
  var input: List[int]
  var status: str // "ok" or "alloc"
  var hit: bool // the call was an exact hit
  var reused: bool // metadata rows were reused (same key)

  // host
  var gen: int
  var sess_epoch: int
  var cat_epoch: int
  var next_epoch: int // every epoch below it has been issued exactly once
  var content: int
  var paint: int
  var undo: List[int] // top first
  var redo: List[int]

  // presenter
  var has: bool
  var ck_s: int
  var ck_g: int
  var ck_c: int
  var scene: int
  var family: int
  var rev: int
  var label: int // content captured by the published rows
  var pshade: int // default paint captured by the published rows

  // pre-state witnesses
  var pre_gen: int
  var pre_rev: int
  var pre_has: bool
  var pre_ck_s: int
  var pre_ck_g: int
  var pre_ck_c: int
  var pre_scene: int
  var pre_family: int
  var pre_label: int
  var pre_paint: int

  action pre_witness: bool = all {
    pre_gen' = gen,
    pre_rev' = rev,
    pre_has' = has,
    pre_ck_s' = ck_s,
    pre_ck_g' = ck_g,
    pre_ck_c' = ck_c,
    pre_scene' = scene,
    pre_family' = family,
    pre_label' = label,
    pre_paint' = pshade,
  }

  action presenter_same: bool = all {
    has' = has,
    ck_s' = ck_s,
    ck_g' = ck_g,
    ck_c' = ck_c,
    scene' = scene,
    family' = family,
    rev' = rev,
    label' = label,
    pshade' = pshade,
  }

  action host_same: bool = all {
    gen' = gen,
    sess_epoch' = sess_epoch,
    cat_epoch' = cat_epoch,
    next_epoch' = next_epoch,
    content' = content,
    paint' = paint,
    undo' = undo,
    redo' = redo,
  }

  action init: bool = all {
    op' = "init",
    input' = List(),
    status' = "ok",
    hit' = false,
    reused' = false,
    gen' = 1,
    sess_epoch' = 1,
    cat_epoch' = 1,
    next_epoch' = 2,
    content' = 1,
    paint' = 1,
    undo' = List(),
    redo' = List(),
    has' = false,
    ck_s' = 0,
    ck_g' = 0,
    ck_c' = 0,
    scene' = 0,
    family' = 0,
    rev' = 0,
    label' = 0,
    pshade' = 0,
    pre_gen' = 1,
    pre_rev' = 0,
    pre_has' = false,
    pre_ck_s' = 0,
    pre_ck_g' = 0,
    pre_ck_c' = 0,
    pre_scene' = 0,
    pre_family' = 0,
    pre_label' = 0,
    pre_paint' = 0,
  }

  // ----- presenter step -----

  action present(sc: int, fam: int, inject_failure: bool): bool = {
    val same_key = has and ck_s == sess_epoch and ck_g == gen and ck_c == cat_epoch
    val is_hit = same_key and scene == sc and family == fam
    // The empty selector needs no descriptor storage, so a same-key change to it cannot
    // fail an allocation.
    val needs_alloc = not(same_key) or sc != 0 or fam != 0
    all {
      host_same,
      pre_witness,
      op' = "present",
      input' = List(sc, fam, if (inject_failure) 1 else 0),
      if (is_hit) all {
        status' = "ok",
        hit' = true,
        reused' = true,
        presenter_same,
      } else if (inject_failure and needs_alloc) all {
        status' = "alloc",
        hit' = false,
        reused' = false,
        presenter_same,
      } else all {
        status' = "ok",
        hit' = false,
        reused' = same_key,
        has' = true,
        ck_s' = sess_epoch,
        ck_g' = gen,
        ck_c' = cat_epoch,
        scene' = sc,
        family' = fam,
        rev' = rev + 1,
        label' = if (same_key) label else content,
        pshade' = if (same_key) pshade else paint,
      },
    }
  }

  // ----- host steps -----

  action host_step(name: str, xs: List[int], st: str): bool = all {
    op' = name,
    input' = xs,
    status' = st,
    hit' = false,
    reused' = false,
    presenter_same,
    pre_witness,
  }

  action edit_a(v: int): bool = all {
    gen < MAX_GEN,
    length(undo) < MAX_UNDO,
    host_step("edit", List(v), "ok"),
    gen' = gen + 1,
    sess_epoch' = sess_epoch,
    cat_epoch' = cat_epoch,
    next_epoch' = next_epoch,
    content' = v,
    paint' = paint,
    undo' = List(content).concat(undo),
    redo' = List(),
  }

  action undo_a: bool = all {
    host_step("undo", List(), "ok"),
    sess_epoch' = sess_epoch,
    cat_epoch' = cat_epoch,
    next_epoch' = next_epoch,
    paint' = paint,
    if (length(undo) == 0) all {
      gen' = gen,
      content' = content,
      undo' = undo,
      redo' = redo,
    } else all {
      gen < MAX_GEN,
      length(redo) < MAX_UNDO,
      gen' = gen + 1,
      content' = head(undo),
      undo' = tail(undo),
      redo' = List(content).concat(redo),
    },
  }

  action redo_a: bool = all {
    host_step("redo", List(), "ok"),
    sess_epoch' = sess_epoch,
    cat_epoch' = cat_epoch,
    next_epoch' = next_epoch,
    paint' = paint,
    if (length(redo) == 0) all {
      gen' = gen,
      content' = content,
      undo' = undo,
      redo' = redo,
    } else all {
      gen < MAX_GEN,
      length(undo) < MAX_UNDO,
      gen' = gen + 1,
      content' = head(redo),
      redo' = tail(redo),
      undo' = List(content).concat(undo),
    },
  }

  // A destroyed session re-created at the same address: same document ID, generation 1 and
  // counts, different content, and a fresh epoch.
  action replace_session(v: int): bool = all {
    next_epoch < MAX_EPOCH,
    host_step("replace_session", List(v), "ok"),
    gen' = 1,
    sess_epoch' = next_epoch,
    cat_epoch' = cat_epoch,
    next_epoch' = next_epoch + 1,
    content' = v,
    paint' = paint,
    undo' = List(),
    redo' = List(),
  }

  // `replace_catalog` of a catalog with the same shape IDs and widths but another paint, or
  // an injected failure that keeps the old binding.
  action swap_catalog(p: int, inject_failure: bool): bool = all {
    host_step("swap_catalog", List(p, if (inject_failure) 1 else 0), if (inject_failure) "alloc" else "ok"),
    if (inject_failure) all {
      gen' = gen,
      sess_epoch' = sess_epoch,
      cat_epoch' = cat_epoch,
      next_epoch' = next_epoch,
      content' = content,
      paint' = paint,
      undo' = undo,
      redo' = redo,
    } else all {
      next_epoch < MAX_EPOCH,
      gen < MAX_GEN,
      gen' = gen + 1,
      sess_epoch' = sess_epoch,
      cat_epoch' = next_epoch,
      next_epoch' = next_epoch + 1,
      content' = content,
      paint' = p,
      undo' = undo,
      redo' = redo,
    },
  }

  action present_any: bool = {
    nondet sc = SELECTORS.oneOf()
    nondet fam = SELECTORS.oneOf()
    nondet f = BOOLS.oneOf()
    all {
      rev < MAX_REV,
      present(sc, fam, f),
    }
  }

  action edit_any: bool = {
    nondet v = CONTENTS.oneOf()
    edit_a(v)
  }

  action replace_any: bool = {
    nondet v = CONTENTS.oneOf()
    replace_session(v)
  }

  action swap_any: bool = {
    nondet p = PAINTS.oneOf()
    nondet f = BOOLS.oneOf()
    swap_catalog(p, f)
  }

  action step: bool = any {
    present_any,
    edit_any,
    undo_a,
    redo_a,
    replace_any,
    swap_any,
  }

  // ----- properties -----

  val bounds_ok: bool = and {
    gen >= 1,
    gen <= MAX_GEN,
    rev >= 0,
    rev <= MAX_REV,
    length(undo) <= MAX_UNDO,
    length(redo) <= MAX_UNDO,
    next_epoch <= MAX_EPOCH,
  }

  // Epochs are issued once and never recycled for a different owner.
  val fresh_ok: bool = and {
    sess_epoch >= 1,
    cat_epoch >= 1,
    sess_epoch < next_epoch,
    cat_epoch < next_epoch,
    has implies and {
      ck_s >= 1,
      ck_c >= 1,
      ck_s < next_epoch,
      ck_c < next_epoch,
    },
  }

  // The central safety property: a key equal to the live source never serves other content.
  val no_stale: bool =
    (has and ck_s == sess_epoch and ck_g == gen and ck_c == cat_epoch) implies and {
      label == content,
      pshade == paint,
    }

  val coherent_ok: bool =
    (op == "present" and status == "ok") implies and {
      has,
      ck_s == sess_epoch,
      ck_g == gen,
      ck_c == cat_epoch,
      label == content,
      pshade == paint,
      length(input) == 3,
      scene == input.nth(0),
      family == input.nth(1),
    }

  val hit_ok: bool =
    hit implies and {
      op == "present",
      status == "ok",
      reused,
      rev == pre_rev,
      has == pre_has,
      ck_s == pre_ck_s,
      ck_g == pre_ck_g,
      ck_c == pre_ck_c,
      scene == pre_scene,
      family == pre_family,
      label == pre_label,
      pshade == pre_paint,
    }

  val advance_ok: bool =
    (op == "present" and status == "ok" and not(hit)) implies rev == pre_rev + 1

  val reuse_ok: bool =
    (op == "present" and status == "ok" and not(hit) and reused) implies and {
      ck_s == pre_ck_s,
      ck_g == pre_ck_g,
      ck_c == pre_ck_c,
      label == pre_label,
      pshade == pre_paint,
    }

  val rebuild_ok: bool =
    (op == "present" and status == "ok" and not(hit) and not(reused)) implies and {
      not(pre_has) or ck_s != pre_ck_s or ck_g != pre_ck_g or ck_c != pre_ck_c,
    }

  // A failure exposes nothing and preserves the old publication and revision.
  val rollback_ok: bool =
    status == "alloc" implies and {
      not(hit),
      rev == pre_rev,
      has == pre_has,
      ck_s == pre_ck_s,
      ck_g == pre_ck_g,
      ck_c == pre_ck_c,
      scene == pre_scene,
      family == pre_family,
      label == pre_label,
      pshade == pre_paint,
      gen == pre_gen,
    }

  // Only `present` touches the presenter.
  val host_ok: bool =
    op != "present" implies and {
      rev == pre_rev,
      has == pre_has,
      ck_s == pre_ck_s,
      ck_g == pre_ck_g,
      ck_c == pre_ck_c,
      scene == pre_scene,
      family == pre_family,
      label == pre_label,
      pshade == pre_paint,
    }

  val init_ok: bool =
    op == "init" implies and {
      not(has),
      rev == 0,
      gen == 1,
      status == "ok",
      not(hit),
    }

  val safe: bool = and {
    bounds_ok,
    fresh_ok,
    no_stale,
    coherent_ok,
    hit_ok,
    advance_ok,
    reuse_ok,
    rebuild_ok,
    rollback_ok,
    host_ok,
    init_ok,
  }

  // ----- scenarios -----

  run replacement_run = init
    .then(present(0, 0, false))
    .then(replace_session(2))
    .then(present(0, 0, false))
    .expect(label == 2 and not(reused) and rev == 2 and ck_s == 2)

  run hit_after_noop_undo_run = init
    .then(present(1, 0, false))
    .then(undo_a)
    .then(present(1, 0, false))
    .expect(hit and rev == 1)

  run failure_then_retry_run = init
    .then(present(0, 0, true))
    .expect(status == "alloc" and rev == 0 and not(has))
    .then(present(0, 0, false))
    .expect(status == "ok" and rev == 1 and has)
}
