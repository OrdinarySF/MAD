//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReceiptV3.m
//  MAD
//
//  Immutable receipt v3 model objects, error/state vocabulary, map marker,
//  expectations and pure identity helpers.  Parsing and validation live in
//  MADReceiptV3Validation.m; strict JSON lives in MADReceiptV3JSON.m.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReceiptV3.h"
#import "MADReceiptV3Internal.h"

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>

#include <limits.h>
#include <stdint.h>
#include <string.h>

NSString * const MADReceiptV3ErrorDomain = @"com.everydayapps.mad.receiptv3";
NSString * const MADReceiptV3FailureCategoryErrorKey = @"MADReceiptV3FailureCategory";
NSString * const MADReceiptV3ReasonErrorKey = @"MADReceiptV3Reason";
NSString * const MADReceiptV3FieldPathErrorKey = @"MADReceiptV3FieldPath";
NSString * const MADReceiptV3MetadataDomainSeparator = @"MAD-RECEIPT-METADATA-V3\n";
NSString * const MADReceiptV3MapMarkerSchemaName = @"mad-publication-map-marker-v1";

NSString * const MADReceiptV3MapMarkerSchemaField = @"schema";
NSString * const MADReceiptV3MapMarkerPublicationIdField = @"publicationId";
NSString * const MADReceiptV3MapMarkerEntryGenerationField = @"entryGeneration";
NSString * const MADReceiptV3MapMarkerQueryIdentifierField = @"queryIdentifier";
NSString * const MADReceiptV3MapMarkerReceiptVersionField = @"receiptVersion";

static void MADReceiptV3RaiseInvalidArgument(NSString *message) {
	[NSException raise:NSInvalidArgumentException format:@"%@", message];
}

static BOOL MADReceiptV3IsString(id value) {
	return value != nil && [value isKindOfClass:[NSString class]];
}

#pragma mark - Error and state vocabulary

NSError *MADReceiptV3MakeError(MADReceiptV3ErrorCode code,
							   MADReceiptV3FailureCategory category,
							   NSString *reason,
							   NSString *fieldPath,
							   NSString *message) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"The receipt metadata is invalid.";
	if (reason != nil) userInfo[MADReceiptV3ReasonErrorKey] = [reason copy];
	if (fieldPath != nil) userInfo[MADReceiptV3FieldPathErrorKey] = [fieldPath copy];
	NSString *categoryToken = MADReceiptV3FailureCategoryToken(category);
	if (categoryToken != nil) userInfo[MADReceiptV3FailureCategoryErrorKey] = categoryToken;
	return [NSError errorWithDomain:MADReceiptV3ErrorDomain code:code userInfo:userInfo];
}

NSString * _Nullable MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategory category) {
	switch (category) {
		case MADReceiptV3FailureCategoryNone: return nil;
		case MADReceiptV3FailureCategoryMalformedReceipt: return @"malformed_receipt";
		case MADReceiptV3FailureCategoryInconsistentMetadata: return @"inconsistent_metadata";
		case MADReceiptV3FailureCategoryIncompletePublication: return @"incomplete_publication";
		case MADReceiptV3FailureCategoryUnsupportedPublication: return @"unsupported_publication";
		case MADReceiptV3FailureCategoryContentDigestMismatch: return @"content_digest_mismatch";
		case MADReceiptV3FailureCategoryStructuralDamage: return @"structural_damage";
		case MADReceiptV3FailureCategoryContextIncompatible: return @"context_incompatible";
		case MADReceiptV3FailureCategoryDefinitionIncompatible: return @"definition_incompatible";
		case MADReceiptV3FailureCategoryUnverifiedHistorical: return @"unverified_historical";
		case MADReceiptV3FailureCategoryCancelled: return @"cancelled";
	}
	return nil;
}

