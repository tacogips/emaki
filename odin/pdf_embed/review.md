# pdf_embed evidence mapping

This file maps the four pinned Rust files to current Odin and tests. It records no reviewer verdict. The approved contract is [design.md](design.md).

Pinned reference is `6937479572a8e8fa83aecd514469fa73a44d409d`.

## crates/emaki-pdf-gpui/src/embed.rs

| Rust behavior | Odin owner | Test |
| --- | --- | --- |
| `resolve_embed` Page, Book and Fallback outcomes | `resolve` and `cb_mount` in embed.odin | `resolver_reports_explicit_fallbacks_and_stale_identity` in embed_test.odin |
| Fallback card text for a bad or missing source | `fallback_of` returns the error, reason and `eh.placeholder_label`. This replaces the Rust message strings | same test, including Out_Of_Range, Invalid_Spec, Unavailable and retry after recovery |
| `PdfPageEmbed` crop, set_visible, set_highlights, set_tool | `layout`, `set_visible`, `set_highlights`, `set_tool` | `page_frames_show_the_crop_and_matching_highlights_only`, `real_pdf_embed_crop_maps_slot_points_to_page_points` |
| Page pointer selection carries the embed id | `down`, `move`, `up` with `extract_abs` | `text_drag_selects_with_slot_identity_in_either_direction`, `lasso_uses_ordered_points_and_image_hits_on_the_absolute_page`, `gesture_rules_browse_padding_cancel_hide_resize_and_stale_up` |
| Page paint, content mask and bitmap cache consumer | `frame_prepare` in embed.odin and gpu.odin | `gpu_page_readback_at_1x_and_2x`, `real_pdf_page_pixels_match_fixture_at_1x_and_2x` |
| Consumer release on drop | `cb_retire`, `poll` and `destroy` | `gpu_page_stale_submit_refused_destroy_and_drain`, `destroy_closes_hosts_and_a_closed_value_is_inert` |
| `PdfBookEmbed` reader or catalog child, `can_scroll`, visibility, highlights | catalog.odin, `choose_page`, `can_scroll`, `scroll` | `book_hosts_a_reader_with_page_choice_visibility_and_scroll_bubbling`, `catalog_wheel_bubbles_at_the_top_and_when_the_content_fits`, `catalog_highlights_are_copied_replaced_and_validated` |
| Book selection | slot element id and original source id overwrite the child values | `book_selection_carries_slot_identity_and_highlights_replace`, `catalog_lasso_selection_carries_slot_identity_and_original_source` |
| Book crop applied to every selected page | crop.odin adapter | `cropped_reader_books_retire_first_range_first`, `cropped_catalog_gesture_extracts_from_the_original_in_full_page_space`, `gpu_cropped_reader_book_readback_at_1x_and_2x` |

## crates/emaki-pdf-gpui/src/lib.rs

The `PdfPageEmbed`, `PdfBookEmbed` and `PdfSourceResolver` exports map to `Embeds` with `resolve`, the page and book slot forms, and `element_host.Provider`. The cache, catalog, reader and viewport exports keep their owners in pdf_cache, catalog_view, pdf_reader and pdf_viewport, as the existing rows record. Rust module re-exports have no Odin equivalent because Odin imports packages by path.

## crates/emaki-gpui/src/kit/pdf_embed/renderer.rs

| Rust behavior | Odin owner | Test |
| --- | --- | --- |
| Hide, show and retire effects per host | `set_host_visible`, `report`, `cb_visibility`, `cb_retire` | `a_new_revision_drops_old_tokens_and_pixels`, `same_revision_deletion_hides_and_undo_gets_fresh_identity` |
| Stale lookup draws nothing and a live slot is reused | `resolve`, stale error and cleared frame | `resolver_reports_explicit_fallbacks_and_stale_identity` |
| Release host drops its slots | `release` | `destroy_closes_hosts_and_a_closed_value_is_inert` |

Remaining gap. No editor or document view imports pdf_embed. Only tests/pdf_embed/consumer composes it, so editor composition of the interactive embed is unproven.

## crates/emaki-gpui/src/kit/pdf_embed.rs

The file only declares host_embeds, markdown and renderer. The first two rows are reviewed. The renderer row stays open, so this row stays open.
