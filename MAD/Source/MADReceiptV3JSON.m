//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReceiptV3JSON.m
//  MAD
//
//  See MADReceiptV3JSON.h.  Strict byte-level JSON parser and canonical
//  serializer for receipt v3 metadata; no NSJSONSerialization is used.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReceiptV3JSON.h"
#import "MADReceiptV3Internal.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSObject.h>
#import <Foundation/NSString.h>

#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

const NSUInteger MADReceiptV3MaximumJSONNestingDepth = 256;

static const uint64_t MADJSONMaximumSafeInteger = 9007199254740991ULL; // 2^53 - 1
static const char * const MADJSONMaximumSafeIntegerDigits = "9007199254740991";

#pragma mark - Value wrappers

@interface MADReceiptV3JSONNumber ()
@property (nonatomic, readwrite, copy) NSString *token;
@end

@implementation MADReceiptV3JSONNumber

- (instancetype)initWithToken:(NSString *)token {
	self = [super init];
	if (self == nil) return nil;
	_token = [token copy];
	return self;
}

- (nullable NSString *)canonicalIntegerStringWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSString *token = self.token;
	const char *utf8 = token.UTF8String;
	if (utf8 == NULL || utf8[0] == '\0') {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
			@"A numeric value is not in canonical integer form.");
		return nil;
	}
	size_t length = strlen(utf8);
	size_t index = 0;
	BOOL negative = NO;
	if (utf8[0] == '+') {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
			@"A numeric value has a plus sign.");
		return nil;
	}
	if (utf8[0] == '-') {
		negative = YES;
		index = 1;
	}
	if (index >= length) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
			@"A numeric value is not in canonical integer form.");
		return nil;
	}
	const char *digits = utf8 + index;
	size_t digitCount = length - index;
	for (size_t i = 0; i < digitCount; i++) {
		if (digits[i] < '0' || digits[i] > '9') {
			if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
				MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
				@"A numeric value is not an integral JSON token.");
			return nil;
		}
	}
	if (digits[0] == '0' && digitCount != 1) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
			@"A numeric value has a leading zero.");
		return nil;
	}
	if (negative && digitCount == 1 && digits[0] == '0') {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_not_canonical", nil,
			@"Negative zero is not a canonical integer.");
		return nil;
	}
	if (digitCount > 16 ||
		(digitCount == 16 && strcmp(digits, MADJSONMaximumSafeIntegerDigits) > 0)) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_out_of_range", nil,
			@"An integer value is outside the JSON-safe range.");
		return nil;
	}
	return token;
}

- (BOOL)getCanonicalIntegerValue:(int64_t *)outValue error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSString *canonical = [self canonicalIntegerStringWithError:error];
	if (canonical == nil) return NO;
	const char *utf8 = canonical.UTF8String;
	BOOL negative = utf8[0] == '-';
	const char *digits = utf8 + (negative ? 1 : 0);
	uint64_t value = 0;
	for (const char *cursor = digits; *cursor != '\0'; cursor++) {
		value = value * 10ULL + (uint64_t)(*cursor - '0');
	}
	if (value > MADJSONMaximumSafeInteger) {
		if (error) *error = MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
			MADReceiptV3FailureCategoryMalformedReceipt, @"number_out_of_range", nil,
			@"An integer value is outside the JSON-safe range.");
		return NO;
	}
	if (outValue != NULL) {
		int64_t signedValue = (int64_t)value;
		*outValue = negative ? -signedValue : signedValue;
	}
	return YES;
}

@end

@interface MADReceiptV3JSONBoolean ()
@property (nonatomic, readwrite) BOOL boolValue;
@end

@implementation MADReceiptV3JSONBoolean
+ (instancetype)trueValue {
	static MADReceiptV3JSONBoolean *value;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		value = [[MADReceiptV3JSONBoolean alloc] init];
		value.boolValue = YES;
	});
	return value;
}
+ (instancetype)falseValue {
	static MADReceiptV3JSONBoolean *value;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		value = [[MADReceiptV3JSONBoolean alloc] init];
		value.boolValue = NO;
	});
	return value;
}
@end

@implementation MADReceiptV3JSONNull
+ (instancetype)nullValue {
	static MADReceiptV3JSONNull *value;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		value = [[MADReceiptV3JSONNull alloc] init];
	});
	return value;
}
@end

#pragma mark - Exact-key JSON object

static uint64_t MADJSONMix64(uint64_t value) {
	value ^= value >> 30;
	value *= 0xbf58476d1ce4e5b9ULL;
	value ^= value >> 27;
	value *= 0x94d049bb133111ebULL;
	value ^= value >> 31;
	return value;
}

static uint64_t MADJSONExactStringHash(NSString *string) {
	uint64_t hash = 14695981039346656037ULL;
	NSUInteger length = string.length;
	unichar buffer[64];
	NSUInteger offset = 0;
	while (offset < length) {
		NSUInteger chunk = length - offset;
		if (chunk > 64) chunk = 64;
		[string getCharacters:buffer range:NSMakeRange(offset, chunk)];
		for (NSUInteger i = 0; i < chunk; i++) {
			uint16_t unit = (uint16_t)buffer[i];
			hash ^= (uint64_t)(unit & 0xFF);
			hash *= 1099511628211ULL;
			hash ^= (uint64_t)(unit >> 8);
			hash *= 1099511628211ULL;
		}
		offset += chunk;
	}
	return MADJSONMix64(hash ^ (uint64_t)length);
}