NSString *MADReceiptV3VerificationStateToken(MADReceiptV3VerificationState state) {
	switch (state) {
		case MADReceiptV3VerificationStateDiscovered: return @"discovered";
		case MADReceiptV3VerificationStateMetadataValidated: return @"metadata_validated";
		case MADReceiptV3VerificationStateStructureValidated: return @"structure_validated";
		case MADReceiptV3VerificationStateContentUnchecked: return @"content_unchecked";
		case MADReceiptV3VerificationStateContentVerifying: return @"content_verifying";
		case MADReceiptV3VerificationStateContentVerified: return @"content_verified";
		case MADReceiptV3VerificationStateContentInvalid: return @"content_invalid";
		case MADReceiptV3VerificationStateUnverifiedHistorical: return @"unverified_historical";
		case MADReceiptV3VerificationStateUnsupported: return @"unsupported";
		case MADReceiptV3VerificationStateContextIncompatible: return @"context_incompatible";
		case MADReceiptV3VerificationStateCancelled: return @"cancelled";
		case MADReceiptV3VerificationStateMalformedReceipt: return @"malformed_receipt";
		case MADReceiptV3VerificationStateInconsistentMetadata: return @"inconsistent_metadata";
		case MADReceiptV3VerificationStateIncompletePublication: return @"incomplete_publication";
		case MADReceiptV3VerificationStateDefinitionIncompatible: return @"definition_incompatible";
		case MADReceiptV3VerificationStateVerificationEvidenceUnavailable: return @"verification_evidence_unavailable";
	}
	return @"verification_evidence_unavailable";
}

#pragma mark - Primitive identity helpers

BOOL MADReceiptV3IsLowercaseSHA256Hex(NSString *string) {
	if (!MADReceiptV3IsString(string)) return NO;
	if (string.length != 64) return NO;
	for (NSUInteger i = 0; i < 64; i++) {
		unichar c = [string characterAtIndex:i];
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
	}
	return YES;
}

BOOL MADReceiptV3IsCanonicalUUID(NSString *string) {
	if (!MADReceiptV3IsString(string)) return NO;
	if (string.length != 36) return NO;
	for (NSUInteger i = 0; i < 36; i++) {
		unichar c = [string characterAtIndex:i];
		if (i == 8 || i == 13 || i == 18 || i == 23) {
			if (c != '-') return NO;
			continue;
		}
		BOOL hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
		if (i == 14) {
			if (c != '4') return NO;
		} else if (i == 19) {
			if (!(c == '8' || c == '9' || c == 'a' || c == 'b')) return NO;
		} else if (!hex) {
			return NO;
		}
	}
	return YES;
}

BOOL MADReceiptV3IsCanonicalPositiveDecimal(NSString *string) {
	if (!MADReceiptV3IsString(string)) return NO;
	NSUInteger length = string.length;
	if (length == 0) return NO;
	unichar first = [string characterAtIndex:0];
	if (first < '1' || first > '9') return NO;
	for (NSUInteger i = 1; i < length; i++) {
		unichar c = [string characterAtIndex:i];
		if (c < '0' || c > '9') return NO;
	}
	return YES;
}

BOOL MADReceiptV3IsSafeFileName(NSString *string) {
	if (!MADReceiptV3IsString(string)) return NO;
	NSUInteger length = string.length;
	if (length == 0) return NO;
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = [string characterAtIndex:i];
		if (c == '/' || c == '\\') return NO;
	}
	return YES;
}

BOOL MADReceiptV3IsUTCTimestampSyntax(NSString *string) {
	if (!MADReceiptV3IsString(string)) return NO;
	if (string.length != 20) return NO;
	for (NSUInteger i = 0; i < 20; i++) {
		unichar c = [string characterAtIndex:i];
		if (i == 4 || i == 7 || i == 13 || i == 16) {
			if (c != (i == 4 || i == 7 ? '-' : ':')) return NO;
		} else if (i == 10) {
			if (c != 'T') return NO;
		} else if (i == 19) {
			if (c != 'Z') return NO;
		} else if (c < '0' || c > '9') {
			return NO;
		}
	}
	return YES;
}

