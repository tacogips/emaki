#!/usr/bin/env python3
"""Run the offscreen Hand5 regressions and optional fault controls."""
import importlib.util
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("hand4_check", TESTS / "hand4" / "check.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
import fault_controls

SUITES = {
    "file_window": ("file_window", ("quit_while_marked", "save_while_marked", "select_all_keeps_mark")),
    "mac": ("main", ("save_commits_mark", "refused_save_keeps_mark", "select_all_keeps_mark", "kana_vim_commands")),
    "rich_editor": ("rich_editor", ("select_all_keeps_mark", "source_save_respects_focus_and_composition",
                                   "rich_save_commits_composition")),
    "workspace_host": ("emaki_workspace_host", ("selector_keeps_mark", "rich_submit_save_shortcut_modes", "kana_vim_commands",
                                                   "kana_stream_commands", "kana_reader_commands")),
    "composer/native": ("composer_native", ("selector_keeps_mark", "kana_vim_commands")),
    "document_host/native": ("document_host_native", ("kana_vim_commands",)),
    "terminal/app": ("main", ("selector_keeps_mark", "kana_vim_commands")),
}

CONTROLS = {
    "modal-plain": ("odin/key_rules/keys_darwin.odin", "key, ok := ime.ascii_key(event)",
                    "key, ok := rune(0), false", "workspace_host", "kana_vim_commands"),
    "search-as-command": ("odin/vim_policy/policy.odin", "return s.has_prompt && s.prompt_kind != .Ex",
                          "return false", "workspace_host", "kana_vim_commands"),
    "quit-refused": ("odin/file_window/host_darwin.odin", "marked = !commit_mark(w),", "marked = has_marked(w),",
                     "file_window", "quit_while_marked"),
    "file-save-refused": ("odin/file_window/host_darwin.odin", "marked := !commit_mark(w)", "marked := has_marked(w)",
                          "file_window", "save_while_marked"),
    "file-select-all": ("odin/file_window/mark_darwin.odin",
                        '\tif intrinsics.objc_send(bool, self, "hasMarkedText") {return}\n', "",
                        "file_window", "select_all_keeps_mark"),
    "mac-save-clause": ("odin/mac/commands.odin", "document.selection_cursor(mark.to)", "document.selection_cursor(mark.from)",
                        "mac", "save_commits_mark"),
    "mac-select-all": ("odin/mac/commands.odin",
                       "\tif req.cmd == .Select_All && msync.composing(&h.sync) {return true}\n", "",
                       "mac", "select_all_keeps_mark"),
    "rich-save-refused": ("odin/rich_editor/dispatch.odin",
                          "\t\tif p.comp.active {\n"
                          "\t\t\tend := p.comp.ins.to\n"
                          "\t\t\tif !resolve_composition(p, r) {return}\n"
                          "\t\t\trc.set_selection(&p.cmds, document.selection_cursor(end))\n"
                          "\t\t}\n\t\tr.submitted = true",
                          "\t\tr.submitted = !p.comp.active",
                          "rich_editor", "source_save_respects_focus_and_composition"),
    "terminal-select-all": ("odin/terminal/app/native.odin", 'if name == "noop:" || name == "selectAll:" {',
                            'if name == "noop:" {', "terminal/app", "selector_keeps_mark"),
}


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    table = [(name, rule[0], rule[1]) for name, rule in CONTROLS.items()]
    controls = fault_controls.wanted("verify:hand5", table)
    runner.SUITES = SUITES
    runner.CONTROLS = CONTROLS
    return runner.run_all(out, controls)


if __name__ == "__main__":
    sys.exit(main())