static BOOL MADJSONExactStringsEqual(NSString *a, NSString *b) {
	NSUInteger length = a.length;
	if (length != b.length) return NO;
	if (a == b || length == 0) return YES;
	unichar aBuffer[64], bBuffer[64];
	NSUInteger offset = 0;
	while (offset < length) {
		NSUInteger chunk = length - offset;
		if (chunk > 64) chunk = 64;
		[a getCharacters:aBuffer range:NSMakeRange(offset, chunk)];
		[b getCharacters:bBuffer range:NSMakeRange(offset, chunk)];
		if (memcmp(aBuffer, bBuffer, chunk * sizeof(unichar)) != 0) return NO;
		offset += chunk;
	}
	return YES;
}

@implementation MADReceiptV3ExactStringIndex {
	NSMutableArray<NSString *> *_keys;
	NSMutableArray<NSNumber *> *_values;
	NSUInteger *_slots;
	NSUInteger _capacity;
}

- (instancetype)init {
	self = [super init];
	if (self == nil) return nil;
	_keys = [NSMutableArray array];
	_values = [NSMutableArray array];
	_slots = NULL;
	_capacity = 0;
	return self;
}

- (void)dealloc {
	free(_slots);
}

- (NSUInteger)count {
	return _keys.count;
}

- (void)rebuildForCapacity:(NSUInteger)capacity {
	NSUInteger *slots = (NSUInteger *)calloc(capacity, sizeof(NSUInteger));
	if (slots == NULL) {
		[NSException raise:NSMallocException format:@"Receipt v3 exact-key index allocation failed."];
		return;
	}
	NSUInteger mask = capacity - 1;
	for (NSUInteger position = 0; position < _keys.count; position++) {
		uint64_t hash = MADJSONExactStringHash(_keys[position]);
		NSUInteger slot = (NSUInteger)hash & mask;
		while (slots[slot] != 0) slot = (slot + 1) & mask;
		slots[slot] = position + 1;
	}
	free(_slots);
	_slots = slots;
	_capacity = capacity;
}

- (NSUInteger)indexOfKey:(NSString *)key {
	if (key == nil || _keys.count == 0) return NSNotFound;
	uint64_t hash = MADJSONExactStringHash(key);
	NSUInteger mask = _capacity - 1;
	NSUInteger slot = (NSUInteger)hash & mask;
	while (_slots[slot] != 0) {
		NSUInteger position = _slots[slot] - 1;
		if (MADJSONExactStringsEqual(_keys[position], key)) {
			return _values[position].unsignedIntegerValue;
		}
		slot = (slot + 1) & mask;
	}
	return NSNotFound;
}

- (void)insertKey:(NSString *)key value:(NSUInteger)value {
	NSParameterAssert(key != nil);
	NSUInteger existing = [self indexOfKey:key];
	NSParameterAssert(existing == NSNotFound);
	if (existing != NSNotFound) return;
	if (_capacity == 0 || (_keys.count + 1) * 4 > _capacity * 3) {
		NSUInteger newCapacity = _capacity == 0 ? 16 : _capacity * 2;
		[self rebuildForCapacity:newCapacity];
	}
	uint64_t hash = MADJSONExactStringHash(key);
	NSUInteger mask = _capacity - 1;
	NSUInteger slot = (NSUInteger)hash & mask;
	while (_slots[slot] != 0) slot = (slot + 1) & mask;
	NSUInteger position = _keys.count;
	[_keys addObject:[key copy]];
	[_values addObject:@(value)];
	_slots[slot] = position + 1;
}

@end

@implementation MADReceiptV3JSONObject {
	NSMutableArray<NSString *> *_keys;
	NSMutableArray *_values;
	MADReceiptV3ExactStringIndex *_index;
}

- (instancetype)init {
	self = [super init];
	if (self == nil) return nil;
	_keys = [NSMutableArray array];
	_values = [NSMutableArray array];
	_index = [[MADReceiptV3ExactStringIndex alloc] init];
	return self;
}

- (NSUInteger)count {
	return _keys.count;
}

- (NSArray<NSString *> *)allKeys {
	return [_keys copy];
}

- (BOOL)containsKey:(NSString *)key {
	return [_index indexOfKey:key] != NSNotFound;
}

- (nullable id)objectForKey:(NSString *)key {
	if (key == nil) return nil;
	NSUInteger position = [_index indexOfKey:key];
	if (position == NSNotFound || position >= _values.count) return nil;
	return _values[position];
}

- (nullable id)objectForKeyedSubscript:(NSString *)key {
	return [self objectForKey:key];
}

- (void)addObject:(id)object forKey:(NSString *)key {
	NSParameterAssert(object != nil);
	NSParameterAssert(key != nil);
	NSUInteger existing = [_index indexOfKey:key];
	NSParameterAssert(existing == NSNotFound);
	if (existing != NSNotFound) return;
	NSUInteger position = _keys.count;
	[_keys addObject:[key copy]];
	[_values addObject:object];
	[_index insertKey:key value:position];
}

@end

#pragma mark - Errors and UTF-8 validation

static NSError *MADJSONLexicalError(NSString *reason, NSUInteger offset, NSString *message) {
	NSString *text = [NSString stringWithFormat: @"%@ at byte %lu.", message, (unsigned long)offset];
	return MADReceiptV3MakeError(MADReceiptV3ErrorJSONLexical,
		MADReceiptV3FailureCategoryMalformedReceipt, reason, nil, text);
}