static BOOL MADIsLeapYear(int64_t year) {
	return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
}

static unsigned MADDaysInMonth(int64_t year, unsigned month) {
	static const unsigned days[] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	if (month < 1 || month > 12) return 0;
	if (month == 2 && MADIsLeapYear(year)) return 29;
	return days[month - 1];
}

/// Days since 1970-01-01 in the proleptic Gregorian calendar (Howard Hinnant's
/// civil-days algorithm); independent of NSDate/timezone/locale behavior.
static int64_t MADDaysFromCivil(int64_t year, unsigned month, unsigned day) {
	int64_t y = year - (month <= 2 ? 1 : 0);
	int64_t era = (y >= 0 ? y : y - 399) / 400;
	unsigned yoe = (unsigned)(y - era * 400);
	unsigned adjustedMonth = month > 2 ? month - 3 : month + 9;
	unsigned doy = (153 * adjustedMonth + 2) / 5 + day - 1;
	unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	return era * 146097 + (int64_t)doe - 719468;
}

static unsigned MADParseTwoDigits(const unichar *characters, NSUInteger offset) {
	return (unsigned)((characters[offset] - '0') * 10 + (characters[offset + 1] - '0'));
}

BOOL MADReceiptV3ParseUTCTimestamp(NSString *string, int64_t *outEpochSeconds) {
	if (!MADReceiptV3IsUTCTimestampSyntax(string)) return NO;
	unichar characters[20];
	[string getCharacters:characters range:NSMakeRange(0, 20)];
	int64_t year = (int64_t)(characters[0] - '0') * 1000 + (int64_t)(characters[1] - '0') * 100 +
		(int64_t)(characters[2] - '0') * 10 + (int64_t)(characters[3] - '0');
	unsigned month = MADParseTwoDigits(characters, 5);
	unsigned day = MADParseTwoDigits(characters, 8);
	unsigned hour = MADParseTwoDigits(characters, 11);
	unsigned minute = MADParseTwoDigits(characters, 14);
	unsigned second = MADParseTwoDigits(characters, 17);
	if (year < 1 || year > 9999) return NO;
	if (month < 1 || month > 12) return NO;
	if (day < 1 || day > MADDaysInMonth(year, month)) return NO;
	if (hour > 23 || minute > 59 || second > 59) return NO;
	int64_t days = MADDaysFromCivil(year, month, day);
	if (outEpochSeconds != NULL) {
		*outEpochSeconds = days * 86400LL + (int64_t)hour * 3600LL + (int64_t)minute * 60LL + (int64_t)second;
	}
	return YES;
}

NSComparisonResult MADReceiptV3CompareCanonicalDecimalStrings(NSString *a, NSString *b) {
	NSUInteger aLength = a.length;
	NSUInteger bLength = b.length;
	if (aLength < bLength) return NSOrderedAscending;
	if (aLength > bLength) return NSOrderedDescending;
	for (NSUInteger i = 0; i < aLength; i++) {
		unichar ac = [a characterAtIndex:i];
		unichar bc = [b characterAtIndex:i];
		if (ac < bc) return NSOrderedAscending;
		if (ac > bc) return NSOrderedDescending;
	}
	return NSOrderedSame;
}

