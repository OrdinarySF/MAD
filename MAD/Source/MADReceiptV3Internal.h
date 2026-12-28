//
//  MADReceiptV3Internal.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Framework-private declarations shared by the receipt v3 JSON and
//  validation implementation files.  Not a public header.
//

#ifndef MAD_MADReceiptV3Internal_h
#define MAD_MADReceiptV3Internal_h

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADReceiptV3JSON.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Errors

/// Builds a receipt v3 domain error.  `category` may be None (evidence
/// unavailable); `fieldPath` may be nil.  Messages never include receipt values.
FOUNDATION_EXPORT NSError *MADReceiptV3MakeError(MADReceiptV3ErrorCode code,
												 MADReceiptV3FailureCategory category,
												 NSString *reason,
												 NSString * _Nullable fieldPath,
												 NSString *message);

#pragma mark - Strict JSON value model

/// A JSON number token exactly as parsed.  Canonical integer validation happens
/// in `-canonicalIntegerStringWithError:` and `-getCanonicalIntegerValue:error:`.
@interface MADReceiptV3JSONNumber : NSObject
@property (nonatomic, readonly, copy) NSString *token;
- (instancetype)initWithToken:(NSString *)token;
/// Validates canonical integer form (`0` or `-`?[1-9][0-9]*) in the
/// JSON-safe range [-(2^53-1), 2^53-1]; returns the token or nil with `error`.
- (nullable NSString *)canonicalIntegerStringWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
/// Returns the canonical integer value, or NO with `error`.
- (BOOL)getCanonicalIntegerValue:(int64_t *)outValue
						   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

/// Boolean lexical value.  Valid JSON lexical input; rejected by canonical v3
/// metadata rules with reason `unsupported_value_type`.
@interface MADReceiptV3JSONBoolean : NSObject
@property (nonatomic, readonly) BOOL boolValue;
+ (instancetype)trueValue;
+ (instancetype)falseValue;
@end

/// Null lexical value; rejected by canonical v3 metadata rules.
@interface MADReceiptV3JSONNull : NSObject
+ (instancetype)nullValue;
@end

/// Exact UTF-16 code-unit indexed string map/set used where Foundation string
/// equality can normalize canonically equivalent spellings (notably GNUstep
/// Windows).  Keys are compared by length and code units with no normalization.
@interface MADReceiptV3ExactStringIndex : NSObject
@property (nonatomic, readonly) NSUInteger count;
- (NSUInteger)indexOfKey:(NSString *)key;
- (void)insertKey:(NSString *)key value:(NSUInteger)value;
@end

/// Parsed JSON object preserving distinct Unicode keys exactly.  Foundation
/// string/dictionary equality on some GNUstep builds treats canonically
/// equivalent spellings as equal; receipt v3 forbids Unicode normalization, so
/// parser objects keep ordered key/value pairs and index them by exact UTF-16
/// code units (`MADReceiptV3ExactStringIndex`).
@interface MADReceiptV3JSONObject : NSObject
@property (nonatomic, readonly) NSUInteger count;
@property (nonatomic, readonly, copy) NSArray<NSString *> *allKeys;
- (BOOL)containsKey:(NSString *)key;
- (nullable id)objectForKey:(NSString *)key;
- (nullable id)objectForKeyedSubscript:(NSString *)key;
- (void)addObject:(id)object forKey:(NSString *)key;
@end

/// Strict parser.  Returns an immutable value tree containing NSString,
/// NSArray, MADReceiptV3JSONObject, MADReceiptV3JSONNumber,
/// MADReceiptV3JSONBoolean and MADReceiptV3JSONNull, or nil with `error`.
/// Does not validate canonical integer/bool/null rules; see
/// `MADReceiptV3ValidateCanonicalValueTree`.
FOUNDATION_EXPORT id _Nullable MADReceiptV3ParseJSONData(NSData *data,
														 NSError * _Nullable __autoreleasing * _Nullable error);