/// Validates strict UTF-8 (no overlongs, encoded surrogates, values above
/// U+10FFFF or truncated sequences).  Returns YES or NO with the first invalid
/// byte offset.
static BOOL MADValidateUTF8Bytes(const uint8_t *bytes, NSUInteger length, NSUInteger *outInvalidOffset) {
	NSUInteger i = 0;
	while (i < length) {
		uint8_t b0 = bytes[i];
		if (b0 <= 0x7F) {
			i += 1;
			continue;
		}
		NSUInteger needed = 0;
		uint8_t b1Min = 0x80, b1Max = 0xBF;
		if (b0 >= 0xC2 && b0 <= 0xDF) {
			needed = 1;
		} else if (b0 == 0xE0) {
			needed = 2;
			b1Min = 0xA0; b1Max = 0xBF;
		} else if (b0 >= 0xE1 && b0 <= 0xEC) {
			needed = 2;
		} else if (b0 == 0xED) {
			needed = 2;
			b1Min = 0x80; b1Max = 0x9F;
		} else if (b0 >= 0xEE && b0 <= 0xEF) {
			needed = 2;
		} else if (b0 == 0xF0) {
			needed = 3;
			b1Min = 0x90; b1Max = 0xBF;
		} else if (b0 >= 0xF1 && b0 <= 0xF3) {
			needed = 3;
		} else if (b0 == 0xF4) {
			needed = 3;
			b1Min = 0x80; b1Max = 0x8F;
		} else {
			if (outInvalidOffset != NULL) *outInvalidOffset = i;
			return NO;
		}
		if (needed >= length - i) {
			// Need `needed` continuation bytes after b0.
			if (outInvalidOffset != NULL) *outInvalidOffset = i;
			return NO;
		}
		uint8_t b1 = bytes[i + 1];
		if (b1 < b1Min || b1 > b1Max) {
			if (outInvalidOffset != NULL) *outInvalidOffset = i;
			return NO;
		}
		for (NSUInteger k = 2; k <= needed; k++) {
			uint8_t bk = bytes[i + k];
			if (bk < 0x80 || bk > 0xBF) {
				if (outInvalidOffset != NULL) *outInvalidOffset = i;
				return NO;
			}
		}
		i += needed + 1;
	}
	return YES;
}

static NSUInteger MADUTF8ScalarLength(uint8_t b0) {
	if (b0 <= 0x7F) return 1;
	if (b0 <= 0xDF) return 2;
	if (b0 <= 0xEF) return 3;
	return 4;
}

static uint32_t MADUTF8DecodeScalar(const uint8_t *bytes) {
	uint8_t b0 = bytes[0];
	if (b0 <= 0x7F) return b0;
	if (b0 <= 0xDF) return ((uint32_t)(b0 & 0x1F) << 6) | (uint32_t)(bytes[1] & 0x3F);
	if (b0 <= 0xEF) {
		return ((uint32_t)(b0 & 0x0F) << 12) | ((uint32_t)(bytes[1] & 0x3F) << 6) |
			(uint32_t)(bytes[2] & 0x3F);
	}
	return ((uint32_t)(b0 & 0x07) << 18) | ((uint32_t)(bytes[1] & 0x3F) << 12) |
		((uint32_t)(bytes[2] & 0x3F) << 6) | (uint32_t)(bytes[3] & 0x3F);
}

#pragma mark - Strict parser

@interface MADReceiptV3JSONParser : NSObject {
	const uint8_t *_bytes;
	NSUInteger _length;
	NSUInteger _index;
}
- (instancetype)initWithBytes:(const uint8_t *)bytes length:(NSUInteger)length;
- (nullable id)parseWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

static BOOL MADJSONAppendUnit(unichar **units, NSUInteger *count, NSUInteger *capacity, unichar unit) {
	if (*count == *capacity) {
		NSUInteger newCapacity = *capacity == 0 ? 32 : *capacity * 2;
		if (newCapacity < *capacity) return NO; // overflow
		unichar *grown = (unichar *)realloc(*units, newCapacity * sizeof(unichar));
		if (grown == NULL) return NO;
		*units = grown;
		*capacity = newCapacity;
	}
	(*units)[(*count)++] = unit;
	return YES;
}

@implementation MADReceiptV3JSONParser

- (instancetype)initWithBytes:(const uint8_t *)bytes length:(NSUInteger)length {
	self = [super init];
	if (self == nil) return nil;
	_bytes = bytes;
	_length = length;
	_index = 0;
	return self;
}

- (void)skipWhitespace {
	while (_index < _length) {
		uint8_t c = _bytes[_index];
		if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
			_index += 1;
		} else {
			break;
		}
	}
}

- (nullable id)parseWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	// UTF-8 BOM is checked before UTF-8 validity, matching the reference
	// checker's framing order.
	if (_length >= 3 && _bytes[0] == 0xEF && _bytes[1] == 0xBB && _bytes[2] == 0xBF) {
		if (error) *error = MADJSONLexicalError(@"bom", 0, @"UTF-8 BOM is not permitted");
		return nil;
	}
	NSUInteger invalidOffset = 0;
	if (!MADValidateUTF8Bytes(_bytes, _length, &invalidOffset)) {
		if (error) *error = MADJSONLexicalError(@"invalid_utf8", invalidOffset, @"Invalid UTF-8");
		return nil;
	}
	[self skipWhitespace];
	if (_index >= _length) {
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Empty JSON input");
		return nil;
	}
	id value = [self parseValueWithDepth:0 error:error];
	if (value == nil) return nil;
	[self skipWhitespace];
	if (_index != _length) {
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Trailing content after JSON value");
		return nil;
	}
	return value;
}