static NSDictionary<NSString *, NSString *> *MADReceiptV3TypeEncodingTable(void) {
	static NSDictionary<NSString *, NSString *> *table;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		table = @{
			@"MADDataTypeBit": @"boolean",
			@"MADDataTypeBlob": @"base64",
			@"MADDataTypeDate": @"string",
			@"MADDataTypeDateTime": @"string",
			@"MADDataTypeFloat": @"decimal-string",
			@"MADDataTypeGeometry": @"base64",
			@"MADDataTypeImage": @"base64",
			@"MADDataTypeInteger": @"number",
			@"MADDataTypeNumber": @"decimal-string",
			@"MADDataTypeSet": @"number",
			@"MADDataTypeString": @"string",
			@"MADDataTypeTime": @"string",
			@"MADDataTypeTimeStamp": @"string",
			@"MADDataTypeYear": @"number",
			@"MADDataTypeUnknown": @"string",
			@"MADDataTypeDecimal": @"decimal-string",
			@"MADDataTypeDouble": @"decimal-string",
			@"MADDataTypeEnum": @"number",
			@"MADDataTypeInt24": @"number",
			@"MADDataTypeLong": @"number",
			@"MADDataTypeLongLong": @"number",
			@"MADDataTypeVarChar": @"string",
			@"MADDataTypeShort": @"number",
			@"MADDataTypeNull": @"string",
		};
	});
	return table;
}

BOOL MADReceiptV3IsKnownDataTypeToken(NSString *token) {
	if (!MADReceiptV3IsString(token)) return NO;
	return MADReceiptV3TypeEncodingTable()[token] != nil;
}

NSString * _Nullable MADReceiptV3EncodingForDataTypeToken(NSString *token) {
	if (!MADReceiptV3IsString(token)) return nil;
	return MADReceiptV3TypeEncodingTable()[token];
}

NSArray<NSString *> *MADReceiptV3BaselineCapabilities(void) {
	static NSArray<NSString *> *capabilities;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		capabilities = @[
			@"content-integrity-sha-256",
			@"execution-context-binding-v1",
			@"execution-definition-digest-v1",
			@"publication-associations-v1",
			@"receipt-metadata-sha-256",
			@"row-storage-mad-sqlite-result-v1",
		];
	});
	return capabilities;
}

BOOL MADReceiptV3IsKnownCapabilityToken(NSString *token) {
	if (!MADReceiptV3IsString(token)) return NO;
	return [MADReceiptV3BaselineCapabilities() containsObject:token];
}

BOOL MADReceiptV3IsKnownDriverToken(NSString *token) {
	if (!MADReceiptV3IsString(token)) return NO;
	static NSSet<NSString *> *drivers;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		drivers = [NSSet setWithArray:@[@"sqlite3", @"mysql", @"postgres", @"sqlserver", @"unknown"]];
	});
	return [drivers containsObject:token];
}

BOOL MADReceiptV3IsKnownEncodingToken(NSString *token) {
	if (!MADReceiptV3IsString(token)) return NO;
	static NSSet<NSString *> *encodings;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		encodings = [NSSet setWithArray:@[@"number", @"decimal-string", @"boolean", @"base64", @"string"]];
	});
	return [encodings containsObject:token];
}

NSString *MADReceiptV3MetadataSHA256ForCanonicalPayloadData(NSData *canonicalPayloadData) {
	if (canonicalPayloadData == nil) {
		MADReceiptV3RaiseInvalidArgument(@"Canonical metadata payload data must not be nil.");
	}
	MADSHA256 *hash = [[MADSHA256 alloc] init];
	NSData *separator = [MADReceiptV3MetadataDomainSeparator dataUsingEncoding:NSUTF8StringEncoding];
	[hash updateWithData:separator];
	[hash updateWithData:canonicalPayloadData];
	return [MADSHA256 hexStringForDigest:[hash finalizeDigest]];
}

#pragma mark - Immutable model objects

@implementation MADReceiptV3Column
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3Integrity
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3ResultEntry
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3Execution
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3ParameterIdentity
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3ExecutionContext
- (instancetype)mad_init { return [super init]; }
@end

@implementation MADReceiptV3Receipt

- (instancetype)mad_init {
	return [super init];
}

- (NSData *)metadataChecksumInputData {
	NSMutableData *data = [NSMutableData data];
	NSData *separator = [MADReceiptV3MetadataDomainSeparator dataUsingEncoding:NSUTF8StringEncoding];
	if (separator != nil) [data appendData:separator];
	[data appendData:self.canonicalMetadataPayloadData];
	return [data copy];
}

