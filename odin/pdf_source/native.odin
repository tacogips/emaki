#+private
#+build darwin
// native.odin: public system framework bindings only (CoreFoundation, CoreGraphics, PDFKit and
// the Objective-C runtime through Odin's objc intrinsics). No C shim, no private selectors.
//
// ABI notes (64-bit Darwin): NSUInteger/NSInteger are 64-bit, NSRange is {location, length},
// CGFloat is f64 and CGRect/CGAffineTransform cross by value. Struct returns use objc_msgSend,
// which is correct on arm64. x86_64 struct returns of CGRect would need objc_msgSend_stret;
// that path is not exercised or verified here.
package pdf_source

import pdf "../../vendor/odin-pdf"

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

foreign import frameworks {
	"system:CoreFoundation.framework",
	"system:CoreGraphics.framework",
	"system:Foundation.framework",
	"system:PDFKit.framework",
}

Rawref :: rawptr

// CGPDFObjectType values.
PDF_OBJECT_STREAM :: i32(9)

// CGBitmapInfo: kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big.
BITMAP_INFO_RGBA_PREMULTIPLIED_BIG :: u32(1 | (4 << 12))

// CGInterpolationQuality high.
INTERPOLATION_HIGH :: i32(3)

Outline_Dict_Callback :: #type proc "c" (key: cstring, value: Rawref, user: rawptr)

Scanner_Callback :: #type proc "c" (scanner: Rawref, info: rawptr)

@(default_calling_convention = "c")
foreign frameworks {
	// CoreFoundation
	CFDataGetBytePtr :: proc(data: Rawref) -> [^]u8 ---
	CFDataGetLength :: proc(data: Rawref) -> int ---
	CFRelease :: proc(ref: Rawref) ---
	CFStringCreateWithCharacters :: proc(allocator: Rawref, chars: [^]u16, count: int) -> Rawref ---

	// CoreGraphics: documents and pages
	CGPDFPageGetBoxRect :: proc(pdf_page: Rawref, box: i32) -> Rect ---
	CGPDFPageGetRotationAngle :: proc(pdf_page: Rawref) -> i32 ---
	CGPDFPageGetDrawingTransform :: proc(pdf_page: Rawref, box: i32, rect: Rect, rotate: i32, preserve_aspect_ratio: bool) -> Affine ---

	// CoreGraphics: retained catalog destination operands
	CGPDFDocumentGetCatalog :: proc(doc: Rawref) -> Rawref ---
	CGPDFPageGetDictionary :: proc(pdf_page: Rawref) -> Rawref ---
	CGPDFDictionaryGetCount :: proc(dict: Rawref) -> uint ---
	CGPDFDictionaryGetObject :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetString :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryApplyFunction :: proc(dict: Rawref, callback: Outline_Dict_Callback, user: rawptr) ---
	CGPDFArrayGetObject :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFArrayGetDictionary :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFArrayGetString :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFArrayGetName :: proc(array: Rawref, index: uint, value: ^cstring) -> bool ---
	CGPDFObjectGetType :: proc(obj: Rawref) -> i32 ---
	CGPDFStringGetLength :: proc(s: Rawref) -> uint ---
	CGPDFStringGetBytePtr :: proc(s: Rawref) -> [^]u8 ---

	// CoreGraphics: bitmap drawing
	CGColorSpaceRelease :: proc(space: Rawref) ---
	CGBitmapContextCreate :: proc(data: rawptr, width, height, bits_per_component, bytes_per_row: uint, space: Rawref, bitmap_info: u32) -> Rawref ---
	CGContextRelease :: proc(ctx: Rawref) ---
	CGContextSetRGBFillColor :: proc(ctx: Rawref, r, g, b, a: f64) ---
	CGContextFillRect :: proc(ctx: Rawref, rect: Rect) ---
	CGContextSetInterpolationQuality :: proc(ctx: Rawref, quality: i32) ---
	CGContextSetAllowsAntialiasing :: proc(ctx: Rawref, allows: bool) ---
	CGContextSetShouldAntialias :: proc(ctx: Rawref, should: bool) ---
	CGContextSetAllowsFontSmoothing :: proc(ctx: Rawref, allows: bool) ---
	CGContextSetShouldSmoothFonts :: proc(ctx: Rawref, should: bool) ---
	CGContextSetAllowsFontSubpixelPositioning :: proc(ctx: Rawref, allows: bool) ---
	CGContextSetShouldSubpixelPositionFonts :: proc(ctx: Rawref, should: bool) ---
	CGContextTranslateCTM :: proc(ctx: Rawref, tx, ty: f64) ---
	CGContextScaleCTM :: proc(ctx: Rawref, sx, sy: f64) ---
	CGContextClipToRect :: proc(ctx: Rawref, rect: Rect) ---
	CGContextConcatCTM :: proc(ctx: Rawref, t: Affine) ---
	CGContextDrawPDFPage :: proc(ctx: Rawref, pdf_page: Rawref) ---

	// CoreGraphics: content stream scanning
	CGPDFOperatorTableCreate :: proc() -> Rawref ---
	CGPDFOperatorTableSetCallback :: proc(table: Rawref, name: cstring, callback: Scanner_Callback) ---
	CGPDFOperatorTableRelease :: proc(table: Rawref) ---
	CGPDFContentStreamCreateWithPage :: proc(pdf_page: Rawref) -> Rawref ---
	CGPDFContentStreamCreateWithStream :: proc(stream: Rawref, resources: Rawref, parent: Rawref) -> Rawref ---
	CGPDFContentStreamRelease :: proc(cs: Rawref) ---
	CGPDFContentStreamGetResource :: proc(cs: Rawref, category: cstring, name: cstring) -> Rawref ---
	CGPDFScannerCreate :: proc(cs: Rawref, table: Rawref, info: rawptr) -> Rawref ---
	CGPDFScannerScan :: proc(scanner: Rawref) -> bool ---
	CGPDFScannerStop :: proc(scanner: Rawref) ---
	CGPDFScannerRelease :: proc(scanner: Rawref) ---
	CGPDFScannerPopName :: proc(scanner: Rawref, value: ^cstring) -> bool ---
	CGPDFScannerPopNumber :: proc(scanner: Rawref, value: ^f64) -> bool ---
	CGPDFObjectGetValue :: proc(obj: Rawref, type: i32, value: rawptr) -> bool ---
	CGPDFStreamGetDictionary :: proc(stream: Rawref) -> Rawref ---
	CGPDFDictionaryGetName :: proc(dict: Rawref, key: cstring, value: ^cstring) -> bool ---
	CGPDFDictionaryGetArray :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetDictionary :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFArrayGetCount :: proc(array: Rawref) -> uint ---
	CGPDFArrayGetNumber :: proc(array: Rawref, index: uint, value: ^f64) -> bool ---

}