- (nullable id)parseValueWithDepth:(NSUInteger)depth error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_index >= _length) {
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unexpected end of input");
		return nil;
	}
	uint8_t c = _bytes[_index];
	if (c == '{' || c == '[') {
		NSUInteger newDepth = depth + 1;
		if (newDepth > MADReceiptV3MaximumJSONNestingDepth) {
			if (error) *error = MADJSONLexicalError(@"nesting_too_deep", _index, @"JSON nesting exceeds the supported depth");
			return nil;
		}
		if (c == '{') return [self parseObjectWithDepth:newDepth error:error];
		return [self parseArrayWithDepth:newDepth error:error];
	}
	if (c == '"') return [self parseStringWithError:error];
	if (c == 't') {
		if (_index + 4 <= _length && memcmp(_bytes + _index, "true", 4) == 0) {
			_index += 4;
			return [MADReceiptV3JSONBoolean trueValue];
		}
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unexpected character");
		return nil;
	}
	if (c == 'f') {
		if (_index + 5 <= _length && memcmp(_bytes + _index, "false", 5) == 0) {
			_index += 5;
			return [MADReceiptV3JSONBoolean falseValue];
		}
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unexpected character");
		return nil;
	}
	if (c == 'n') {
		if (_index + 4 <= _length && memcmp(_bytes + _index, "null", 4) == 0) {
			_index += 4;
			return [MADReceiptV3JSONNull nullValue];
		}
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unexpected character");
		return nil;
	}
	if (c == '-' || (c >= '0' && c <= '9')) return [self parseNumberWithError:error];
	if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unexpected character");
	return nil;
}

- (nullable id)parseObjectWithDepth:(NSUInteger)depth error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	_index += 1; // '{'
	MADReceiptV3JSONObject *result = [[MADReceiptV3JSONObject alloc] init];
	[self skipWhitespace];
	if (_index < _length && _bytes[_index] == '}') {
		_index += 1;
		return result;
	}
	while (YES) {
		[self skipWhitespace];
		if (_index >= _length || _bytes[_index] != '"') {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Expected object key string");
			return nil;
		}
		NSString *key = [self parseStringWithError:error];
		if (key == nil) return nil;
		// Duplicate-key check uses exact UTF-16 code units, independent of
		// Foundation string equality; escaped-equivalent spellings collide here.
		if ([result containsKey:key]) {
			if (error) *error = MADJSONLexicalError(@"duplicate_key", _index, @"Duplicate object key");
			return nil;
		}
		[self skipWhitespace];
		if (_index >= _length || _bytes[_index] != ':') {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Expected ':' after object key");
			return nil;
		}
		_index += 1;
		[self skipWhitespace];
		id value = [self parseValueWithDepth:depth error:error];
		if (value == nil) return nil;
		[result addObject:value forKey:key];
		[self skipWhitespace];
		if (_index >= _length) {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unterminated object");
			return nil;
		}
		uint8_t c = _bytes[_index];
		if (c == ',') {
			_index += 1;
			continue;
		}
		if (c == '}') {
			_index += 1;
			return result;
		}
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Expected ',' or '}' in object");
		return nil;
	}
}

- (nullable id)parseArrayWithDepth:(NSUInteger)depth error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	_index += 1; // '['
	NSMutableArray *result = [NSMutableArray array];
	[self skipWhitespace];
	if (_index < _length && _bytes[_index] == ']') {
		_index += 1;
		return [result copy];
	}
	while (YES) {
		[self skipWhitespace];
		id value = [self parseValueWithDepth:depth error:error];
		if (value == nil) return nil;
		[result addObject:value];
		[self skipWhitespace];
		if (_index >= _length) {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unterminated array");
			return nil;
		}
		uint8_t c = _bytes[_index];
		if (c == ',') {
			_index += 1;
			continue;
		}
		if (c == ']') {
			_index += 1;
			return [result copy];
		}
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Expected ',' or ']' in array");
		return nil;
	}
}

- (BOOL)parseHex4:(uint16_t *)outValue error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_index + 4 > _length) {
		if (error) *error = MADJSONLexicalError(@"invalid_unicode", _index, @"Truncated \\u escape");
		return NO;
	}
	uint16_t value = 0;
	for (NSUInteger k = 0; k < 4; k++) {
		uint8_t c = _bytes[_index + k];
		uint16_t digit = 0;
		if (c >= '0' && c <= '9') digit = (uint16_t)(c - '0');
		else if (c >= 'A' && c <= 'F') digit = (uint16_t)(10 + c - 'A');
		else if (c >= 'a' && c <= 'f') digit = (uint16_t)(10 + c - 'a');
		else {
			if (error) *error = MADJSONLexicalError(@"invalid_unicode", _index, @"Invalid \\u escape");
			return NO;
		}
		value = (uint16_t)((value << 4) | digit);
	}
	_index += 4;
	if (outValue != NULL) *outValue = value;
	return YES;
}