- (NSString *)rowFile { return self.rootEntry.rowFile; }
- (NSString *)columnMapFile { return self.rootEntry.columnMapFile; }
- (uint64_t)rowCount { return self.rootEntry.rowCount; }
- (NSArray<MADReceiptV3Column *> *)columns { return self.rootEntry.columns; }
- (MADReceiptV3Integrity *)integrity { return self.rootEntry.integrity; }

@end

@implementation MADReceiptV3ValidationResult
- (instancetype)mad_init {
	MADReceiptV3ValidationResult *result = [super init];
	if (result == nil) return nil;
	result.warnings = @[];
	return result;
}
@end

@implementation MADReceiptV3Source

- (instancetype)initWithDriver:(NSString *)driver
				identityScheme:(NSString *)scheme
			 identityAlgorithm:(NSString *)algorithm
				  identityKeyId:(NSString *)keyId
				 identityDigest:(NSString *)digest {
	if (self = [super init]) {
		if (!MADReceiptV3IsKnownDriverToken(driver)) {
			MADReceiptV3RaiseInvalidArgument(@"A source driver token is not one of the supported classifications.");
			return nil;
		}
		if (!MADReceiptV3IsString(scheme) || ![scheme isEqualToString:@"MAD-SOURCE-IDENTITY-V1"]) {
			MADReceiptV3RaiseInvalidArgument(@"A source identity scheme is unsupported.");
			return nil;
		}
		if (!MADReceiptV3IsString(algorithm) || ![algorithm isEqualToString:@"hmac-sha256"]) {
			MADReceiptV3RaiseInvalidArgument(@"A source identity algorithm is unsupported.");
			return nil;
		}
		if (!MADReceiptV3IsLowercaseSHA256Hex(keyId) || !MADReceiptV3IsLowercaseSHA256Hex(digest)) {
			MADReceiptV3RaiseInvalidArgument(@"A source identity digest is malformed.");
			return nil;
		}
		_driver = [driver copy];
		_identityScheme = [scheme copy];
		_identityAlgorithm = [algorithm copy];
		_identityKeyId = [keyId copy];
		_identityDigest = [digest copy];
	}
	return self;
}

@end

@implementation MADReceiptV3Fingerprint

- (instancetype)initWithScheme:(NSString *)scheme
					 algorithm:(NSString *)algorithm
						 keyId:(NSString *)keyId
						digest:(NSString *)digest {
	if (self = [super init]) {
		if (!MADReceiptV3IsString(scheme) || ![scheme isEqualToString:@"MAD-PARAM-VALUES-V1"]) {
			MADReceiptV3RaiseInvalidArgument(@"A parameter fingerprint scheme is unsupported.");
			return nil;
		}
		if (!MADReceiptV3IsString(algorithm) || ![algorithm isEqualToString:@"hmac-sha256"]) {
			MADReceiptV3RaiseInvalidArgument(@"A parameter fingerprint algorithm is unsupported.");
			return nil;
		}
		if (!MADReceiptV3IsLowercaseSHA256Hex(keyId) || !MADReceiptV3IsLowercaseSHA256Hex(digest)) {
			MADReceiptV3RaiseInvalidArgument(@"A parameter fingerprint digest is malformed.");
			return nil;
		}
		_scheme = [scheme copy];
		_algorithm = [algorithm copy];
		_keyId = [keyId copy];
		_digest = [digest copy];
	}
	return self;
}

@end

#pragma mark - Map marker

@implementation MADReceiptV3MapMarker