/// Validates the tree-wide canonical value rules (canonical 53-bit integers
/// only, no booleans or nulls).  Strings/objects are immutable parser output.
FOUNDATION_EXPORT BOOL MADReceiptV3ValidateCanonicalValueTree(id value,
															  NSError * _Nullable __autoreleasing * _Nullable error);

/// Serializes a canonical-valid value tree as canonical UTF-8 JSON.  When
/// `omittedTopLevelKey` is non-nil and `value` is the top-level object, that
/// top-level field is omitted.  No trailing newline is emitted.  Validates
/// canonical number rules and string scalar values again defensively.
FOUNDATION_EXPORT NSData * _Nullable MADReceiptV3CanonicalJSONDataForValue(id value,
																		 NSString * _Nullable omittedTopLevelKey,
																		 NSError * _Nullable __autoreleasing * _Nullable error);

#pragma mark - Primitive identity and data-type helpers

FOUNDATION_EXPORT BOOL MADReceiptV3IsLowercaseSHA256Hex(NSString *string);
FOUNDATION_EXPORT BOOL MADReceiptV3IsCanonicalUUID(NSString *string);
/// Canonical positive decimal: `[1-9][0-9]*`.
FOUNDATION_EXPORT BOOL MADReceiptV3IsCanonicalPositiveDecimal(NSString *string);
FOUNDATION_EXPORT BOOL MADReceiptV3IsSafeFileName(NSString *string);
/// Strict `YYYY-MM-DDTHH:MM:SSZ` shape (ASCII digits/separators only).
FOUNDATION_EXPORT BOOL MADReceiptV3IsUTCTimestampSyntax(NSString *string);
/// Parses a strict UTC timestamp and validates calendar/time fields (year
/// 0001–9999, Gregorian leap years, 00–23/00–59/00–59).  Returns YES and fills
/// epoch seconds when valid.
FOUNDATION_EXPORT BOOL MADReceiptV3ParseUTCTimestamp(NSString *string,
													 int64_t * _Nullable outEpochSeconds);
/// Unicode code-point order (equivalently UTF-8 byte order for valid scalars).
FOUNDATION_EXPORT NSComparisonResult MADReceiptV3CompareCodePoints(NSString *a, NSString *b);
/// Numeric order of canonical positive decimal strings (arbitrary length).
FOUNDATION_EXPORT NSComparisonResult MADReceiptV3CompareCanonicalDecimalStrings(NSString *a, NSString *b);

/// Deterministic encoding token for a known MADDataType token, or nil for an
/// unknown/unsupported token.
FOUNDATION_EXPORT NSString * _Nullable MADReceiptV3EncodingForDataTypeToken(NSString *token);
FOUNDATION_EXPORT BOOL MADReceiptV3IsKnownDataTypeToken(NSString *token);
/// The six baseline capability tokens from the approved contract.
FOUNDATION_EXPORT NSArray<NSString *> *MADReceiptV3BaselineCapabilities(void);
FOUNDATION_EXPORT BOOL MADReceiptV3IsKnownCapabilityToken(NSString *token);
FOUNDATION_EXPORT BOOL MADReceiptV3IsKnownDriverToken(NSString *token);
FOUNDATION_EXPORT BOOL MADReceiptV3IsKnownEncodingToken(NSString *token);

/// Map-marker table field names.
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerSchemaField;
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerPublicationIdField;
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerEntryGenerationField;
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerQueryIdentifierField;
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerReceiptVersionField;

#pragma mark - Internal construction

/// Internal mutable construction surface for immutable public models.  Only
/// the validator creates these objects; public headers expose only readonly
/// properties and no initializer.
@interface MADReceiptV3Column ()
@property (nonatomic, readwrite, copy) NSString *key;
@property (nonatomic, readwrite, copy) NSString *type;
@property (nonatomic, readwrite, copy) NSString *encoding;
@property (nonatomic, readwrite) BOOL hasScale;
@property (nonatomic, readwrite) NSInteger scale;
- (instancetype)mad_init;
@end