- (nullable NSString *)parseStringWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	_index += 1; // opening quote
	unichar *units = NULL;
	NSUInteger count = 0;
	NSUInteger capacity = 0;
	BOOL appendFailed = NO;
	while (_index < _length) {
		uint8_t b = _bytes[_index];
		if (b == '"') {
			_index += 1;
			NSString *string = count == 0 ? @"" : [[NSString alloc] initWithCharacters:units length:count];
			free(units);
			return string;
		}
		if (b == '\\') {
			_index += 1;
			if (_index >= _length) {
				free(units);
				if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unterminated escape");
				return nil;
			}
			uint8_t esc = _bytes[_index++];
			unichar literal = 0;
			switch (esc) {
				case '"': literal = '"'; break;
				case '\\': literal = '\\'; break;
				case '/': literal = '/'; break;
				case 'b': literal = 0x08; break;
				case 'f': literal = 0x0C; break;
				case 'n': literal = 0x0A; break;
				case 'r': literal = 0x0D; break;
				case 't': literal = 0x09; break;
				case 'u': {
					uint16_t unit = 0;
					if (![self parseHex4:&unit error:error]) {
						free(units);
						return nil;
					}
					if (unit >= 0xD800 && unit <= 0xDBFF) {
						if (!(_index + 2 <= _length && _bytes[_index] == '\\' && _bytes[_index + 1] == 'u')) {
							free(units);
							if (error) *error = MADJSONLexicalError(@"invalid_unicode", _index, @"Unpaired high surrogate escape");
							return nil;
						}
						_index += 2;
						uint16_t low = 0;
						if (![self parseHex4:&low error:error]) {
							free(units);
							return nil;
						}
						if (low < 0xDC00 || low > 0xDFFF) {
							free(units);
							if (error) *error = MADJSONLexicalError(@"invalid_unicode", _index, @"High surrogate not followed by low surrogate");
							return nil;
						}
						if (!MADJSONAppendUnit(&units, &count, &capacity, (unichar)unit) ||
							!MADJSONAppendUnit(&units, &count, &capacity, (unichar)low)) {
							appendFailed = YES;
							break;
						}
						continue;
					}
					if (unit >= 0xDC00 && unit <= 0xDFFF) {
						free(units);
						if (error) *error = MADJSONLexicalError(@"invalid_unicode", _index, @"Unpaired low surrogate escape");
						return nil;
					}
					if (!MADJSONAppendUnit(&units, &count, &capacity, (unichar)unit)) {
						appendFailed = YES;
						break;
					}
					continue;
				}
				default:
					free(units);
					if (error) *error = MADJSONLexicalError(@"invalid_json", _index - 1, @"Invalid string escape");
					return nil;
			}
			if (!MADJSONAppendUnit(&units, &count, &capacity, literal)) {
				appendFailed = YES;
				break;
			}
			continue;
		}
		if (b < 0x20) {
			free(units);
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unescaped control character in string");
			return nil;
		}
		if (b < 0x80) {
			_index += 1;
			if (!MADJSONAppendUnit(&units, &count, &capacity, (unichar)b)) {
				appendFailed = YES;
				break;
			}
			continue;
		}
		NSUInteger scalarLength = MADUTF8ScalarLength(b);
		if (_index + scalarLength > _length) {
			free(units);
			if (error) *error = MADJSONLexicalError(@"invalid_utf8", _index, @"Invalid UTF-8");
			return nil;
		}
		uint32_t scalar = MADUTF8DecodeScalar(_bytes + _index);
		_index += scalarLength;
		if (scalar <= 0xFFFF) {
			if (!MADJSONAppendUnit(&units, &count, &capacity, (unichar)scalar)) {
				appendFailed = YES;
				break;
			}
		} else {
			uint32_t adjusted = scalar - 0x10000;
			unichar high = (unichar)(0xD800 + (adjusted >> 10));
			unichar low = (unichar)(0xDC00 + (adjusted & 0x3FF));
			if (!MADJSONAppendUnit(&units, &count, &capacity, high) ||
				!MADJSONAppendUnit(&units, &count, &capacity, low)) {
				appendFailed = YES;
				break;
			}
		}
	}
	free(units);
	if (appendFailed) {
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"The JSON string could not be allocated");
		return nil;
	}
	if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Unterminated string");
	return nil;
}

- (nullable id)parseNumberWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSUInteger start = _index;
	if (_bytes[_index] == '-') {
		_index += 1;
		if (_index >= _length) {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Incomplete number");
			return nil;
		}
	}
	uint8_t first = _bytes[_index];
	if (first == '0') {
		_index += 1;
		if (_index < _length && _bytes[_index] >= '0' && _bytes[_index] <= '9') {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Leading zero in number");
			return nil;
		}
	} else if (first >= '1' && first <= '9') {
		while (_index < _length && _bytes[_index] >= '0' && _bytes[_index] <= '9') _index += 1;
	} else {
		if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Invalid number digit");
		return nil;
	}
	if (_index < _length && _bytes[_index] == '.') {
		_index += 1;
		if (_index >= _length || _bytes[_index] < '0' || _bytes[_index] > '9') {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Missing digits after decimal point");
			return nil;
		}
		while (_index < _length && _bytes[_index] >= '0' && _bytes[_index] <= '9') _index += 1;
	}
	if (_index < _length && (_bytes[_index] == 'e' || _bytes[_index] == 'E')) {
		_index += 1;
		if (_index < _length && (_bytes[_index] == '+' || _bytes[_index] == '-')) _index += 1;
		if (_index >= _length || _bytes[_index] < '0' || _bytes[_index] > '9') {
			if (error) *error = MADJSONLexicalError(@"invalid_json", _index, @"Missing digits in exponent");
			return nil;
		}
		while (_index < _length && _bytes[_index] >= '0' && _bytes[_index] <= '9') _index += 1;
	}
	NSString *token = [[NSString alloc] initWithBytes:(_bytes + start)
											  length:(_index - start)
											encoding:NSASCIIStringEncoding];
	if (token == nil) {
		if (error) *error = MADJSONLexicalError(@"invalid_json", start, @"Invalid number token");
		return nil;
	}
	return [[MADReceiptV3JSONNumber alloc] initWithToken:token];
}