- (instancetype)initWithSchema:(NSString *)schema
				 publicationId:(NSString *)publicationId
			   entryGeneration:(NSString *)entryGeneration
			   queryIdentifier:(NSString *)queryIdentifier
				receiptVersion:(NSInteger)receiptVersion {
	if (self = [super init]) {
		if (!MADReceiptV3IsString(schema) || !MADReceiptV3IsString(publicationId) ||
			!MADReceiptV3IsString(entryGeneration) || !MADReceiptV3IsString(queryIdentifier)) {
			MADReceiptV3RaiseInvalidArgument(@"Map marker fields must be strings.");
			return nil;
		}
		if (receiptVersion < 0) {
			MADReceiptV3RaiseInvalidArgument(@"A map marker receipt version cannot be negative.");
			return nil;
		}
		_schema = [schema copy];
		_publicationId = [publicationId copy];
		_entryGeneration = [entryGeneration copy];
		_queryIdentifier = [queryIdentifier copy];
		_receiptVersion = receiptVersion;
	}
	return self;
}

+ (nullable instancetype)markerWithDictionary:(NSDictionary<NSString *, id> *)dictionary
										error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (dictionary == nil) {
		MADReceiptV3RaiseInvalidArgument(@"A map marker dictionary must not be nil.");
	}
	if (![dictionary isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedMapMarker,
			MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_invalid_field_type", @"madPublication",
			@"The publication map marker is not a dictionary.");
		return nil;
	}
	NSArray<NSString *> *fields = @[
		MADReceiptV3MapMarkerSchemaField,
		MADReceiptV3MapMarkerPublicationIdField,
		MADReceiptV3MapMarkerEntryGenerationField,
		MADReceiptV3MapMarkerQueryIdentifierField,
		MADReceiptV3MapMarkerReceiptVersionField,
	];
	for (NSString *field in fields) {
		if (dictionary[field] == nil) {
			if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedMapMarker,
				MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_missing_field", field,
				@"A publication map marker field is missing.");
			return nil;
		}
	}
	if (dictionary.count != fields.count) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedMapMarker,
			MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_unexpected_field", @"madPublication",
			@"The publication map marker has an unexpected field.");
		return nil;
	}
	NSMutableArray<NSString *> *strings = [NSMutableArray array];
	for (NSString *field in fields) {
		if ([field isEqualToString:MADReceiptV3MapMarkerReceiptVersionField]) continue;
		id value = dictionary[field];
		if (!MADReceiptV3IsString(value)) {
			if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedMapMarker,
				MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_invalid_field_type", field,
				@"A publication map marker field has an invalid type.");
			return nil;
		}
		[strings addObject:value];
	}
	id versionValue = dictionary[MADReceiptV3MapMarkerReceiptVersionField];
	NSUInteger version = 0;
	if (!MADNumberGetStrictUnsignedInteger(versionValue, &version) || version > (NSUInteger)NSIntegerMax) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedMapMarker,
			MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_invalid_field_type",
			MADReceiptV3MapMarkerReceiptVersionField,
			@"The publication map marker version has an invalid type.");
		return nil;
	}
	return [[MADReceiptV3MapMarker alloc] initWithSchema:strings[0]
											publicationId:strings[1]
										  entryGeneration:strings[2]
										  queryIdentifier:strings[3]
										   receiptVersion:(NSInteger)version];
}

- (BOOL)isEqual:(id)object {
	if (self == object) return YES;
	if (![object isKindOfClass:[MADReceiptV3MapMarker class]]) return NO;
	MADReceiptV3MapMarker *other = (MADReceiptV3MapMarker *)object;
	return self.receiptVersion == other.receiptVersion &&
		[self.schema isEqualToString:other.schema] &&
		[self.publicationId isEqualToString:other.publicationId] &&
		[self.entryGeneration isEqualToString:other.entryGeneration] &&
		[self.queryIdentifier isEqualToString:other.queryIdentifier];
}

- (NSUInteger)hash {
	return self.schema.hash ^ self.publicationId.hash ^ self.entryGeneration.hash ^
		self.queryIdentifier.hash ^ (NSUInteger)self.receiptVersion;
}

@end

@implementation MADReceiptV3MapObservation

