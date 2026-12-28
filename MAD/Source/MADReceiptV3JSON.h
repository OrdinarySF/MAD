//
//  MADReceiptV3JSON.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Strict JSON parsing and canonical serialization for receipt v3 metadata
//  (R1.0D2A).  These functions implement the revision-3 rules in
//  docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md §5.2 and
//  ADR-0003:
//
//    * UTF-8 without BOM; valid Unicode scalar values only (unpaired
//      surrogates, overlong encodings, encoded surrogates and invalid or
//      truncated sequences are rejected); no Unicode normalization.
//    * Duplicate object keys are rejected before any dictionary conversion,
//      including escaped spellings that decode to the same key.
//    * Object keys are serialized in ascending Unicode code-point order
//      (equivalently UTF-8 byte order), never locale or UTF-16 order; arrays
//      preserve order; no insignificant whitespace.
//    * Strings escape only `"`, `\`, U+0008/U+0009/U+000A/U+000C/U+000D and
//      other U+0000–U+001F controls as lowercase `\u00xx`; all other scalars
//      (including `/`, U+007F and non-ASCII) are emitted literally as UTF-8.
//    * Numbers are integral JSON tokens in [-(2^53-1), 2^53-1] in canonical
//      form (`0` or optional `-` followed by `[1-9][0-9]*`, no fraction,
//      exponent, leading zero or negative zero).  Booleans and null are valid
//      JSON lexical input but are not permitted in v3 metadata values.
//    * Parsing is iterative per value/record with a documented maximum nesting
//      depth (MADReceiptV3MaximumJSONNestingDepth) so hostile nesting cannot
//      exhaust the stack; input size is otherwise bounded only by memory and
//      all scans are linear.
//
//  The parser does not use NSJSONSerialization or any Foundation JSON
//  serialization behavior; results are identical on Apple Foundation and
//  GNUstep.
//

#ifndef MAD_MADReceiptV3JSON_h
#define MAD_MADReceiptV3JSON_h

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>

NS_ASSUME_NONNULL_BEGIN

/// Maximum nesting depth (arrays plus objects) accepted by the strict parser.
/// Receipt v3 schema depth is below 10; 256 is a defensive bound for the
/// generic canonicalization entry point and hostile inputs.  Exceeding it is a
/// `malformed_receipt` lexical error with reason `nesting_too_deep`.
FOUNDATION_EXPORT const NSUInteger MADReceiptV3MaximumJSONNestingDepth;

@interface MADReceiptV3JSON : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Strictly parses UTF-8 JSON `data`, applies the canonical value rules above
/// and returns the canonical UTF-8 JSON bytes with no trailing newline.
/// Returns nil and fills `error` (domain MADReceiptV3ErrorDomain, code
/// MADReceiptV3ErrorJSONLexical or MADReceiptV3ErrorCanonicalization, reason
/// token in `MADReceiptV3ReasonErrorKey`) on failure; `error` may be NULL.
/// A nil `data` raises NSInvalidArgumentException.
+ (nullable NSData *)canonicalJSONDataFromData:(NSData *)data
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Validates that `data` is exact canonical receipt-file bytes: canonical JSON
/// followed by exactly one LF (0x0A), with no BOM, CRLF, extra trailing LF,
/// trailing whitespace or non-canonical key order/escaping/number spelling.
/// Returns the specific reason token through `reason` when non-NULL (for
/// example `bom`, `invalid_utf8`, `missing_trailing_lf`, `extra_trailing_lf`,
/// `crlf_ending`, `non_canonical` or a strict parse reason).  A nil `data`
/// raises NSInvalidArgumentException.
+ (BOOL)isCanonicalReceiptFileData:(NSData *)data
							 reason:(NSString * _Nullable __autoreleasing * _Nullable)reason;

@end

NS_ASSUME_NONNULL_END

#endif