@interface MADReceiptV3Integrity ()
@property (nonatomic, readwrite, copy) NSString *rowFileSha256;
@property (nonatomic, readwrite) uint64_t rowFileBytes;
@property (nonatomic, readwrite, copy) NSString *columnMapSha256;
@property (nonatomic, readwrite) uint64_t columnMapBytes;
- (instancetype)mad_init;
@end

@interface MADReceiptV3ResultEntry ()
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *rowFile;
@property (nonatomic, readwrite, copy) NSString *columnMapFile;
@property (nonatomic, readwrite) uint64_t rowCount;
@property (nonatomic, readwrite, copy) NSArray<MADReceiptV3Column *> *columns;
@property (nonatomic, readwrite) MADReceiptV3Integrity *integrity;
- (instancetype)mad_init;
@end

@interface MADReceiptV3Execution ()
@property (nonatomic, readwrite, copy) NSString *identifier;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite) int64_t executedAtEpochSeconds;
- (instancetype)mad_init;
@end

@interface MADReceiptV3ParameterIdentity ()
@property (nonatomic, readwrite, copy) NSString *declarationDigest;
@property (nonatomic, readwrite) MADReceiptV3Fingerprint *valueFingerprint;
- (instancetype)mad_init;
@end

@interface MADReceiptV3ExecutionContext ()
@property (nonatomic, readwrite, copy) NSString *scheme;
@property (nonatomic, readwrite, copy) NSString *scope;
@property (nonatomic, readwrite, copy) NSString *keyId;
@property (nonatomic, readwrite, copy) NSString *binding;
- (instancetype)mad_init;
@end

@interface MADReceiptV3Receipt ()
@property (nonatomic, readwrite) NSInteger version;
@property (nonatomic, readwrite, copy) NSString *publicationState;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite) int64_t publishedAtEpochSeconds;
@property (nonatomic, readwrite) MADReceiptV3Execution *execution;
@property (nonatomic, readwrite, copy) NSString *documentRevisionSha256;
@property (nonatomic, readwrite, copy) NSString *executionDefinitionScheme;
@property (nonatomic, readwrite, copy) NSString *executionDefinitionDigest;
@property (nonatomic, readwrite, nullable) MADReceiptV3ParameterIdentity *parameter;
@property (nonatomic, readwrite) MADReceiptV3ExecutionContext *executionContext;
@property (nonatomic, readwrite, copy) NSString *rowStorageFormat;
@property (nonatomic, readwrite) NSInteger rowStorageVersion;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *requiredCapabilities;
@property (nonatomic, readwrite, copy) NSString *integrityAlgorithm;
@property (nonatomic, readwrite, copy) NSString *metadataSha256;
@property (nonatomic, readwrite, copy) NSArray<MADReceiptV3Source *> *sources;
@property (nonatomic, readwrite) MADReceiptV3ResultEntry *rootEntry;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, MADReceiptV3ResultEntry *> *nodeEntries;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *nodeQueryIdentifiers;
@property (nonatomic, readwrite, copy) NSData *canonicalMetadataPayloadData;
@property (nonatomic, readwrite, copy) NSData *canonicalReceiptFileData;
- (instancetype)mad_init;
@end

@interface MADReceiptV3ValidationResult ()
@property (nonatomic, readwrite, nullable) MADReceiptV3Receipt *receipt;
@property (nonatomic, readwrite) MADReceiptV3FailureCategory failureCategory;
@property (nonatomic, readwrite, copy, nullable) NSString *failureCategoryToken;
@property (nonatomic, readwrite, copy, nullable) NSString *reasonToken;
@property (nonatomic, readwrite) MADReceiptV3VerificationState verificationState;
@property (nonatomic, readwrite, copy) NSString *verificationStateToken;
@property (nonatomic, readwrite) BOOL metadataValidated;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readwrite) MADReceiptV3CheckedFacts checkedFacts;
- (instancetype)mad_init;
@end

NS_ASSUME_NONNULL_END

#endif
