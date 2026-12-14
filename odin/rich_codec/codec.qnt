// Bounded lifecycle model of package rich_codec.
//
// The model does not parse JSON. Each named source has a ground truth that
// shares no code with the Odin package: whether it is a valid emaki-doc-v1
// envelope, which abstract document it denotes (1 or 2; the unknown-field
// source denotes document 1 because unknown fields are dropped), and which
// error class a rejected source must produce.
//
// Variables mirror the production owners:
//   doc  - the decoded envelope currently held (0 = none/destroyed)
//   enc  - the encoded snapshot currently held (0 = none/destroyed); it is the
//          canonical text of document `enc` and owns its bytes independently
//   pdoc, penc - the values before the last action (transaction witnesses)
//   inj  - an allocation failure was injected at the first allocation
//
// Actions: decode (valid, invalid and failing allocation), encode, restore
// into the rich store, destroy of either owner in any order. Failed decode and
// encode must leave both owners untouched (transactional replacement), and a
// destroyed owner must not affect the other (independent deep ownership).
//
// Sampled coverage only. It is not a proof (see proofs/Codec.lean) and says
// nothing about byte level Rust parity (the coordinator's differential harness
// covers that).
module codec {
  type Truth = { ok: bool, doc: int, err: str }

  var op: str
  var src: str
  var inj: bool
  var err: str
  var doc: int
  var enc: int
  var pdoc: int
  var penc: int

  pure val SOURCES: Set[str] = Set(
    "min", "one", "min_unknown", "syntax", "schema", "utf8", "dup", "deep"
  )

  pure def truth(s: str): Truth =
    if (s == "min") { ok: true, doc: 1, err: "None" }
    else if (s == "one") { ok: true, doc: 2, err: "None" }
    else if (s == "min_unknown") { ok: true, doc: 1, err: "None" }
    else if (s == "syntax") { ok: false, doc: 0, err: "Syntax" }
    else if (s == "schema") { ok: false, doc: 0, err: "Schema" }
    else if (s == "utf8") { ok: false, doc: 0, err: "Invalid_Utf8" }
    else if (s == "dup") { ok: false, doc: 0, err: "Schema" }
    else { ok: false, doc: 0, err: "Limit_Exceeded" }

  // ----- actions -----

  action post(o: str, s: str, i: bool, e: str, d: int, n: int): bool = all {
    op' = o,
    src' = s,
    inj' = i,
    err' = e,
    pdoc' = doc,
    penc' = enc,
    doc' = d,
    enc' = n,
  }

  action init = all {
    op' = "init",
    src' = "",
    inj' = false,
    err' = "None",
    doc' = 0,
    enc' = 0,
    pdoc' = 0,
    penc' = 0,
  }

  // An injected failure targets a source that would otherwise be accepted, so
  // the expected error is unambiguous.
  action decodeA(s: str, injectOOM: bool): bool = all {
    not(injectOOM) or truth(s).ok,
    if (injectOOM) post("decode", s, true, "Out_Of_Memory", doc, enc)
    else if (truth(s).ok) post("decode", s, false, "None", truth(s).doc, enc)
    else post("decode", s, false, truth(s).err, doc, enc),
  }

  action encodeA(injectOOM: bool): bool = all {
    doc != 0,
    if (injectOOM) post("encode", "", true, "Out_Of_Memory", doc, enc)
    else post("encode", "", false, "None", doc, doc),
  }

  action restoreA: bool = all {
    doc != 0,
    post("restore", "", false, "None", doc, enc),
  }

  action destroyDocA: bool = post("destroy_doc", "", false, "None", 0, enc)
  action destroyEncA: bool = post("destroy_enc", "", false, "None", doc, 0)

  action step = {
    nondet s = SOURCES.oneOf()
    nondet f = Set(false, true).oneOf()
    any {
      decodeA(s, f),
      encodeA(f),
      restoreA,
      destroyDocA,
      destroyEncA,
    }
  }

  // ----- invariants -----

  pure def transOk(o: str, s: str, e: str, d: int, n: int, pd: int, pn: int): bool =
    if (o == "init") and { d == 0, n == 0, e == "None" }
    else if (o == "decode")
      (if (e == "None") and { truth(s).ok, d == truth(s).doc, n == pn }
       else and { d == pd, n == pn, e == "Out_Of_Memory" or e == truth(s).err })
    else if (o == "encode")
      (if (e == "None") and { d == pd, n == d }
       else and { d == pd, n == pn, e == "Out_Of_Memory" })
    else if (o == "restore") and { d == pd, n == pn, d != 0, e == "None" }
    else if (o == "destroy_doc") and { d == 0, n == pn, e == "None" }
    else if (o == "destroy_enc") and { n == 0, d == pd, e == "None" }
    else false

