import { PARSER_CLASSES, PARSER_TABLE } from './generated/parser-table';

/**
 * Escape-sequence parser. The transition table is generated from the Lean model in `proofs/`
 * (`Emaki.Parser.transition`); this file is the interpreter for that table and mirrors
 * `Emaki.Parser.step` line for line. Keep the two in step: the differential test compares them.
 */
export const MAX_PARAMS = 32;
export const MAX_PARAM_VALUE = 65535;
export const MAX_OSC_LENGTH = 4096;

// State numbers match `Emaki.Parser.State.toNat`.
const GROUND = 0, ESCAPE = 1, CSI_ENTRY = 3, DCS_ENTRY = 7, OSC_STRING = 12, STAY = 15;
// Action numbers match `Emaki.Parser.Action.toNat`.
const ACT_PRINT = 1, ACT_EXECUTE = 2, ACT_COLLECT = 3, ACT_PARAM = 4, ACT_ESC = 5, ACT_CSI = 6, ACT_OSC_PUT = 7;

export interface CsiParams {
  /** Parameter values; an omitted parameter is 0. */
  readonly values: Uint16Array;
  /** 1 when the parameter was introduced by `:` (a sub-parameter of the previous one). */
  readonly sub: Uint8Array;
  readonly count: number;
}
export interface ParserHandler {
  /** Printable text `text.slice(from, to)`; never contains C0, DEL or C1 code units. */
  print(text: string, from: number, to: number): void;
  execute(code: number): void;
  /** `collect` holds the private prefix and intermediates, most recent in the low byte (0 when none). */
  csi(final: number, collect: number, params: CsiParams): void;
  esc(final: number, collect: number): void;
  osc(data: string): void;
}

export class VtParser implements CsiParams {
  readonly values = new Uint16Array(MAX_PARAMS);
  readonly sub = new Uint8Array(MAX_PARAMS);
  count = 0;
  private state = GROUND;
  private collect = 0;
  private collected = 0;
  private ignore = false;
  private osc = '';
  private oscLength = 0;
  constructor(private readonly handler: ParserHandler) {}

  reset(): void { this.state = GROUND; this.clear(); this.osc = ''; this.oscLength = 0; }
  /** True when no sequence is in progress, so a chunk boundary here loses nothing. */
  get idle(): boolean { return this.state === GROUND; }

  feed(text: string): void {
    const table = PARSER_TABLE, handler = this.handler, length = text.length;
    let state = this.state, i = 0;
    while (i < length) {
      let c = text.charCodeAt(i);
      if (state === GROUND && c >= 0x20 && c !== 0x7f && (c < 0x80 || c >= 0xa0)) {
        let j = i + 1;
        while (j < length) { c = text.charCodeAt(j); if (c < 0x20 || c === 0x7f || (c >= 0x80 && c < 0xa0)) break; j++; }
        handler.print(text, i, j); i = j; continue;
      }
      // The model consumes code points: a surrogate pair is one input.
      let size = 1;
      if (c >= 0xd800 && c < 0xdc00 && i + 1 < length) { const low = text.charCodeAt(i + 1); if (low >= 0xdc00 && low < 0xe000) size = 2; }
      const entry = table[state * PARSER_CLASSES + (c < 0xa0 ? c : 0xa0)]!, action = entry >> 4, next = entry & 15;
      if (next !== STAY && state === OSC_STRING) { handler.osc(this.osc); this.osc = ''; this.oscLength = 0; }
      switch (action) {
        case ACT_PRINT: handler.print(text, i, i + size); break;
        case ACT_EXECUTE: handler.execute(c); break;
        case ACT_COLLECT:
          if (this.collected < 2) { this.collect = (this.collect << 8) | c; this.collected++; } else this.ignore = true;
          break;
        case ACT_PARAM: this.param(c); break;
        case ACT_ESC: if (!this.ignore) handler.esc(c, this.collect); break;
        case ACT_CSI: if (!this.ignore) handler.csi(c, this.collect, this); break;
        case ACT_OSC_PUT: if (this.oscLength < MAX_OSC_LENGTH) { this.osc += size === 1 ? text[i] : text.slice(i, i + 2); this.oscLength++; } break;
      }
      if (next !== STAY) {
        state = next;
        if (next === GROUND || next === ESCAPE || next === CSI_ENTRY || next === DCS_ENTRY) this.clear();
      }
      i += size;
    }
    this.state = state;
  }

  private clear(): void { this.count = 0; this.collect = 0; this.collected = 0; this.ignore = false; }
  private param(c: number): void {
    if (this.count === 0) { this.count = 1; this.values[0] = 0; this.sub[0] = 0; }
    if (c === 0x3a || c === 0x3b) {
      if (this.count < MAX_PARAMS) { this.values[this.count] = 0; this.sub[this.count] = c === 0x3a ? 1 : 0; this.count++; }
      else this.ignore = true;
      return;
    }
    const at = this.count - 1;
    this.values[at] = Math.min(MAX_PARAM_VALUE, this.values[at]! * 10 + (c - 0x30));
  }
}