@end

id _Nullable MADReceiptV3ParseJSONData(NSData *data, NSError **error) {
	const uint8_t *bytes = data.bytes;
	NSUInteger length = data.length;
	MADReceiptV3JSONParser *parser = [[MADReceiptV3JSONParser alloc] initWithBytes:bytes length:length];
	return [parser parseWithError:error];
}

#pragma mark - Canonical value validation and serialization

static NSError *MADCanonicalValueError(NSString *reason, NSString *message) {
	return MADReceiptV3MakeError(MADReceiptV3ErrorCanonicalization,
		MADReceiptV3FailureCategoryMalformedReceipt, reason, nil, message);
}

static BOOL MADValidateCanonicalValue(id value, NSError **error) {
	if ([value isKindOfClass:[NSString class]]) return YES;
	if ([value isKindOfClass:[MADReceiptV3JSONNumber class]]) {
		return [(MADReceiptV3JSONNumber *)value canonicalIntegerStringWithError:error] != nil;
	}
	if ([value isKindOfClass:[MADReceiptV3JSONBoolean class]] ||
		[value isKindOfClass:[MADReceiptV3JSONNull class]]) {
		if (error) *error = MADCanonicalValueError(@"unsupported_value_type",
			@"Booleans and nulls are not permitted in receipt v3 metadata.");
		return NO;
	}
	if ([value isKindOfClass:[NSArray class]]) {
		NSArray *array = (NSArray *)value;
		for (id item in array) {
			if (!MADValidateCanonicalValue(item, error)) return NO;
		}
		return YES;
	}
	if ([value isKindOfClass:[MADReceiptV3JSONObject class]]) {
		MADReceiptV3JSONObject *object = (MADReceiptV3JSONObject *)value;
		for (NSString *key in object.allKeys) {
			if (!MADValidateCanonicalValue([object objectForKey:key], error)) return NO;
		}
		return YES;
	}
	if ([value isKindOfClass:[NSDictionary class]]) {
		NSDictionary *dictionary = (NSDictionary *)value;
		for (id key in dictionary) {
			if (![key isKindOfClass:[NSString class]]) {
				if (error) *error = MADCanonicalValueError(@"unsupported_value_type",
					@"An object key is not a string.");
				return NO;
			}
			if (!MADValidateCanonicalValue(dictionary[key], error)) return NO;
		}
		return YES;
	}
	if (error) *error = MADCanonicalValueError(@"unsupported_value_type",
		@"An unsupported value type is present.");
	return NO;
}

BOOL MADReceiptV3ValidateCanonicalValueTree(id value, NSError **error) {
	return MADValidateCanonicalValue(value, error);
}

NSComparisonResult MADReceiptV3CompareCodePoints(NSString *a, NSString *b) {
	NSUInteger aLength = a.length;
	NSUInteger bLength = b.length;
	NSUInteger ai = 0, bi = 0;
	while (ai < aLength && bi < bLength) {
		unichar au = [a characterAtIndex:ai];
		unichar bu = [b characterAtIndex:bi];
		uint32_t ac = au;
		uint32_t bc = bu;
		NSUInteger aStep = 1, bStep = 1;
		if (au >= 0xD800 && au <= 0xDBFF && ai + 1 < aLength) {
			unichar alow = [a characterAtIndex:ai + 1];
			if (alow >= 0xDC00 && alow <= 0xDFFF) {
				ac = 0x10000 + (((uint32_t)(au - 0xD800)) << 10) + (uint32_t)(alow - 0xDC00);
				aStep = 2;
			}
		}
		if (bu >= 0xD800 && bu <= 0xDBFF && bi + 1 < bLength) {
			unichar blow = [b characterAtIndex:bi + 1];
			if (blow >= 0xDC00 && blow <= 0xDFFF) {
				bc = 0x10000 + (((uint32_t)(bu - 0xD800)) << 10) + (uint32_t)(blow - 0xDC00);
				bStep = 2;
			}
		}
		if (ac < bc) return NSOrderedAscending;
		if (ac > bc) return NSOrderedDescending;
		ai += aStep;
		bi += bStep;
	}
	if (ai < aLength) return NSOrderedDescending;
	if (bi < bLength) return NSOrderedAscending;
	return NSOrderedSame;
}

static void MADAppendASCII(NSMutableData *data, const char *bytes, NSUInteger length) {
	if (length > 0) [data appendBytes:bytes length:length];
}

