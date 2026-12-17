#+build darwin
package imageio

// Keep one definition of each framework data symbol in a linked program.
// A duplicate foreign global can acquire a private suffix in optimized builds.
foreign import framework "system:ImageIO.framework"

foreign framework {
	kCGImageSourceShouldCacheImmediately: rawptr
	kCGImageSourceShouldCache: rawptr
	kCGImageSourceCreateThumbnailFromImageAlways: rawptr
	kCGImageSourceCreateThumbnailWithTransform: rawptr
	kCGImageSourceThumbnailMaxPixelSize: rawptr
	kCGImagePropertyPixelWidth: rawptr
	kCGImagePropertyPixelHeight: rawptr
	kCGImagePropertyOrientation: rawptr
	kCGImageSourceShouldAllowFloat: rawptr
}
