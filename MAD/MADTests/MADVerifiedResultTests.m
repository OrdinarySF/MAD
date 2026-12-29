//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedResultTests.m
//  MADTests
//
//  Permanent production coverage for R1.0D2B verified-result ownership.  The
//  shared test body is included from MADVerifiedResultTestBody.h by the Apple,
//  Linux and Windows wrappers.
//

#import <XCTest/XCTest.h>

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static NSString *MADVRXCTFormatMessage(const char *format, ...) __attribute__((format(printf, 1, 2)));
static NSString *MADVRXCTFormatMessage(const char *format, ...) {
	va_list args;
	va_start(args, format);
	va_list copy;
	va_copy(copy, args);
	int length = vsnprintf(NULL, 0, format, copy);
	va_end(copy);
	if (length < 0) {
		va_end(args);
		return @"";
	}
	char *buffer = (char *)malloc((size_t)length + 1);
	if (buffer == NULL) {
		va_end(args);
		return @"";
	}
	vsnprintf(buffer, (size_t)length + 1, format, args);
	va_end(args);
	NSString *message = [NSString stringWithUTF8String:buffer];
	free(buffer);
	return message ?: @"";
}

#define MAD_PASS(expression, format, ...) \
	do { \
		if (!(expression)) { \
			XCTFail(@"%s:%d: %@", __FILE__, __LINE__, MADVRXCTFormatMessage(format, ##__VA_ARGS__)); \
		} \
	} while (0)

#define MAD_PASS_EQUAL(expression, expected, format, ...) \
	do { \
		id _madGot = (expression); \
		id _madExpected = (expected); \
		BOOL _madEqual = (_madGot == _madExpected || (_madGot != nil && [_madGot isEqual:_madExpected])); \
		if (!_madEqual) { \
			XCTFail(@"%s:%d: %@ (got %@ expected %@)", __FILE__, __LINE__, MADVRXCTFormatMessage(format, ##__VA_ARGS__), _madGot, _madExpected); \
		} \
	} while (0)

#include "MADVerifiedResultTestBody.h"
#include "MADExecutionDefinitionTestBody.h"

@interface MADVerifiedResultTests : XCTestCase
@end

@implementation MADVerifiedResultTests

#define MAD_VR_XCT_METHOD(name) - (void)name { name(); }
MAD_VR_FOR_EACH_TEST(MAD_VR_XCT_METHOD)
#undef MAD_VR_XCT_METHOD

#define MAD_ED_XCT_METHOD(name) - (void)name { name(); }
MAD_ED_FOR_EACH_TEST(MAD_ED_XCT_METHOD)
#undef MAD_ED_XCT_METHOD

@end