static void MADAppendUTF8Scalar(NSMutableData *data, uint32_t scalar) {
	uint8_t buffer[4];
	if (scalar <= 0x7F) {
		buffer[0] = (uint8_t)scalar;
		[data appendBytes:buffer length:1];
	} else if (scalar <= 0x7FF) {
		buffer[0] = (uint8_t)(0xC0 | (scalar >> 6));
		buffer[1] = (uint8_t)(0x80 | (scalar & 0x3F));
		[data appendBytes:buffer length:2];
	} else if (scalar <= 0xFFFF) {
		buffer[0] = (uint8_t)(0xE0 | (scalar >> 12));
		buffer[1] = (uint8_t)(0x80 | ((scalar >> 6) & 0x3F));
		buffer[2] = (uint8_t)(0x80 | (scalar & 0x3F));
		[data appendBytes:buffer length:3];
	} else {
		buffer[0] = (uint8_t)(0xF0 | (scalar >> 18));
		buffer[1] = (uint8_t)(0x80 | ((scalar >> 12) & 0x3F));
		buffer[2] = (uint8_t)(0x80 | ((scalar >> 6) & 0x3F));
		buffer[3] = (uint8_t)(0x80 | (scalar & 0x3F));
		[data appendBytes:buffer length:4];
	}
}

static BOOL MADAppendCanonicalString(NSString *string, NSMutableData *data, NSError **error) {
	NSUInteger length = string.length;
	unichar *units = NULL;
	if (length > 0) {
		units = (unichar *)malloc(length * sizeof(unichar));
		if (units == NULL) {
			if (error) *error = MADCanonicalValueError(@"invalid_unicode", @"A string could not be allocated.");
			return NO;
		}
		[string getCharacters:units range:NSMakeRange(0, length)];
	}
	uint8_t quote = '"';
	[data appendBytes:&quote length:1];
	for (NSUInteger i = 0; i < length; i++) {
		unichar unit = units[i];
		uint32_t scalar = unit;
		if (unit >= 0xD800 && unit <= 0xDBFF) {
			if (i + 1 >= length) {
				free(units);
				if (error) *error = MADCanonicalValueError(@"invalid_unicode", @"Unpaired high surrogate in a string.");
				return NO;
			}
			unichar low = units[i + 1];
			if (low < 0xDC00 || low > 0xDFFF) {
				free(units);
				if (error) *error = MADCanonicalValueError(@"invalid_unicode", @"Unpaired high surrogate in a string.");
				return NO;
			}
			scalar = 0x10000 + (((uint32_t)(unit - 0xD800)) << 10) + (uint32_t)(low - 0xDC00);
			i += 1;
		} else if (unit >= 0xDC00 && unit <= 0xDFFF) {
			free(units);
			if (error) *error = MADCanonicalValueError(@"invalid_unicode", @"Unpaired low surrogate in a string.");
			return NO;
		}
		switch (scalar) {
			case '"': MADAppendASCII(data, "\\\"", 2); break;
			case '\\': MADAppendASCII(data, "\\\\", 2); break;
			case 0x08: MADAppendASCII(data, "\\b", 2); break;
			case 0x09: MADAppendASCII(data, "\\t", 2); break;
			case 0x0A: MADAppendASCII(data, "\\n", 2); break;
			case 0x0C: MADAppendASCII(data, "\\f", 2); break;
			case 0x0D: MADAppendASCII(data, "\\r", 2); break;
			default:
				if (scalar < 0x20) {
					char escape[6];
					static const char hex[] = "0123456789abcdef";
					escape[0] = '\\';
					escape[1] = 'u';
					escape[2] = '0';
					escape[3] = '0';
					escape[4] = hex[(scalar >> 4) & 0x0F];
					escape[5] = hex[scalar & 0x0F];
					[data appendBytes:escape length:6];
				} else {
					MADAppendUTF8Scalar(data, scalar);
				}
				break;
		}
	}
	free(units);
	[data appendBytes:&quote length:1];
	return YES;
}