- (instancetype)initWithMarkerState:(MADReceiptV3MapMarkerState)state
							 marker:(MADReceiptV3MapMarker *)marker
			observedColumnMapSha256:(NSString *)sha256
			 observedColumnMapBytes:(NSNumber *)bytes {
	if (self = [super init]) {
		if (state != MADReceiptV3MapMarkerStateAbsent &&
			state != MADReceiptV3MapMarkerStatePresent &&
			state != MADReceiptV3MapMarkerStateMalformed) {
			MADReceiptV3RaiseInvalidArgument(@"An unknown map marker observation state was supplied.");
			return nil;
		}
		if (state == MADReceiptV3MapMarkerStatePresent) {
			if (![marker isKindOfClass:[MADReceiptV3MapMarker class]]) {
				MADReceiptV3RaiseInvalidArgument(@"A present map marker observation requires a marker.");
				return nil;
			}
		} else if (marker != nil) {
			MADReceiptV3RaiseInvalidArgument(@"A missing or malformed marker observation cannot carry a marker.");
			return nil;
		}
		if (sha256 != nil && !MADReceiptV3IsLowercaseSHA256Hex(sha256)) {
			MADReceiptV3RaiseInvalidArgument(@"An observed column map digest is malformed.");
			return nil;
		}
		if (bytes != nil) {
			NSUInteger value = 0;
			if (!MADNumberGetStrictUnsignedInteger(bytes, &value)) {
				MADReceiptV3RaiseInvalidArgument(@"An observed column map byte length is not a strict unsigned integer.");
				return nil;
			}
		}
		_markerState = state;
		_marker = marker;
		_observedColumnMapSha256 = [sha256 copy];
		_observedColumnMapBytes = [bytes copy];
	}
	return self;
}