// ---------------------------------------------------------------------------------------
// PDFKit classes. Declared against NSObject so receivers type-check as Objective-C objects.

PDFPage :: pdf.PDFPage

@(objc_class = "PDFSelection")
PDFSelection :: struct {
	using _: NS.Object,
}

msg :: intrinsics.objc_send

kit_page_string :: pdf.kit_page_string

kit_page_selection_range :: proc(pg: ^PDFPage, range: NS.Range) -> ^PDFSelection {
	return msg(^PDFSelection, pg, "selectionForRange:", range)
}

kit_page_selection_rect :: proc(pg: ^PDFPage, rect: Rect) -> ^PDFSelection {
	return msg(^PDFSelection, pg, "selectionForRect:", rect)
}

kit_selection_string :: proc(sel: ^PDFSelection) -> ^NS.String {
	return msg(^NS.String, sel, "string")
}

kit_selection_lines :: proc(sel: ^PDFSelection) -> ^NS.Array {
	return msg(^NS.Array, sel, "selectionsByLine")
}

kit_selection_bounds :: proc(sel: ^PDFSelection, pg: ^PDFPage) -> Rect {
	return msg(Rect, sel, "boundsForPage:", pg)
}

kit_selection_range_count :: proc(sel: ^PDFSelection, pg: ^PDFPage) -> uint {
	return msg(uint, sel, "numberOfTextRangesOnPage:", pg)
}

kit_selection_range :: proc(sel: ^PDFSelection, index: uint, pg: ^PDFPage) -> NS.Range {
	return msg(NS.Range, sel, "rangeAtIndex:onPage:", index, pg)
}

ns_array_count :: proc(arr: ^NS.Array) -> uint {
	return msg(uint, arr, "count")
}

ns_array_at :: proc(arr: ^NS.Array, index: uint) -> ^PDFSelection {
	return msg(^PDFSelection, arr, "objectAtIndex:", index)
}

ns_string_length :: pdf.ns_string_length
ns_string_copy_units :: pdf.ns_string_copy_units
