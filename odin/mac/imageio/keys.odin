#+build darwin
package imageio

// Intentionally empty. ImageIO is used only inside Gekko's image_codec, which looks its keys
// up at run time. tests/gekko_image_codec/check.py fails if a declaration returns here.