+ (instancetype)observationWithNoMarker {
	return [[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateAbsent
															marker:nil
										   observedColumnMapSha256:nil
											observedColumnMapBytes:nil];
}

+ (instancetype)observationWithMarker:(MADReceiptV3MapMarker *)marker {
	return [[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStatePresent
															marker:marker
										   observedColumnMapSha256:nil
											observedColumnMapBytes:nil];
}

+ (instancetype)observationWithMalformedMarker {
	return [[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateMalformed
															marker:nil
										   observedColumnMapSha256:nil
											observedColumnMapBytes:nil];
}

@end

static BOOL MADReceiptV3IsOptionalSHA256(id value) {
	return value == nil || MADReceiptV3IsLowercaseSHA256Hex(value);
}

@implementation MADReceiptV3Expectations

- (instancetype)initWithExecutionDefinitionDigest:(NSString *)executionDefinitionDigest
							executionContextKeyId:(NSString *)executionContextKeyId
						executionContextBinding:(NSString *)executionContextBinding
								 expectedSources:(NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(NSNumber *)parameterDeclared
					 parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
						parameterValueFingerprint:(MADReceiptV3Fingerprint *)parameterValueFingerprint
								 mapObservations:(NSDictionary<NSString *, MADReceiptV3MapObservation *> *)mapObservations
					   auxiliaryStableMapMarker:(MADReceiptV3MapMarker *)auxiliaryStableMapMarker
					  currentDocumentRevision:(NSString *)currentDocumentRevisionSha256 {
	if (self = [super init]) {
		if (!MADReceiptV3IsOptionalSHA256(executionDefinitionDigest) ||
			!MADReceiptV3IsOptionalSHA256(executionContextKeyId) ||
			!MADReceiptV3IsOptionalSHA256(executionContextBinding) ||
			!MADReceiptV3IsOptionalSHA256(parameterDeclarationDigest) ||
			!MADReceiptV3IsOptionalSHA256(currentDocumentRevisionSha256)) {
			MADReceiptV3RaiseInvalidArgument(@"An expectation digest value is malformed.");
			return nil;
		}
		if (expectedSources != nil) {
			if (![expectedSources isKindOfClass:[NSArray class]]) {
				MADReceiptV3RaiseInvalidArgument(@"Expected sources must be an array.");
				return nil;
			}
			NSMutableArray<MADReceiptV3Source *> *copied = [NSMutableArray arrayWithCapacity:expectedSources.count];
			for (id source in expectedSources) {
				if (![source isKindOfClass:[MADReceiptV3Source class]]) {
					MADReceiptV3RaiseInvalidArgument(@"An expected source is not a source descriptor.");
					return nil;
				}
				[copied addObject:source];
			}
			_expectedSources = [copied copy];
		}
		if (requiredNodeIdentifiers != nil) {
			if (![requiredNodeIdentifiers isKindOfClass:[NSArray class]]) {
				MADReceiptV3RaiseInvalidArgument(@"Required node identifiers must be an array.");
				return nil;
			}
			NSMutableArray<NSString *> *copied = [NSMutableArray arrayWithCapacity:requiredNodeIdentifiers.count];
			NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:requiredNodeIdentifiers.count];
			for (id identifier in requiredNodeIdentifiers) {
				if (!MADReceiptV3IsString(identifier) || !MADReceiptV3IsCanonicalPositiveDecimal(identifier)) {
					MADReceiptV3RaiseInvalidArgument(@"A required node identifier is not a canonical positive decimal.");
					return nil;
				}
				if ([seen containsObject:identifier]) {
					MADReceiptV3RaiseInvalidArgument(@"A required node identifier is duplicated.");
					return nil;
				}
				NSString *copiedIdentifier = [identifier copy];
				[seen addObject:copiedIdentifier];
				[copied addObject:copiedIdentifier];
			}
			_requiredNodeIdentifiers = [copied copy];
		}
		if (parameterDeclared != nil) {
			if (![parameterDeclared isKindOfClass:[NSNumber class]] || !MADNumberIsBoolean(parameterDeclared)) {
				MADReceiptV3RaiseInvalidArgument(@"The parameter declaration expectation must be a boolean.");
				return nil;
			}
			_parameterDeclared = [parameterDeclared copy];
		}
		if (parameterValueFingerprint != nil) {
			if (![parameterValueFingerprint isKindOfClass:[MADReceiptV3Fingerprint class]]) {
				MADReceiptV3RaiseInvalidArgument(@"An expected parameter fingerprint is malformed.");
				return nil;
			}
			_parameterValueFingerprint = parameterValueFingerprint;
		}
		if (mapObservations != nil) {
			if (![mapObservations isKindOfClass:[NSDictionary class]]) {
				MADReceiptV3RaiseInvalidArgument(@"Map observations must be a dictionary.");
				return nil;
			}
			NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *copied =
				[NSMutableDictionary dictionaryWithCapacity:mapObservations.count];
			for (id key in mapObservations) {
				if (!MADReceiptV3IsString(key) || !MADReceiptV3IsCanonicalUUID(key)) {
					MADReceiptV3RaiseInvalidArgument(@"A map observation key is not a canonical generation UUID.");
					return nil;
				}
				id observation = mapObservations[key];
				if (![observation isKindOfClass:[MADReceiptV3MapObservation class]]) {
					MADReceiptV3RaiseInvalidArgument(@"A map observation value is malformed.");
					return nil;
				}
				copied[[key copy]] = observation;
			}
			_mapObservations = [copied copy];
		}
		if (auxiliaryStableMapMarker != nil) {
			if (![auxiliaryStableMapMarker isKindOfClass:[MADReceiptV3MapMarker class]]) {
				MADReceiptV3RaiseInvalidArgument(@"An auxiliary stable-map marker observation is malformed.");
				return nil;
			}
			_auxiliaryStableMapMarker = auxiliaryStableMapMarker;
		}
		_executionDefinitionDigest = [executionDefinitionDigest copy];
		_executionContextKeyId = [executionContextKeyId copy];
		_executionContextBinding = [executionContextBinding copy];
		_parameterDeclarationDigest = [parameterDeclarationDigest copy];
		_currentDocumentRevisionSha256 = [currentDocumentRevisionSha256 copy];
	}
	return self;
}

@end