  val safe = and {
    doc >= 0 and doc <= 2,
    enc >= 0 and enc <= 2,
    // Only an injected failure reports Out_Of_Memory.
    (err == "Out_Of_Memory") == inj,
    // Source names are bounded and syntactic errors never leave a document.
    (op == "decode") implies SOURCES.contains(src),
    transOk(op, src, err, doc, enc, pdoc, penc),
  }

  // ----- witnesses (deterministic runs) -----

  run lifecycle_run =
    init.then(decodeA("min", false)).then(encodeA(false))
      .then(destroyDocA).then(destroyEncA)
      .expect(doc == 0 and enc == 0 and err == "None")

  run unknown_fields_run =
    init.then(decodeA("min_unknown", false)).then(encodeA(false))
      .expect(doc == 1 and enc == 1)

  run invalid_syntax_run =
    init.then(decodeA("min", false)).then(decodeA("syntax", false))
      .expect(doc == 1 and err == "Syntax")
  run invalid_schema_run =
    init.then(decodeA("min", false)).then(decodeA("schema", false))
      .expect(doc == 1 and err == "Schema")
  run invalid_utf8_run =
    init.then(decodeA("min", false)).then(decodeA("utf8", false))
      .expect(doc == 1 and err == "Invalid_Utf8")
  run duplicate_canvas_run =
    init.then(decodeA("one", false)).then(decodeA("dup", false))
      .expect(doc == 2 and err == "Schema")
  run nesting_limit_run =
    init.then(decodeA("min", false)).then(decodeA("deep", false))
      .expect(doc == 1 and err == "Limit_Exceeded")

  // Every rejection class over a live result, then a fresh success.
  run invalid_run =
    init.then(decodeA("min", false)).then(encodeA(false))
      .then(decodeA("syntax", false)).then(decodeA("schema", false))
      .then(decodeA("utf8", false)).then(decodeA("dup", false))
      .then(decodeA("deep", false))
      .expect(doc == 1 and enc == 1 and err == "Limit_Exceeded")

  // Both operations fail their first allocation, owners survive, retry works.
  run failure_run =
    init.then(decodeA("min", false)).then(encodeA(false))
      .then(decodeA("one", true)).then(encodeA(true))
      .then(decodeA("one", false)).then(encodeA(false))
      .expect(doc == 2 and enc == 2 and err == "None")

  // A destination is reusable after any failure.
  run reuse_after_failure_run =
    init.then(decodeA("min", false)).then(decodeA("syntax", false))
      .then(decodeA("one", false)).then(encodeA(false))
      .expect(doc == 2 and enc == 2 and err == "None")

  // Injected allocation failures leave both owners untouched.
  run decode_oom_run =
    init.then(decodeA("min", false)).then(decodeA("one", true))
      .expect(doc == 1 and err == "Out_Of_Memory")
  run encode_oom_run =
    init.then(decodeA("min", false)).then(encodeA(false))
      .then(decodeA("one", false)).then(encodeA(true))
      .expect(doc == 2 and enc == 1 and err == "Out_Of_Memory")

  // Owners are independent: either may be destroyed first and the other keeps
  // its value; a fresh decode replaces a held document.
  run destroy_doc_first_run =
    init.then(decodeA("min", false)).then(encodeA(false)).then(destroyDocA)
      .expect(doc == 0 and enc == 1)
  run destroy_enc_first_run =
    init.then(decodeA("one", false)).then(encodeA(false)).then(destroyEncA)
      .expect(doc == 2 and enc == 0)
  run replace_document_run =
    init.then(decodeA("min", false)).then(encodeA(false))
      .then(decodeA("one", false))
      .expect(doc == 2 and enc == 1)

  // Restoring into the rich store is a separate step and needs a document.
  run restore_run =
    init.then(decodeA("one", false)).then(restoreA)
      .expect(doc == 2 and err == "None")
  run restore_without_document_refusal = init.then(restoreA).fail()
  run encode_without_document_refusal = init.then(encodeA(false)).fail()
}
