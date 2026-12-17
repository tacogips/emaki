# Withdrawal and release

The catalog test conflict recorded in the design review is resolved.
The catalog's demand protocol and the cache model distinguish two events.

* An empty window, hidden view or replaced range withdraws the stored
  demand of a registered consumer. If its peer still needs a deferred
  page, the page remains deferred. Showing the view alone publishes no
  new request.
* Closing the view releases the registration. A successful release clears
  deferrals, as specified in `do_release` and the cache design. A deferred
  page with remaining demand becomes missing. The peer remains subscribed.
  Neither the release nor a mailbox notification dispatches the page.

The catalog regression checks these outcomes before and after notification,
including the exact registration and release counts. No change to the
ordinary demand, visibility or release policies is needed.