static BOOL MADAppendCanonicalValue(id value, NSString *omittedTopLevelKey, BOOL topLevel,
									NSUInteger depth, NSMutableData *data, NSError **error) {
	if (depth > MADReceiptV3MaximumJSONNestingDepth) {
		if (error) *error = MADCanonicalValueError(@"nesting_too_deep", @"JSON nesting exceeds the supported depth.");
		return NO;
	}
	if ([value isKindOfClass:[NSString class]]) {
		return MADAppendCanonicalString((NSString *)value, data, error);
	}
	if ([value isKindOfClass:[MADReceiptV3JSONNumber class]]) {
		NSString *canonical = [(MADReceiptV3JSONNumber *)value canonicalIntegerStringWithError:error];
		if (canonical == nil) return NO;
		NSData *utf8 = [canonical dataUsingEncoding:NSASCIIStringEncoding];
		if (utf8 == nil) {
			if (error) *error = MADCanonicalValueError(@"number_not_canonical", @"A number could not be encoded.");
			return NO;
		}
		[data appendData:utf8];
		return YES;
	}
	if ([value isKindOfClass:[MADReceiptV3JSONBoolean class]] ||
		[value isKindOfClass:[MADReceiptV3JSONNull class]]) {
		if (error) *error = MADCanonicalValueError(@"unsupported_value_type",
			@"Booleans and nulls are not permitted in receipt v3 metadata.");
		return NO;
	}
	if ([value isKindOfClass:[NSArray class]]) {
		NSArray *array = (NSArray *)value;
		MADAppendASCII(data, "[", 1);
		BOOL first = YES;
		for (id item in array) {
			if (!first) MADAppendASCII(data, ",", 1);
			first = NO;
			if (!MADAppendCanonicalValue(item, nil, NO, depth + 1, data, error)) return NO;
		}
		MADAppendASCII(data, "]", 1);
		return YES;
	}
	if ([value isKindOfClass:[MADReceiptV3JSONObject class]] ||
		[value isKindOfClass:[NSDictionary class]]) {
		BOOL isJSONObject = [value isKindOfClass:[MADReceiptV3JSONObject class]];
		MADReceiptV3JSONObject *object = isJSONObject ? (MADReceiptV3JSONObject *)value : nil;
		NSDictionary *dictionary = isJSONObject ? nil : (NSDictionary *)value;
		NSArray<NSString *> *keys = isJSONObject ? object.allKeys : dictionary.allKeys;
		for (id key in keys) {
			if (![key isKindOfClass:[NSString class]]) {
				if (error) *error = MADCanonicalValueError(@"unsupported_value_type", @"An object key is not a string.");
				return NO;
			}
		}
		keys = [keys sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
			return MADReceiptV3CompareCodePoints((NSString *)a, (NSString *)b);
		}];
		MADAppendASCII(data, "{", 1);
		BOOL first = YES;
		for (NSString *key in keys) {
			if (topLevel && omittedTopLevelKey != nil &&
				MADReceiptV3CompareCodePoints(key, omittedTopLevelKey) == NSOrderedSame) continue;
			if (!first) MADAppendASCII(data, ",", 1);
			first = NO;
			if (!MADAppendCanonicalString(key, data, error)) return NO;
			MADAppendASCII(data, ":", 1);
			id item = isJSONObject ? [object objectForKey:key] : dictionary[key];
			if (!MADAppendCanonicalValue(item, nil, NO, depth + 1, data, error)) return NO;
		}
		MADAppendASCII(data, "}", 1);
		return YES;
	}
	if (error) *error = MADCanonicalValueError(@"unsupported_value_type", @"An unsupported value type is present.");
	return NO;
}

NSData * _Nullable MADReceiptV3CanonicalJSONDataForValue(id value, NSString *omittedTopLevelKey, NSError **error) {
	NSMutableData *data = [NSMutableData data];
	if (!MADAppendCanonicalValue(value, omittedTopLevelKey, YES, 0, data, error)) return nil;
	return [data copy];
}

#pragma mark - Public JSON API

static void MADReceiptV3JSONRaiseNilData(void) {
	[NSException raise:NSInvalidArgumentException format:@"Receipt v3 JSON data must not be nil."];
}

@implementation MADReceiptV3JSON

+ (nullable NSData *)canonicalJSONDataFromData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (data == nil) MADReceiptV3JSONRaiseNilData();
	id value = MADReceiptV3ParseJSONData(data, error);
	if (value == nil) return nil;
	if (!MADReceiptV3ValidateCanonicalValueTree(value, error)) return nil;
	return MADReceiptV3CanonicalJSONDataForValue(value, nil, error);
}

+ (BOOL)isCanonicalReceiptFileData:(NSData *)data reason:(NSString * _Nullable __autoreleasing * _Nullable)reason {
	if (data == nil) MADReceiptV3JSONRaiseNilData();
	if (reason != NULL) *reason = nil;
	const uint8_t *bytes = data.bytes;
	NSUInteger length = data.length;
	if (length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
		if (reason != NULL) *reason = @"bom";
		return NO;
	}
	NSUInteger invalidOffset = 0;
	if (!MADValidateUTF8Bytes(bytes, length, &invalidOffset)) {
		if (reason != NULL) *reason = @"invalid_utf8";
		return NO;
	}
	if (length >= 2 && bytes[length - 2] == '\r' && bytes[length - 1] == '\n') {
		if (reason != NULL) *reason = @"crlf_ending";
		return NO;
	}
	if (length >= 2 && bytes[length - 2] == '\n' && bytes[length - 1] == '\n') {
		if (reason != NULL) *reason = @"extra_trailing_lf";
		return NO;
	}
	if (length == 0 || bytes[length - 1] != '\n') {
		if (reason != NULL) *reason = @"missing_trailing_lf";
		return NO;
	}
	NSError *parseError = nil;
	MADReceiptV3JSONParser *parser = [[MADReceiptV3JSONParser alloc] initWithBytes:bytes length:length - 1];
	id value = [parser parseWithError:&parseError];
	if (value == nil) {
		if (reason != NULL) *reason = parseError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"invalid_json";
		return NO;
	}
	NSError *canonicalError = nil;
	if (!MADReceiptV3ValidateCanonicalValueTree(value, &canonicalError)) {
		if (reason != NULL) *reason = canonicalError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"unsupported_value_type";
		return NO;
	}
	NSError *serializationError = nil;
	NSData *canonical = MADReceiptV3CanonicalJSONDataForValue(value, nil, &serializationError);
	if (canonical == nil) {
		if (reason != NULL) *reason = serializationError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"non_canonical";
		return NO;
	}
	NSMutableData *expected = [canonical mutableCopy];
	uint8_t newline = '\n';
	[expected appendBytes:&newline length:1];
	if (![expected isEqualToData:data]) {
		if (reason != NULL) *reason = @"non_canonical";
		return NO;
	}
	return YES;
}

@end
