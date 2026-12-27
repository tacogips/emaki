#+build darwin
package emaki_drawing_window

// Native key events are translated into host intents by the shared drawing_tools
// package; these are its names in this window.

import tools "../drawing_tools"

Intent :: tools.Intent
Key_Plan :: tools.Key_Plan
RELEVANT :: tools.RELEVANT
plan_key :: tools.plan_key
