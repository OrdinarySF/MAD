//
//  MADStreamingSHA256Tests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Portable regression coverage for the R1.0D1 shared streaming SHA-256
//  component.  The shared test cases mirror Linux/Tests/MADStreamingSHA256Tests.m
//  and Windows/Engine/Tests/MADStreamingSHA256Tests.m.
//

#import <XCTest/XCTest.h>

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

static NSString *MADXCTFormatMessage(const char *format, ...) __attribute__((format(printf, 1, 2)));
static NSString *MADXCTFormatMessage(const char *format, ...) {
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
			XCTFail(@"%s:%d: %@", __FILE__, __LINE__, MADXCTFormatMessage(format, ##__VA_ARGS__)); \
		} \
	} while (0)

#define MAD_PASS_EQUAL(expression, expected, format, ...) \
	do { \
		id _madGot = (expression); \
		id _madExpected = (expected); \
		BOOL _madEqual = (_madGot == _madExpected || (_madGot != nil && [_madGot isEqual:_madExpected])); \
		if (!_madEqual) { \
			XCTFail(@"%s:%d: %@ (got %@ expected %@)", __FILE__, __LINE__, MADXCTFormatMessage(format, ##__VA_ARGS__), _madGot, _madExpected); \
		} \
	} while (0)

#define MAD_THROWS_NAMED(expression, expectedName, message) \
	do { \
		BOOL _madThrew = NO; \
		@try { (void)(expression); } \
		@catch (NSException *_madException) { \
			_madThrew = [_madException.name isEqualToString:expectedName]; \
		} \
		if (!_madThrew) { \
			XCTFail(@"%s:%d: %s", __FILE__, __LINE__, (message)); \
		} \
	} while (0)

#define MAD_SKIP(condition, message) \
	do { \
		if (condition) { \
			XCTSkip(@"%@", (message)); \
			return; \
		} \
	} while (0)

#import <Foundation/Foundation.h>
#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADSHA256.h>
#import <dispatch/dispatch.h>

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#define MADTEST_O_RDONLY _O_RDONLY
#define MADTEST_O_WRONLY _O_WRONLY
#define MADTEST_O_CREAT _O_CREAT
#define MADTEST_O_TRUNC _O_TRUNC
#else
#define MADTEST_O_RDONLY O_RDONLY
#define MADTEST_O_WRONLY O_WRONLY
#define MADTEST_O_CREAT O_CREAT
#define MADTEST_O_TRUNC O_TRUNC
#endif

static NSString * const MADTestEmptyHex = @"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
static NSString * const MADTestAHex = @"ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb";
static NSString * const MADTestABCHex = @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
static NSString * const MADTestMessageDigestHex = @"f7846f55cf23e14eebeab5b4e1550cad5b509e3348fbc4efa3a1413d393cb650";
static NSString * const MADTest56ByteHex = @"248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1";
static NSString * const MADTest112ByteHex = @"cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1";
static NSString * const MADTestMillionAHex = @"cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
static NSString * const MADTestP1000Hex = @"608e080fde320bdf980b21746fc8882c1b0211bd8d68b212a568a6cabf0e41bd";
static NSString * const MADTestP10000Hex = @"b3cbfbdb234effb2ea7900c9aeda19123695530c10b5220f21311dc5efe99b33";
static NSString * const MADTestP300000Hex = @"888ec8a35b02028073d9af07d73dc7fb3ba608137daf7c9bd4464454cea75f7c";
static NSString * const MADTestP4MiBHex = @"866213f530ea2c9a982972d26b78d60a1a5702a7c0534ecc89b5a3cf3ce24391";
static NSString * const MADTestBinary4096Hex = @"316d41333735ad6da07bef3da85c63dcfbef37768f49ada86bcd313f95954cae";
static NSString * const MADTestP4GiBPlus1Hex = @"7df8ba85093680ea61e5ca5310b98eff12a53af034d306f6dd5a2487958fbfdb";

static const uint8_t MADTestPattern1[1] = { 19 };

// Boundary digests of the deterministic byte stream P(i) = (i*73 + 19) mod 256,
// computed independently with Python hashlib and cross-checked with the
// OpenSSL CLI.  The stream is periodic with period 256, which also makes the
// large generated tests bounded.
static const struct {
	size_t length;
	const char *hex;
} MADTestBoundaryVectors[] = {
	{ 0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
	{ 1, "ab897fbdedfa502b2d839b6a56100887dccdc507555c282e59589e06300a62e2" },
	{ 54, "7a50726d9df76e92a1596ae53de01bdc555550a6dd445e6e988273f92332b8b9" },
	{ 55, "0c43a30970ee9525a6603d5656803c325bded148fa65bbd363df54cb3ac3dee5" },
	{ 56, "f4dcdc09c846d1b3621701516b300055c1e7875e216ba019dd4423f5a420f2d0" },
	{ 57, "579e08b0aa0a7cb68eed325a658ecc20557e144ffd5c5d9addaa84055fc51566" },
	{ 63, "ba3bb62c4369fe74e7b94392d0f04ed284a7b5d7295bfa48fabdb25c01d85ab7" },
	{ 64, "cb6862268ca7c02e7b6af558f0e3d236ce9ec7ff41cc746b2848c04c582da94e" },
	{ 65, "b68af55df9ce8ee60870e45d10e36b2e8363c9896f6e62478dcb6f593a4d7133" },
	{ 119, "175624f0f95b0a47a1b3b52f5b149f88802d3822b184325d0c20a1a7c132a687" },
	{ 120, "0598a3d8b5a82710dda54f05c4aa11fdd1c0aa5fafb216840fccbae323f07520" },
	{ 127, "a8365b6e6ed1daf56c41bae89ab089c03b671240ae103070480a7f271bdbad57" },
	{ 128, "d399f065c9f21e2fd51e2aeadb7768eab7e6e45e5150f31227c9711934a4d1d3" },
	{ 129, "d672408e0571636ea21092304eb31ba8fc1fbffc5d5ea6531d62b072714599db" },
	{ 191, "9f5bcf00199c70036403b7c73beaaad2fa7efb3f1006319c28e4c4b6284d4e34" },
	{ 192, "21a4028ab8b3201f2a0409e7cc6bedd2f7c9482b2e434e0edbb66eb55085691a" },
	{ 255, "6d59f1b3a886e8cb813e77d1f0ca0ea63ed8aa8f52511c4a438efb6a4a51d1ff" },
	{ 256, "8e5ed1e6474d39bf1594411085e7a50c15aabaa768e633ebf0960ce20e84e336" },
	{ 1024, "e051d1007607de494c073da3c29903d6c0abfee7a4c0609f560a340a1947b470" },
	{ 4096, "f965b526538d757ca2d6114af6517c57cbcb3650b71d8cfb92046a04ef2f566b" },
};

static uint8_t *MADTestPatternAlloc(size_t length) {
	size_t allocation = length > 0 ? length : 1;
	uint8_t *buffer = (uint8_t *)malloc(allocation);
	if (buffer == NULL) return NULL;
	for (size_t i = 0; i < length; i++) {
		buffer[i] = (uint8_t)((i * 73 + 19) & 0xFF);
	}
	return buffer;
}

static NSString *MADTestTempPath(const char *tag) {
	NSString *leaf = [NSString stringWithFormat:@"mad-sha256-%s-%@", tag, NSUUID.UUID.UUIDString];
	return [NSTemporaryDirectory() stringByAppendingPathComponent:leaf];
}

static BOOL MADTestWriteFile(NSString *path, const uint8_t *bytes, size_t length) {
	NSData *data = length == 0 ? [NSData data] : [NSData dataWithBytes:bytes length:length];
	return [data writeToFile:path atomically:NO];
}

static void MADTestRemoveFile(NSString *path) {
	[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

#if defined(_WIN32)
static int MADTestOpenFileWindowsFlags(NSString *path, int flags) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return -1;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return -1;
	wchar_t *wide = (wchar_t *)calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return -1;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	int descriptor = _wopen(wide, flags, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
}
#endif

static int MADTestOpenFile(NSString *path, int flags) {
#if defined(_WIN32)
	return MADTestOpenFileWindowsFlags(path, flags | _O_BINARY);
#else
	return open(path.fileSystemRepresentation, flags, 0600);
#endif
}

static long long MADTestSeek(int descriptor, long long offset, int whence) {
#if defined(_WIN32)
	return _lseeki64(descriptor, offset, whence);
#else
	return (long long)lseek(descriptor, (off_t)offset, whence);
#endif
}

static int MADTestMakePipe(int descriptors[2]) {
#if defined(_WIN32)
	return _pipe(descriptors, 65536, _O_BINARY);
#else
	return pipe(descriptors);
#endif
}

static NSString *MADTestHex(NSData *digest) {
	if (digest == nil) return nil;
	return [MADSHA256 hexStringForDigest:digest];
}

static BOOL MADTestErrorMatches(NSError *error, MADStreamingSHA256ErrorCode code) {
	return error != nil
		&& [error.domain isEqualToString:MADStreamingSHA256ErrorDomain]
		&& error.code == code;
}

static uint64_t MADTestErrorCount(NSError *error, NSString *key) {
	id value = error.userInfo[key];
	if (![value isKindOfClass:[NSNumber class]]) return UINT64_MAX;
	return [(NSNumber *)value unsignedLongLongValue];
}

static const char *MADTestErrorText(NSError *error) {
	if (error == nil) return "(no error)";
	NSString *text = error.localizedDescription;
	if (text == nil) return "(no description)";
	return text.UTF8String ?: "(no description)";
}

static BOOL MADTestErrorSystemCodeEquals(NSError *error, long long expected) {
	id value = error.userInfo[MADStreamingSHA256SystemErrorCodeErrorKey];
	return [value isKindOfClass:[NSNumber class]] && [(NSNumber *)value longLongValue] == expected;
}

// Private backend entry points exercised through an isolated test subclass to
// inject deterministic update/finalization failures without adding production
// fault hooks or process-wide state.
@interface MADStreamingSHA256 (MADTestBackendInjection)
- (BOOL)feedBytes:(const uint8_t *)bytes
		   length:(size_t)length
  systemErrorCode:(long long *)statusOut
	  hasSystemCode:(BOOL *)hasStatusOut;
- (BOOL)finishDigest:(uint8_t[32])digest
	 systemErrorCode:(long long *)statusOut
		 hasSystemCode:(BOOL *)hasStatusOut;
@end

@interface MADTestFaultySHA256 : MADStreamingSHA256 {
	NSInteger _feedCalls;
	NSInteger _finishCalls;
	NSInteger _failFeedOnCall;
	BOOL _failFinish;
	long long _injectedStatus;
	BOOL _injectStatus;
}
- (void)setFailFeedOnCall:(NSInteger)call;
- (void)setFailFinish:(BOOL)fail injectStatus:(BOOL)injectStatus status:(long long)status;
- (NSInteger)feedCalls;
- (NSInteger)finishCalls;
@end

@implementation MADTestFaultySHA256
- (void)setFailFeedOnCall:(NSInteger)call {
	_failFeedOnCall = call;
}
- (void)setFailFinish:(BOOL)fail injectStatus:(BOOL)injectStatus status:(long long)status {
	_failFinish = fail;
	_injectStatus = injectStatus;
	_injectedStatus = status;
}
- (NSInteger)feedCalls {
	return _feedCalls;
}
- (NSInteger)finishCalls {
	return _finishCalls;
}
- (BOOL)feedBytes:(const uint8_t *)bytes
		   length:(size_t)length
  systemErrorCode:(long long *)statusOut
	  hasSystemCode:(BOOL *)hasStatusOut {
	_feedCalls += 1;
	if (_failFeedOnCall > 0 && _feedCalls == _failFeedOnCall) {
		if (statusOut != NULL) *statusOut = _injectedStatus;
		if (hasStatusOut != NULL) *hasStatusOut = _injectStatus;
		return NO;
	}
	return [super feedBytes:bytes length:length systemErrorCode:statusOut hasSystemCode:hasStatusOut];
}
- (BOOL)finishDigest:(uint8_t[32])digest
	 systemErrorCode:(long long *)statusOut
		 hasSystemCode:(BOOL *)hasStatusOut {
	_finishCalls += 1;
	if (_failFinish) {
		if (statusOut != NULL) *statusOut = _injectedStatus;
		if (hasStatusOut != NULL) *hasStatusOut = _injectStatus;
		return NO;
	}
	return [super finishDigest:digest systemErrorCode:statusOut hasSystemCode:hasStatusOut];
}
@end

static NSData *MADTestDigestIncremental(MADStreamingSHA256Backend backend,
										const uint8_t *bytes,
										size_t length,
										NSError **error) {
	NSError *localError = nil;
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&localError];
	if (hasher == nil) {
		if (error != NULL) *error = localError;
		return nil;
	}
	if (length > 0 && ![hasher updateWithBytes:bytes length:length error:&localError]) {
		if (error != NULL) *error = localError;
		return nil;
	}
	NSData *digest = [hasher finalizeDigestWithError:&localError];
	if (digest == nil && error != NULL) *error = localError;
	return digest;
}

static void MADTestWritePipe(int descriptor, const uint8_t *bytes, size_t length, dispatch_semaphore_t done) {
	size_t offset = 0;
	while (offset < length) {
		size_t chunk = length - offset;
		if (chunk > 1000) chunk = 1000;
#if defined(_WIN32)
		int written = _write(descriptor, bytes + offset, (unsigned int)chunk);
#else
		ssize_t written = write(descriptor, bytes + offset, chunk);
		if (written < 0 && errno == EINTR) continue;
#endif
		if (written <= 0) break;
		offset += (size_t)written;
	}
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
	dispatch_semaphore_signal(done);
}

static void testKnownAnswerVectors(void) {
	const char *const strings[] = { "", "a", "abc", "message digest",
		"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
		"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu" };
	NSString *const expected[] = { MADTestEmptyHex, MADTestAHex, MADTestABCHex,
		MADTestMessageDigestHex, MADTest56ByteHex, MADTest112ByteHex };
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		for (size_t vector = 0; vector < sizeof(expected) / sizeof(expected[0]); vector++) {
			size_t length = strlen(strings[vector]);
			NSError *error = nil;
			NSData *digest = MADTestDigestIncremental(backend, (const uint8_t *)strings[vector], length, &error);
			MAD_PASS(digest != nil, "known-answer vector %zu backend %ld: %s",
					 vector, (long)backend, MADTestErrorText(error));
			MAD_PASS_EQUAL(MADTestHex(digest), expected[vector], "known-answer vector %zu backend %ld", vector, (long)backend);
		}
		uint8_t *million = (uint8_t *)malloc(1000000);
		MAD_PASS(million != NULL, "million-a buffer allocated");
		if (million != NULL) {
			memset(million, 'a', 1000000);
			NSError *error = nil;
			NSData *digest = MADTestDigestIncremental(backend, million, 1000000, &error);
			MAD_PASS(digest != nil, "million-a backend %ld: %s", (long)backend, MADTestErrorText(error));
			MAD_PASS_EQUAL(MADTestHex(digest), MADTestMillionAHex, "million-a backend %ld", (long)backend);
			free(million);
		}
	}
}

static void testEmptyInput(void) {
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		NSError *error = nil;
		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
		MAD_PASS(hasher != nil, "empty hasher backend %ld initializes: %s", (long)backend, MADTestErrorText(error));
		if (hasher == nil) continue;
		MAD_PASS(hasher.byteCount == 0, "a fresh hasher has byteCount 0");
		MAD_PASS([hasher updateWithBytes:"" length:0 error:&error], "zero-length bytes update succeeds");
		MAD_PASS([hasher updateWithData:[NSData data] error:&error], "empty data update succeeds");
		MAD_PASS(hasher.byteCount == 0, "empty updates keep byteCount 0");
		NSData *digest = [hasher finalizeDigestWithError:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestEmptyHex, "empty incremental digest backend %ld", (long)backend);
	}
	uint8_t none[1] = { 0 };
	NSString *path = MADTestTempPath("empty");
	MAD_PASS(MADTestWriteFile(path, none, 0), "empty fixture written");
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		MAD_PASS(descriptor >= 0, "empty fixture opens");
		if (descriptor < 0) continue;
		uint64_t observed = 999;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:0 hasExpectedLength:YES
														backend:backend cancellation:nil observedByteCount:&observed error:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestEmptyHex, "empty descriptor digest backend %ld: %s", (long)backend, MADTestErrorText(error));
		MAD_PASS(observed == 0, "empty descriptor observed 0");
		close(descriptor);
		descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		observed = 999;
		error = nil;
		digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:0 hasExpectedLength:NO
												backend:backend cancellation:nil observedByteCount:&observed error:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestEmptyHex, "empty descriptor without expected length backend %ld", (long)backend);
		MAD_PASS(observed == 0, "empty descriptor without expected length observed 0");
		close(descriptor);
	}
	MADTestRemoveFile(path);
}

static void testSingleByteAndMultiBlockInput(void) {
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	uint8_t *thousand = MADTestPatternAlloc(1000);
	MAD_PASS(thousand != NULL, "1000-byte pattern allocated");
	if (thousand == NULL) return;
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		NSError *error = nil;
		NSData *single = MADTestDigestIncremental(backend, MADTestPattern1, 1, &error);
		MAD_PASS_EQUAL(MADTestHex(single), @"ab897fbdedfa502b2d839b6a56100887dccdc507555c282e59589e06300a62e2",
					   "single-byte digest backend %ld", (long)backend);

		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
		MAD_PASS(hasher != nil, "hasher initializes");
		if (hasher != nil) {
			MAD_PASS([hasher updateWithBytes:thousand length:1000 error:&error], "1000-byte update succeeds");
			MAD_PASS(hasher.byteCount == 1000, "byteCount equals input length");
			MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:&error]), MADTestP1000Hex,
						   "multi-block digest backend %ld", (long)backend);
		}
	}
	free(thousand);
}

static void testBlockAndPaddingBoundaries(void) {
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	size_t vectorCount = sizeof(MADTestBoundaryVectors) / sizeof(MADTestBoundaryVectors[0]);
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		for (size_t vector = 0; vector < vectorCount; vector++) {
			size_t length = MADTestBoundaryVectors[vector].length;
			uint8_t *bytes = MADTestPatternAlloc(length);
			MAD_PASS(bytes != NULL, "boundary buffer allocated");
			if (bytes == NULL) continue;
			NSError *error = nil;
			MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
			MAD_PASS(hasher != nil, "boundary hasher initializes backend %ld", (long)backend);
			if (hasher != nil) {
				if (length > 0) {
					MAD_PASS([hasher updateWithBytes:bytes length:length error:&error], "boundary update succeeds: %s", MADTestErrorText(error));
				}
				MAD_PASS(hasher.byteCount == (uint64_t)length, "boundary byteCount %zu backend %ld", length, (long)backend);
				NSData *digest = [hasher finalizeDigestWithError:&error];
				MAD_PASS_EQUAL(MADTestHex(digest), @(MADTestBoundaryVectors[vector].hex),
							   "boundary length %zu backend %ld: %s", length, (long)backend, MADTestErrorText(error));
			}
			free(bytes);
		}
	}
	// Descriptor path around the same block/padding boundaries.
	const size_t descriptorLengths[] = { 0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 129, 4096 };
	for (size_t which = 0; which < sizeof(descriptorLengths) / sizeof(descriptorLengths[0]); which++) {
		size_t length = descriptorLengths[which];
		uint8_t *bytes = MADTestPatternAlloc(length);
		if (bytes == NULL) continue;
		NSString *path = MADTestTempPath("boundary");
		MAD_PASS(MADTestWriteFile(path, bytes, length), "boundary fixture written");
		free(bytes);
		for (size_t index = 0; index < 2; index++) {
			MADStreamingSHA256Backend backend = backends[index];
			int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
			MAD_PASS(descriptor >= 0, "boundary fixture opens");
			if (descriptor < 0) continue;
			uint64_t observed = 12345;
			NSError *error = nil;
			NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:length hasExpectedLength:YES
															backend:backend cancellation:nil observedByteCount:&observed error:&error];
			MAD_PASS(digest != nil, "descriptor boundary length %zu backend %ld: %s", length, (long)backend, MADTestErrorText(error));
			MAD_PASS(observed == (uint64_t)length, "descriptor boundary observed length %zu backend %ld", length, (long)backend);
			const char *expected = NULL;
			for (size_t vector = 0; vector < vectorCount; vector++) {
				if (MADTestBoundaryVectors[vector].length == length) {
					expected = MADTestBoundaryVectors[vector].hex;
					break;
				}
			}
			MAD_PASS_EQUAL(MADTestHex(digest), @(expected), "descriptor boundary digest %zu backend %ld", length, (long)backend);
			close(descriptor);
		}
		MADTestRemoveFile(path);
	}
}

static void testEmbeddedZeroBytesAndBinaryData(void) {
	const size_t length = 4096;
	uint8_t *bytes = MADTestPatternAlloc(length);
	MAD_PASS(bytes != NULL, "binary buffer allocated");
	if (bytes == NULL) return;
	const size_t zeroIndexes[] = { 0, 1, 63, 64, 127, 255, 1024, 4095 };
	for (size_t i = 0; i < sizeof(zeroIndexes) / sizeof(zeroIndexes[0]); i++) {
		bytes[zeroIndexes[i]] = 0x00;
	}
	bytes[65] = 0xFF;
	bytes[128] = 0xFF;
	bytes[2048] = 0xFF;
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		NSError *error = nil;
		NSData *digest = MADTestDigestIncremental(backend, bytes, length, &error);
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestBinary4096Hex, "binary data incremental backend %ld", (long)backend);

		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
		MAD_PASS(hasher != nil, "binary hasher initializes");
		if (hasher != nil) {
			NSData *data = [NSData dataWithBytes:bytes length:length];
			MAD_PASS([hasher updateWithData:data error:&error], "binary data update succeeds");
			MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:&error]), MADTestBinary4096Hex,
						   "binary data via NSData backend %ld", (long)backend);
		}
	}
	NSString *path = MADTestTempPath("binary");
	MAD_PASS(MADTestWriteFile(path, bytes, length), "binary fixture written");
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		MAD_PASS(descriptor >= 0, "binary fixture opens");
		if (descriptor >= 0) {
			uint64_t observed = 0;
			NSError *error = nil;
			NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:length hasExpectedLength:YES
															backend:backend cancellation:nil observedByteCount:&observed error:&error];
			MAD_PASS_EQUAL(MADTestHex(digest), MADTestBinary4096Hex, "binary descriptor backend %ld", (long)backend);
			MAD_PASS(observed == length, "binary descriptor observed byte count");
			close(descriptor);
		}
	}
	MADTestRemoveFile(path);
	free(bytes);
}

static void testIncrementalChunkBoundaries(void) {
	const size_t length = 10000;
	uint8_t *bytes = MADTestPatternAlloc(length);
	MAD_PASS(bytes != NULL, "incremental buffer allocated");
	if (bytes == NULL) return;
	const size_t chunks[] = { 1, 2, 3, 7, 31, 63, 64, 65, 127, 128, 129, 1000, 4096, 10000 };
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		for (size_t which = 0; which < sizeof(chunks) / sizeof(chunks[0]); which++) {
			size_t chunk = chunks[which];
			NSError *error = nil;
			MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
			MAD_PASS(hasher != nil, "chunked hasher initializes");
			if (hasher == nil) continue;
			size_t offset = 0;
			BOOL ok = YES;
			while (offset < length) {
				size_t take = length - offset;
				if (take > chunk) take = chunk;
				if (![hasher updateWithBytes:bytes + offset length:take error:&error]) { ok = NO; break; }
				if (offset % 97 == 0) {
					if (![hasher updateWithBytes:"" length:0 error:&error]) { ok = NO; break; }
				}
				offset += take;
			}
			MAD_PASS(ok, "chunked updates succeed backend %ld chunk %zu: %s", (long)backend, chunk, MADTestErrorText(error));
			MAD_PASS(hasher.byteCount == length, "chunked byteCount backend %ld chunk %zu", (long)backend, chunk);
			MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:&error]), MADTestP10000Hex,
						   "chunk boundary digest backend %ld chunk %zu", (long)backend, chunk);
		}
	}
	free(bytes);
}

static void testBackendEquivalenceAndSelection(void) {
	MAD_PASS(MADStreamingSHA256MaximumInputBytes == (UINT64_MAX / 8ULL),
			 "maximum input bytes is 2^61 - 1");
	MAD_PASS(MADStreamingSHA256MaximumInputBytes > (uint64_t)4294967297ULL,
			 "maximum input bytes exceeds 4 GiB");
	NSError *error = nil;
	MADStreamingSHA256 *portable = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:&error];
	MAD_PASS(portable != nil, "portable hasher initializes: %s", MADTestErrorText(error));
	error = nil;
	MADStreamingSHA256 *platform = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPlatform error:&error];
	MAD_PASS(platform != nil, "platform hasher initializes: %s", MADTestErrorText(error));
	error = nil;
	MADStreamingSHA256 *automatic = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:&error];
	MAD_PASS(automatic != nil, "automatic hasher initializes: %s", MADTestErrorText(error));
	MAD_PASS(portable.backend == MADStreamingSHA256BackendPortable, "portable backend is portable");
	if (platform != nil) {
		MAD_PASS(platform.backend == MADStreamingSHA256BackendPlatform, "platform backend is platform");
	}
	if (platform != nil && automatic != nil) {
		MAD_PASS(automatic.backend == platform.backend, "automatic resolves to the compiled platform backend");
	}
	error = nil;
	MADStreamingSHA256 *nilErrorPlatform = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPlatform error:NULL];
	MAD_PASS(nilErrorPlatform != nil, "platform initialization works with error:NULL");
	if (platform == nil) return;

	const uint8_t binarySeed[] = { 0x00, 0xFF, 0x10, 0x00, 0x80, 0x7F, 0x00, 0x01, 0x02, 0x03 };
	uint8_t *p4096 = MADTestPatternAlloc(4096);
	NSData *p4096Data = [NSData dataWithBytes:p4096 length:4096];
	NSData *binaryData = [NSData dataWithBytes:binarySeed length:sizeof(binarySeed)];
	NSData *inputs[] = { [NSData data], [@"abc" dataUsingEncoding:NSUTF8StringEncoding], binaryData, p4096Data };
	for (size_t index = 0; index < sizeof(inputs) / sizeof(inputs[0]); index++) {
		NSData *input = inputs[index];
		NSData *portableDigest = MADTestDigestIncremental(MADStreamingSHA256BackendPortable, input.bytes, input.length, &error);
		NSData *platformDigest = MADTestDigestIncremental(MADStreamingSHA256BackendPlatform, input.bytes, input.length, &error);
		NSData *portableReference = [MADSHA256 digestOfData:input];
		MAD_PASS(portableDigest != nil && platformDigest != nil, "both backends digest input %zu", index);
		MAD_PASS_EQUAL(portableDigest, platformDigest, "backend equivalence input %zu", index);
		MAD_PASS_EQUAL(portableDigest, portableReference, "component matches MADSHA256 input %zu", index);
		if (index == 0) {
			MAD_PASS_EQUAL(MADTestHex(platformDigest), MADTestEmptyHex, "automatic equivalence: empty vector");
		} else if (index == 1) {
			MAD_PASS_EQUAL(MADTestHex(platformDigest), MADTestABCHex, "automatic equivalence: abc vector");
		}
	}
	free(p4096);

	uint8_t *thousand = MADTestPatternAlloc(1000);
	NSString *path = MADTestTempPath("equivalence");
	MAD_PASS(MADTestWriteFile(path, thousand, 1000), "equivalence fixture written");
	free(thousand);
	int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
	NSError *portableError = nil;
	uint64_t portableObserved = 0;
	NSData *portableFileDigest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:1000 hasExpectedLength:YES
															   backend:MADStreamingSHA256BackendPortable cancellation:nil
													   observedByteCount:&portableObserved error:&portableError];
	close(descriptor);
	descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
	NSError *platformError = nil;
	uint64_t platformObserved = 0;
	NSData *platformFileDigest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:1000 hasExpectedLength:YES
															   backend:MADStreamingSHA256BackendPlatform cancellation:nil
													   observedByteCount:&platformObserved error:&platformError];
	close(descriptor);
	MAD_PASS_EQUAL(MADTestHex(portableFileDigest), MADTestP1000Hex, "portable descriptor digest: %s", MADTestErrorText(portableError));
	MAD_PASS_EQUAL(MADTestHex(platformFileDigest), MADTestP1000Hex, "platform descriptor digest: %s", MADTestErrorText(platformError));
	MAD_PASS(portableObserved == 1000 && platformObserved == 1000, "both descriptor paths observe 1000 bytes");
	MADTestRemoveFile(path);
}

typedef struct {
	const char *tag;
	MADStreamingSHA256Backend backend;
	BOOL hasExpected;
	uint64_t expectedLength;
	BOOL expectSuccess;
	MADStreamingSHA256ErrorCode expectedError;
	uint64_t expectedObserved;
	uint64_t expectedErrorObserved;
} MADTestExpectedLengthCase;

static void testDescriptorExpectedLengthSemantics(void) {
	const size_t length = 1000;
	uint8_t *bytes = MADTestPatternAlloc(length);
	NSString *path = MADTestTempPath("expected");
	MAD_PASS(MADTestWriteFile(path, bytes, length), "expected-length fixture written");
	free(bytes);
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t b = 0; b < 2; b++) {
		MADStreamingSHA256Backend backend = backends[b];
		MADTestExpectedLengthCase cases[] = {
			{ "unbounded", backend, NO, 0, YES, 0, 1000, 0 },
			{ "exact", backend, YES, 1000, YES, 0, 1000, 0 },
			{ "short-file", backend, YES, 1001, NO, MADStreamingSHA256ErrorPrematureEndOfInput, 1000, 1000 },
			{ "extra-file", backend, YES, 999, NO, MADStreamingSHA256ErrorUnexpectedAdditionalBytes, 1000, 1000 },
			{ "zero-expected-nonempty", backend, YES, 0, NO, MADStreamingSHA256ErrorUnexpectedAdditionalBytes, 1, 1 },
		};
		for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) {
			int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
			MAD_PASS(descriptor >= 0, "expected-length fixture opens");
			if (descriptor < 0) continue;
			uint64_t observed = 777;
			NSError *error = nil;
			NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:cases[c].expectedLength
													 hasExpectedLength:cases[c].hasExpected
															backend:backend cancellation:nil
												  observedByteCount:&observed error:&error];
			MAD_PASS(observed == cases[c].expectedObserved, "%s backend %ld observed %llu (got %llu)",
					 cases[c].tag, (long)backend, (unsigned long long)cases[c].expectedObserved, (unsigned long long)observed);
			if (cases[c].expectSuccess) {
				MAD_PASS_EQUAL(MADTestHex(digest), MADTestP1000Hex, "%s backend %ld digest", cases[c].tag, (long)backend);
				MAD_PASS(error == nil, "%s backend %ld leaves error nil", cases[c].tag, (long)backend);
			} else {
				MAD_PASS(digest == nil, "%s backend %ld returns no digest", cases[c].tag, (long)backend);
				MAD_PASS(MADTestErrorMatches(error, cases[c].expectedError), "%s backend %ld error code: %s",
						 cases[c].tag, (long)backend, MADTestErrorText(error));
				if (error != nil) {
					if (cases[c].hasExpected) {
						MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ExpectedByteCountErrorKey) == cases[c].expectedLength,
								 "%s backend %ld error expected-byte key", cases[c].tag, (long)backend);
					}
					MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == cases[c].expectedErrorObserved,
							 "%s backend %ld error observed-byte key", cases[c].tag, (long)backend);
				}
			}
			if (cases[c].hasExpected) {
				long long offset = MADTestSeek(descriptor, 0, SEEK_CUR);
				if (cases[c].expectSuccess) {
					MAD_PASS(offset == (long long)cases[c].expectedLength, "%s offset at EOF", cases[c].tag);
				} else if (cases[c].expectedError == MADStreamingSHA256ErrorUnexpectedAdditionalBytes) {
					MAD_PASS(offset == (long long)cases[c].expectedObserved, "%s offset consumed probe byte", cases[c].tag);
				} else {
					MAD_PASS(offset == (long long)cases[c].expectedObserved, "%s offset stopped at EOF error", cases[c].tag);
				}
			}
			close(descriptor);
		}
		// Over-limit expected byte count fails before reading anything.
		int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		uint64_t observed = 999;
		NSError *overError = nil;
		uint64_t overLimit = MADStreamingSHA256MaximumInputBytes + 1;
		NSData *overDigest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:overLimit hasExpectedLength:YES
															backend:backend cancellation:nil observedByteCount:&observed error:&overError];
		MAD_PASS(overDigest == nil, "over-limit expected length returns no digest");
		MAD_PASS(MADTestErrorMatches(overError, MADStreamingSHA256ErrorInputTooLong), "over-limit error code");
		MAD_PASS(observed == 0, "over-limit observed count is 0");
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == 0, "over-limit leaves offset unchanged");
		if (overError != nil) {
			MAD_PASS(MADTestErrorCount(overError, MADStreamingSHA256ExpectedByteCountErrorKey) == overLimit,
					 "over-limit error carries expected count");
		}
		close(descriptor);
		// error:NULL is supported on failure as well.
		descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		observed = 0;
		NSData *nullErrorDigest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:1001 hasExpectedLength:YES
																 backend:backend cancellation:nil observedByteCount:&observed error:NULL];
		MAD_PASS(nullErrorDigest == nil && observed == 1000, "error:NULL failure returns nil and observed count");
		close(descriptor);
	}
	MADTestRemoveFile(path);
}

static void testDescriptorOffsetOwnershipAndLifetime(void) {
	const uint8_t prefix[] = { 'P', 'R', 'E', 'F', 'I', 'X', ':' };
	const size_t prefixLength = sizeof(prefix);
	const size_t payloadLength = 1000;
	uint8_t *fileBytes = MADTestPatternAlloc(prefixLength + payloadLength);
	memcpy(fileBytes, prefix, prefixLength);
	uint8_t *payload = MADTestPatternAlloc(payloadLength);
	memcpy(fileBytes + prefixLength, payload, payloadLength);
	free(payload);
	NSString *path = MADTestTempPath("offset");
	MAD_PASS(MADTestWriteFile(path, fileBytes, prefixLength + payloadLength), "offset fixture written");
	free(fileBytes);

	int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
	MAD_PASS(descriptor >= 0, "offset fixture opens");
	uint8_t skipped[7];
	ssize_t readCount = read(descriptor, skipped, prefixLength);
	MAD_PASS(readCount == (ssize_t)prefixLength && memcmp(skipped, prefix, prefixLength) == 0, "prefix read advances offset");
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MAD_PASS(MADTestSeek(descriptor, (long long)prefixLength, SEEK_SET) == (long long)prefixLength, "seek to payload start");
		uint64_t observed = 0;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:payloadLength hasExpectedLength:YES
														backend:backends[index] cancellation:nil observedByteCount:&observed error:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestP1000Hex, "payload digest from nonzero offset backend %ld: %s",
					   (long)backends[index], MADTestErrorText(error));
		MAD_PASS(observed == payloadLength, "payload observed byte count from nonzero offset");
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == (long long)(prefixLength + payloadLength), "offset ends at EOF");
		// The descriptor is still open, owned by the caller, and reusable.
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0, "caller can rewind its descriptor after digest");
		uint8_t first[7];
		MAD_PASS(read(descriptor, first, 7) == 7 && memcmp(first, prefix, 7) == 0, "descriptor remains readable after digest");
	}
	// Failure leaves the descriptor open and positioned where reading stopped.
	MAD_PASS(MADTestSeek(descriptor, (long long)prefixLength, SEEK_SET) == (long long)prefixLength, "seek before failure case");
	NSError *error = nil;
	uint64_t observed = 0;
	NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:2000 hasExpectedLength:YES
													backend:MADStreamingSHA256BackendPortable cancellation:nil observedByteCount:&observed error:&error];
	MAD_PASS(digest == nil, "premature EOF returns no digest");
	MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == (long long)(prefixLength + payloadLength), "failure leaves descriptor open at EOF");
	MAD_PASS(close(descriptor) == 0, "caller closes its descriptor");
	MADTestRemoveFile(path);
}

static void testDescriptorShortReadsFromPipe(void) {
	const size_t length = 300000;
	uint8_t *bytes = MADTestPatternAlloc(length);
	MAD_PASS(bytes != NULL, "pipe payload allocated");
	if (bytes == NULL) return;
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		int descriptors[2] = { -1, -1 };
		MAD_PASS(MADTestMakePipe(descriptors) == 0, "pipe created");
		if (descriptors[0] < 0) continue;
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		int writeDescriptor = descriptors[1];
		dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			MADTestWritePipe(writeDescriptor, bytes, length, done);
		});
		uint64_t observed = 0;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptors[0] expectedLength:length hasExpectedLength:YES
														backend:backends[index] cancellation:nil observedByteCount:&observed error:&error];
		close(descriptors[0]);
		dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestP300000Hex, "pipe digest backend %ld: %s", (long)backends[index], MADTestErrorText(error));
		MAD_PASS(observed == length, "pipe observed count backend %ld", (long)backends[index]);
	}
	free(bytes);
}

static void testDescriptorReadFailure(void) {
	uint8_t bytes[3] = { 1, 2, 3 };
	NSString *path = MADTestTempPath("readfail");
	MAD_PASS(MADTestWriteFile(path, bytes, sizeof(bytes)), "read-failure fixture written");
	int descriptor = MADTestOpenFile(path, MADTEST_O_WRONLY | MADTEST_O_TRUNC);
	MAD_PASS(descriptor >= 0, "write-only descriptor opens");
	if (descriptor >= 0) {
		uint64_t observed = 123;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:3 hasExpectedLength:YES
														backend:MADStreamingSHA256BackendPortable cancellation:nil
												  observedByteCount:&observed error:&error];
		MAD_PASS(digest == nil, "unreadable descriptor returns no digest");
		MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorReadFailed), "read failure code: %s", MADTestErrorText(error));
		MAD_PASS(observed == 0, "read failure observed count is 0");
		if (error != nil) {
			uint64_t code = MADTestErrorCount(error, MADStreamingSHA256SystemErrorCodeErrorKey);
			MAD_PASS(code != UINT64_MAX && code != 0, "read failure carries system error code");
			MAD_PASS([error.userInfo[NSUnderlyingErrorKey] isKindOfClass:[NSError class]],
					 "read failure preserves an underlying NSError");
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ExpectedByteCountErrorKey) == 3,
					 "read failure carries expected count");
		}
		close(descriptor);
	}
	MADTestRemoveFile(path);
}

static void testCancellationAndStickyFailure(void) {
	// Incremental cancellation stops between bounded chunks, keeps an exact
	// byteCount and poisons the stream with the cancellation error.
	const size_t chunk = (size_t)1 << 20;
	uint8_t *twoMiB = MADTestPatternAlloc(2 * chunk);
	MAD_PASS(twoMiB != NULL, "cancellation buffer allocated");
	if (twoMiB != NULL) {
		__block NSUInteger polls = 0;
		BOOL (^cancelOnSecondPoll)(void) = ^BOOL {
			polls += 1;
			return polls >= 2;
		};
		NSError *error = nil;
		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:&error];
		MAD_PASS(hasher != nil, "cancellation hasher initializes");
		BOOL updated = [hasher updateWithBytes:twoMiB length:2 * chunk cancellation:cancelOnSecondPoll error:&error];
		MAD_PASS(!updated, "cancelled incremental update returns NO");
		MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled), "incremental cancellation code");
		MAD_PASS(hasher.byteCount == chunk, "cancelled incremental byteCount records only processed chunk (%llu)",
				 (unsigned long long)hasher.byteCount);
		if (error != nil) {
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == chunk,
					 "incremental cancellation observed count");
		}
		NSError *stickyError = nil;
		NSData *digest = [hasher finalizeDigestWithError:&stickyError];
		MAD_PASS(digest == nil, "cancelled stream returns no digest");
		MAD_PASS(MADTestErrorMatches(stickyError, MADStreamingSHA256ErrorCancelled), "cancelled stream finalize error is sticky");
		MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL], "cancelled stream update with error:NULL returns NO");
		free(twoMiB);
	}

	// Descriptor cancellation on a 4 MiB generated file.
	const size_t fileLength = 4 * 1024 * 1024;
	uint8_t *fileBytes = MADTestPatternAlloc(fileLength);
	NSString *path = MADTestTempPath("cancel");
	MAD_PASS(MADTestWriteFile(path, fileBytes, fileLength), "cancellation fixture written");
	free(fileBytes);

	int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
	MAD_PASS(descriptor >= 0, "cancellation fixture opens");
	if (descriptor >= 0) {
		__block NSUInteger polls = 0;
		BOOL (^cancelOnThirdPoll)(void) = ^BOOL {
			polls += 1;
			return polls >= 3;
		};
		uint64_t observed = 0;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:fileLength hasExpectedLength:YES
														backend:MADStreamingSHA256BackendPlatform cancellation:cancelOnThirdPoll
												  observedByteCount:&observed error:&error];
		MAD_PASS(digest == nil, "descriptor cancellation returns no digest");
		MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled), "descriptor cancellation code");
		MAD_PASS(observed > 0 && observed < fileLength, "descriptor cancellation observed partial progress (%llu)",
				 (unsigned long long)observed);
		if (error != nil) {
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == observed,
					 "descriptor cancellation error observed count matches out parameter");
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ExpectedByteCountErrorKey) == fileLength,
					 "descriptor cancellation error expected count");
		}
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == (long long)observed, "cancelled descriptor offset matches observed bytes");
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0, "cancelled descriptor remains caller-owned and seekable");
		close(descriptor);
	}

	// Immediate cancellation polls before reading anything.
	descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
	MAD_PASS(descriptor >= 0, "immediate cancellation fixture opens");
	if (descriptor >= 0) {
		uint64_t observed = 99;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:fileLength hasExpectedLength:YES
														backend:MADStreamingSHA256BackendPortable cancellation:^BOOL { return YES; }
												  observedByteCount:&observed error:&error];
		MAD_PASS(digest == nil && observed == 0, "immediate cancellation reads no bytes");
		MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled), "immediate cancellation code");
		MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == 0, "immediate cancellation leaves offset unchanged");
		close(descriptor);
	}
	MADTestRemoveFile(path);
}

static void testTerminalFailureWithNullError(void) {
	const size_t chunk = (size_t)1 << 20;
	uint8_t *twoMiB = MADTestPatternAlloc(2 * chunk);
	MAD_PASS(twoMiB != NULL, "null-error terminal-failure buffer allocated");
	if (twoMiB == NULL) return;
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];

		// Minimum reproduction: cancel before the second chunk with error:NULL.
		__block NSUInteger polls = 0;
		BOOL (^cancelOnSecondPoll)(void) = ^BOOL {
			polls += 1;
			return polls >= 2;
		};
		NSError *initError = nil;
		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&initError];
		MAD_PASS(hasher != nil, "null-error cancellation hasher backend %ld initializes: %s",
				 (long)backend, MADTestErrorText(initError));
		if (hasher != nil) {
			BOOL updated = [hasher updateWithBytes:twoMiB length:2 * chunk cancellation:cancelOnSecondPoll error:NULL];
			MAD_PASS(!updated, "null-error cancelled update backend %ld returns NO", (long)backend);
			MAD_PASS(polls == 2, "null-error cancelled update stops at second poll backend %ld (%lu polls)",
					 (long)backend, (unsigned long)polls);
			MAD_PASS(hasher.byteCount == chunk, "null-error cancellation byteCount backend %ld (%llu)",
					 (long)backend, (unsigned long long)hasher.byteCount);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "null-error cancelled stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled),
					 "null-error cancelled stream reports cancellation backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == chunk,
					 "null-error cancellation error observed count backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == chunk, "byteCount unchanged after failed finalize backend %ld", (long)backend);
			NSError *original = error;

			// Alternating NULL and non-NULL outputs keep the original failure.
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "failed stream rejects update with error:NULL backend %ld", (long)backend);
			NSError *later = nil;
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:&later],
					 "failed stream rejects update backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(later, MADStreamingSHA256ErrorCancelled),
					 "failed stream update keeps cancellation backend %ld", (long)backend);
			MAD_PASS(MADTestErrorCount(later, MADStreamingSHA256ObservedByteCountErrorKey) == chunk,
					 "failed stream update preserves observed count backend %ld", (long)backend);
			MAD_PASS(original != nil && [later isEqual:original],
					 "failed stream update returns the original error backend %ld", (long)backend);
			MAD_PASS([hasher finalizeDigestWithError:NULL] == nil,
					 "failed stream rejects finalize with error:NULL backend %ld", (long)backend);
			NSError *repeat = nil;
			MAD_PASS([hasher finalizeDigestWithError:&repeat] == nil,
					 "failed stream rejects repeated finalize backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(repeat, MADStreamingSHA256ErrorCancelled),
					 "repeated finalize keeps cancellation backend %ld", (long)backend);
			MAD_PASS(original != nil && [repeat isEqual:original],
					 "repeated finalize returns the original error backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == chunk, "byteCount unchanged after repeated calls backend %ld", (long)backend);
		}

		// Immediate cancellation with error:NULL.
		__block NSUInteger immediatePolls = 0;
		hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:NULL];
		MAD_PASS(hasher != nil, "immediate null-error cancellation hasher backend %ld initializes", (long)backend);
		if (hasher != nil) {
			BOOL updated = [hasher updateWithBytes:twoMiB length:16 cancellation:^BOOL {
				immediatePolls += 1;
				return YES;
			} error:NULL];
			MAD_PASS(!updated, "immediate null-error cancellation returns NO backend %ld", (long)backend);
			MAD_PASS(immediatePolls == 1, "immediate cancellation polls once backend %ld (%lu polls)",
					 (long)backend, (unsigned long)immediatePolls);
			MAD_PASS(hasher.byteCount == 0, "immediate cancellation processes no bytes backend %ld", (long)backend);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "immediate cancellation stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled),
					 "immediate cancellation reports cancellation backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == 0,
					 "immediate cancellation observed count backend %ld", (long)backend);
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "immediate cancellation remains sticky backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == 0, "immediate cancellation keeps byteCount 0 backend %ld", (long)backend);
		}

		// Zero-length update cancellation with error:NULL.
		hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:NULL];
		MAD_PASS(hasher != nil, "zero-length null-error cancellation hasher backend %ld initializes", (long)backend);
		if (hasher != nil) {
			BOOL updated = [hasher updateWithBytes:NULL length:0 cancellation:^BOOL { return YES; } error:NULL];
			MAD_PASS(!updated, "zero-length null-error cancellation returns NO backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == 0, "zero-length cancellation processes no bytes backend %ld", (long)backend);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "zero-length cancellation stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled),
					 "zero-length cancellation reports cancellation backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == 0,
					 "zero-length cancellation observed count backend %ld", (long)backend);
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "zero-length cancellation remains sticky backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == 0, "zero-length cancellation keeps byteCount 0 backend %ld", (long)backend);
		}

		// Cancellation at the final poll after successfully feeding the input.
		__block NSUInteger finalPolls = 0;
		hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:NULL];
		MAD_PASS(hasher != nil, "final-poll cancellation hasher backend %ld initializes", (long)backend);
		if (hasher != nil) {
			BOOL updated = [hasher updateWithBytes:twoMiB length:chunk cancellation:^BOOL {
				finalPolls += 1;
				return finalPolls >= 2;
			} error:NULL];
			MAD_PASS(!updated, "final-poll cancellation returns NO backend %ld", (long)backend);
			MAD_PASS(finalPolls == 2, "final-poll cancellation reaches the final poll backend %ld (%lu polls)",
					 (long)backend, (unsigned long)finalPolls);
			MAD_PASS(hasher.byteCount == chunk, "final-poll cancellation keeps fed byteCount backend %ld", (long)backend);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "final-poll cancellation stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorCancelled),
					 "final-poll cancellation reports cancellation backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == chunk,
					 "final-poll cancellation observed count backend %ld", (long)backend);
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "final-poll cancellation remains sticky backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == chunk, "final-poll cancellation preserves byteCount backend %ld", (long)backend);
		}

		// Over-limit rejection with error:NULL (safely rejected before reading).
		if ((uint64_t)(NSUInteger)-1 > MADStreamingSHA256MaximumInputBytes) {
			hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:NULL];
			MAD_PASS(hasher != nil, "over-limit null-error hasher backend %ld initializes", (long)backend);
			if (hasher != nil) {
				MAD_PASS([hasher updateWithBytes:"abc" length:3 error:NULL],
						 "prefix update before over-limit rejection backend %ld", (long)backend);
				NSUInteger tooLong = (NSUInteger)(MADStreamingSHA256MaximumInputBytes + 1ULL);
				MAD_PASS(![hasher updateWithBytes:twoMiB length:tooLong error:NULL],
						 "over-limit update with error:NULL returns NO backend %ld", (long)backend);
				MAD_PASS(hasher.byteCount == 3, "over-limit rejection leaves byteCount unchanged backend %ld", (long)backend);
				NSError *error = nil;
				NSData *digest = [hasher finalizeDigestWithError:&error];
				MAD_PASS(digest == nil, "over-limit stream returns no digest backend %ld", (long)backend);
				MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorInputTooLong),
						 "over-limit stream reports InputTooLong backend %ld: %s",
						 (long)backend, MADTestErrorText(error));
				MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == 3,
						 "over-limit error preserves observed byte count backend %ld", (long)backend);
				NSError *later = nil;
				MAD_PASS(![hasher updateWithBytes:"x" length:1 error:&later],
						 "over-limit stream rejects later update backend %ld", (long)backend);
				MAD_PASS(MADTestErrorMatches(later, MADStreamingSHA256ErrorInputTooLong),
						 "later update keeps InputTooLong backend %ld", (long)backend);
				MAD_PASS(hasher.byteCount == 3, "later update leaves byteCount unchanged backend %ld", (long)backend);
			}
		}
	}
	free(twoMiB);
}

static void testInjectedBackendFailureStickyWithNullError(void) {
	const size_t chunk = (size_t)1 << 20;
	uint8_t *twoMiB = MADTestPatternAlloc(2 * chunk);
	MAD_PASS(twoMiB != NULL, "backend fault-injection buffer allocated");
	if (twoMiB == NULL) return;
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];

		// Update failure reported with error:NULL stays terminal.
		MADTestFaultySHA256 *hasher = [[MADTestFaultySHA256 alloc] initWithBackend:backend error:NULL];
		MAD_PASS(hasher != nil, "update-failure faulty hasher backend %ld initializes", (long)backend);
		if (hasher != nil) {
			[hasher setFailFeedOnCall:2];
			[hasher setFailFinish:NO injectStatus:YES status:-4242];
			BOOL updated = [hasher updateWithBytes:twoMiB length:2 * chunk error:NULL];
			MAD_PASS(!updated, "injected update failure with error:NULL returns NO backend %ld", (long)backend);
			MAD_PASS([hasher feedCalls] == 2, "injected update failure reached second chunk backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 0, "injected update failure does not finalize backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == chunk, "injected update failure keeps processed byteCount backend %ld", (long)backend);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "injected update failure stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorProcessingFailed),
					 "injected update failure reports ProcessingFailed backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorSystemCodeEquals(error, -4242),
					 "injected update failure preserves system code backend %ld", (long)backend);
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == chunk,
					 "injected update failure preserves observed count backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 0, "failed update stream never reaches finalization backend %ld", (long)backend);
			NSError *later = nil;
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:&later],
					 "injected update failure rejects later update backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(later, MADStreamingSHA256ErrorProcessingFailed),
					 "later update keeps ProcessingFailed backend %ld", (long)backend);
			MAD_PASS(MADTestErrorSystemCodeEquals(later, -4242),
					 "later update preserves original system code backend %ld", (long)backend);
			MAD_PASS(error != nil && [later isEqual:error],
					 "later update returns the original processing error backend %ld", (long)backend);
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "injected update failure rejects error:NULL update backend %ld", (long)backend);
			MAD_PASS([hasher feedCalls] == 2, "failed update never re-enters the backend backend %ld", (long)backend);
			MAD_PASS([hasher finalizeDigestWithError:NULL] == nil,
					 "injected update failure rejects error:NULL finalize backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 0, "error:NULL finalize never re-enters the backend backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == chunk, "injected update failure keeps byteCount backend %ld", (long)backend);
		}

		// Finalization failure reported with error:NULL stays terminal and never
		// re-enters the released backend.
		hasher = [[MADTestFaultySHA256 alloc] initWithBackend:backend error:NULL];
		MAD_PASS(hasher != nil, "finalize-failure faulty hasher backend %ld initializes", (long)backend);
		if (hasher != nil) {
			[hasher setFailFeedOnCall:2];
			MAD_PASS([hasher updateWithBytes:"abc" length:3 error:NULL],
					 "pre-finalize update with error:NULL backend %ld", (long)backend);
			MAD_PASS([hasher feedCalls] == 1, "pre-finalize update feeds once backend %ld", (long)backend);
			[hasher setFailFinish:YES injectStatus:YES status:-4343];
			MAD_PASS([hasher finalizeDigestWithError:NULL] == nil,
					 "injected finalize failure with error:NULL returns nil backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 1, "injected finalize failure attempted once backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == 3, "injected finalize failure keeps byteCount backend %ld", (long)backend);
			NSError *error = nil;
			NSData *digest = [hasher finalizeDigestWithError:&error];
			MAD_PASS(digest == nil, "injected finalize failure stream returns no digest backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorProcessingFailed),
					 "injected finalize failure reports ProcessingFailed backend %ld: %s",
					 (long)backend, MADTestErrorText(error));
			MAD_PASS(MADTestErrorSystemCodeEquals(error, -4343),
					 "injected finalize failure preserves system code backend %ld", (long)backend);
			MAD_PASS(MADTestErrorCount(error, MADStreamingSHA256ObservedByteCountErrorKey) == 3,
					 "injected finalize failure preserves observed count backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 1, "repeated finalize does not re-enter released backend backend %ld", (long)backend);
			NSError *later = nil;
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:&later],
					 "injected finalize failure rejects later update backend %ld", (long)backend);
			MAD_PASS(MADTestErrorMatches(later, MADStreamingSHA256ErrorProcessingFailed),
					 "later update keeps ProcessingFailed backend %ld", (long)backend);
			MAD_PASS(MADTestErrorSystemCodeEquals(later, -4343),
					 "later update preserves original finalize system code backend %ld", (long)backend);
			MAD_PASS(error != nil && [later isEqual:error],
					 "later update returns the original finalize error backend %ld", (long)backend);
			MAD_PASS([hasher feedCalls] == 1, "failed finalize stream accepts no additional bytes backend %ld", (long)backend);
			MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL],
					 "injected finalize failure rejects error:NULL update backend %ld", (long)backend);
			MAD_PASS([hasher feedCalls] == 1, "error:NULL update accepts no bytes backend %ld", (long)backend);
			MAD_PASS([hasher finalizeDigestWithError:NULL] == nil,
					 "injected finalize failure rejects error:NULL repeat backend %ld", (long)backend);
			MAD_PASS([hasher finishCalls] == 1, "error:NULL repeat never re-enters released backend backend %ld", (long)backend);
			MAD_PASS(hasher.byteCount == 3, "injected finalize failure keeps byteCount unchanged backend %ld", (long)backend);
		}
	}
	free(twoMiB);
}

static void testOneShotFinalizeAndProgrammerErrors(void) {
	NSError *error = nil;
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPlatform error:&error];
	MAD_PASS(hasher != nil, "one-shot hasher initializes: %s", MADTestErrorText(error));
	if (hasher != nil) {
		MAD_PASS([hasher updateWithBytes:"abc" length:3 error:&error], "abc update succeeds");
		MAD_PASS(hasher.byteCount == 3, "abc byteCount is 3");
		MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:&error]), MADTestABCHex, "abc digest");
		MAD_PASS(error == nil, "successful finalize leaves error nil");
		NSError *secondError = nil;
		NSData *secondDigest = [hasher finalizeDigestWithError:&secondError];
		MAD_PASS(secondDigest == nil, "second finalize returns no digest");
		MAD_PASS(MADTestErrorMatches(secondError, MADStreamingSHA256ErrorAlreadyFinalized), "second finalize error code");
		MAD_PASS(hasher.byteCount == 3, "byteCount is unchanged after finalize");
		NSError *updateError = nil;
		MAD_PASS(![hasher updateWithBytes:"x" length:1 error:&updateError], "update after finalize returns NO");
		MAD_PASS(MADTestErrorMatches(updateError, MADStreamingSHA256ErrorAlreadyFinalized), "update after finalize error code");
		MAD_PASS(![hasher updateWithBytes:"x" length:1 error:NULL], "update after finalize error:NULL returns NO");
	}

	// Cancellation during a zero-length update poisons the stream.
	hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:NULL];
	MAD_PASS(hasher != nil, "zero-length cancellation hasher initializes");
	if (hasher != nil) {
		NSError *cancelError = nil;
		MAD_PASS(![hasher updateWithBytes:"" length:0 cancellation:^BOOL { return YES; } error:&cancelError],
				 "zero-length update polls cancellation");
		MAD_PASS(MADTestErrorMatches(cancelError, MADStreamingSHA256ErrorCancelled), "zero-length cancellation code");
		MAD_PASS(hasher.byteCount == 0, "zero-length cancellation leaves byteCount 0");
		NSError *finalError = nil;
		MAD_PASS([hasher finalizeDigestWithError:&finalError] == nil, "failed stream never produces a digest");
		MAD_PASS(MADTestErrorMatches(finalError, MADStreamingSHA256ErrorCancelled), "failed stream error is sticky");
	}

	// NULL bytes with zero length is harmless; NULL with length is a programmer error.
	hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:NULL];
	MAD_PASS(hasher != nil, "literal hasher initializes");
	if (hasher != nil) {
		MAD_PASS([hasher updateWithBytes:NULL length:0 error:NULL], "NULL with zero length is accepted");
		MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:NULL]), MADTestEmptyHex, "empty digest via NULL zero update");
	}

	MAD_THROWS_NAMED(({
		MADStreamingSHA256 *bad = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:NULL];
		(void)[bad updateWithBytes:NULL length:1 error:NULL];
	}), NSInvalidArgumentException, "NULL bytes with length > 0 raises");
	MADStreamingSHA256 *nilDataHasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPortable error:NULL];
	NSData *nilData = nil;
	MAD_THROWS_NAMED((void)[nilDataHasher updateWithData:nilData error:NULL],
					 NSInvalidArgumentException, "nil data raises");
	MAD_THROWS_NAMED(({
		(void)[MADStreamingSHA256 digestOfDescriptor:-1 expectedLength:0 hasExpectedLength:NO
											 backend:MADStreamingSHA256BackendPortable cancellation:nil
								 observedByteCount:NULL error:NULL];
	}), NSInvalidArgumentException, "negative descriptor raises");
	MAD_THROWS_NAMED(({
		(void)[[MADStreamingSHA256 alloc] initWithBackend:(MADStreamingSHA256Backend)99 error:NULL];
	}), NSInvalidArgumentException, "unknown backend value raises");
}

static const size_t MADTestConcurrentLengths[4] = { 0, 3, 256, 1000 };
static NSString * const MADTestConcurrentExpected[4] = {
	@"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
	@"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
	@"8e5ed1e6474d39bf1594411085e7a50c15aabaa768e633ebf0960ce20e84e336",
	@"608e080fde320bdf980b21746fc8882c1b0211bd8d68b212a568a6cabf0e41bd",
};

static void testConcurrentIndependentInstances(void) {
	const size_t tasks = 16;
	BOOL *results = (BOOL *)calloc(tasks, sizeof(BOOL));
	MAD_PASS(results != NULL, "concurrent result array allocated");
	if (results == NULL) return;
	dispatch_apply(tasks, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t iteration) {
		size_t which = iteration % 4;
		size_t length = MADTestConcurrentLengths[which];
		uint8_t *bytes = NULL;
		if (which == 1) {
			bytes = (uint8_t *)malloc(3);
			memcpy(bytes, "abc", 3);
		} else {
			bytes = MADTestPatternAlloc(length);
		}
		MADStreamingSHA256Backend backend = (iteration % 2 == 0)
			? MADStreamingSHA256BackendPortable
			: MADStreamingSHA256BackendPlatform;
		NSError *error = nil;
		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
		BOOL ok = (hasher != nil);
		if (ok && length > 0) {
			size_t chunk = (length > 7) ? 7 : length;
			size_t offset = 0;
			while (offset < length && ok) {
				size_t take = length - offset;
				if (take > chunk) take = chunk;
				ok = [hasher updateWithBytes:bytes + offset length:take error:&error];
				offset += take;
				chunk = chunk == 1 ? 2 : chunk + 1;
			}
		}
		NSData *digest = ok ? [hasher finalizeDigestWithError:&error] : nil;
		NSString *hex = MADTestHex(digest);
		results[iteration] = ok && digest != nil && [hex isEqualToString:MADTestConcurrentExpected[which]];
		if (bytes != NULL) free(bytes);
	});
	for (size_t i = 0; i < tasks; i++) {
		MAD_PASS(results[i], "concurrent independent instance %zu produced the expected digest", i);
	}
	free(results);
}

static void testLargeStreamingGeneratedInput(void) {
	const size_t length = 4 * 1024 * 1024;
	uint8_t *bytes = MADTestPatternAlloc(length);
	MAD_PASS(bytes != NULL, "4 MiB pattern allocated");
	if (bytes == NULL) return;
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t index = 0; index < 2; index++) {
		MADStreamingSHA256Backend backend = backends[index];
		NSError *error = nil;
		MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&error];
		MAD_PASS(hasher != nil, "large hasher initializes backend %ld", (long)backend);
		if (hasher == nil) continue;
		const size_t chunk = (size_t)1 << 20;
		BOOL ok = YES;
		for (size_t offset = 0; offset < length; offset += chunk) {
			if (![hasher updateWithBytes:bytes + offset length:chunk error:&error]) { ok = NO; break; }
		}
		MAD_PASS(ok, "4 MiB in 1 MiB chunks backend %ld: %s", (long)backend, MADTestErrorText(error));
		MAD_PASS(hasher.byteCount == length, "4 MiB byteCount backend %ld", (long)backend);
		MAD_PASS_EQUAL(MADTestHex([hasher finalizeDigestWithError:&error]), MADTestP4MiBHex,
					   "4 MiB generated digest backend %ld", (long)backend);
	}
	// One large update call is chunked internally and yields the same digest.
	NSError *error = nil;
	MADStreamingSHA256 *single = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPlatform error:&error];
	MAD_PASS(single != nil, "single-call large hasher initializes");
	if (single != nil) {
		MAD_PASS([single updateWithBytes:bytes length:length error:&error], "single 4 MiB update succeeds: %s", MADTestErrorText(error));
		MAD_PASS_EQUAL(MADTestHex([single finalizeDigestWithError:&error]), MADTestP4MiBHex, "single 4 MiB update digest");
	}
	NSString *path = MADTestTempPath("large");
	MAD_PASS(MADTestWriteFile(path, bytes, length), "4 MiB fixture written");
	for (size_t index = 0; index < 2; index++) {
		int descriptor = MADTestOpenFile(path, MADTEST_O_RDONLY);
		MAD_PASS(descriptor >= 0, "4 MiB fixture opens");
		if (descriptor < 0) continue;
		uint64_t observed = 0;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor expectedLength:length hasExpectedLength:YES
														backend:backends[index] cancellation:nil observedByteCount:&observed error:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestP4MiBHex, "4 MiB descriptor digest backend %ld", (long)backends[index]);
		MAD_PASS(observed == length, "4 MiB descriptor observed count backend %ld", (long)backends[index]);
		close(descriptor);
	}
	MADTestRemoveFile(path);
	free(bytes);
}

static void testFourGiBGeneratedStreamOptIn(void) {
	NSString *flag = NSProcessInfo.processInfo.environment[@"MAD_SHA256_LARGE_TEST"];
	MAD_SKIP(![flag isEqualToString:@"1"],
			 @"Set MAD_SHA256_LARGE_TEST=1 to run the 4 GiB generated streaming boundary test.");
	const uint64_t total = (uint64_t)4 * 1024ULL * 1024ULL * 1024ULL + 1ULL;
	const size_t chunk = (size_t)1 << 20;
	uint8_t *block = MADTestPatternAlloc(chunk);
	MAD_PASS(block != NULL, "1 MiB generated block allocated");
	if (block == NULL) return;
	NSError *error = nil;
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendPlatform error:&error];
	MAD_PASS(hasher != nil, "4 GiB hasher initializes: %s", MADTestErrorText(error));
	if (hasher != nil) {
		BOOL ok = YES;
		for (uint64_t iteration = 0; iteration < (total - 1) / chunk; iteration++) {
			if (![hasher updateWithBytes:block length:chunk error:&error]) { ok = NO; break; }
		}
		if (ok) {
			ok = [hasher updateWithBytes:block length:1 error:&error];
		}
		MAD_PASS(ok, "4 GiB + 1 generated stream updates succeed: %s", MADTestErrorText(error));
		MAD_PASS(hasher.byteCount == total, "4 GiB + 1 byteCount is exact uint64_t (%llu)",
				 (unsigned long long)hasher.byteCount);
		NSData *digest = [hasher finalizeDigestWithError:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), MADTestP4GiBPlus1Hex, "4 GiB + 1 generated digest");
	}
	free(block);
}

static void testWindowsDescriptorModesPreserved(void) {
#if defined(_WIN32)
	const uint8_t bytes[] = { 0x41, 0x42, 0x0d, 0x0a, 0x43, 0x1a, 0x44, 0x00, 0xff, 0x45 };
	NSString * const rawHex = @"1b00a8a9dae979a3020b7d3caa19ce832270d5368327a4ff277cf56c2a4ab461";
	NSString *path = MADTestTempPath("descriptor-modes");
	MAD_PASS(MADTestWriteFile(path, bytes, sizeof(bytes)), "descriptor-mode fixture written");
	int modeFlags[] = { _O_BINARY, _O_TEXT, _O_WTEXT, _O_U16TEXT, _O_U8TEXT };
	const char *modeNames[] = { "_O_BINARY", "_O_TEXT", "_O_WTEXT", "_O_U16TEXT", "_O_U8TEXT" };
	MADStreamingSHA256Backend backends[2] = { MADStreamingSHA256BackendPortable,
		MADStreamingSHA256BackendPlatform };
	for (size_t modeIndex = 0; modeIndex < 5; modeIndex++) {
		int flags = _O_RDONLY | modeFlags[modeIndex];
		const char *modeName = modeNames[modeIndex];

		// Baseline: what does this CRT mode report and return through _read?
		int baselineDescriptor = MADTestOpenFileWindowsFlags(path, flags);
		MAD_PASS(baselineDescriptor >= 0, "baseline %s descriptor opens", modeName);
		if (baselineDescriptor < 0) continue;
		int baselineMode = _setmode(baselineDescriptor, _O_BINARY);
		MAD_PASS(baselineMode >= 0, "baseline %s mode query succeeds", modeName);
		MAD_PASS(baselineMode >= 0 && _setmode(baselineDescriptor, baselineMode) == _O_BINARY,
				 "baseline %s mode query restores the original mode", modeName);
		MAD_PASS(MADTestSeek(baselineDescriptor, 0, SEEK_SET) == 0, "baseline %s rewinds", modeName);
		uint8_t baselineBytes[64];
		memset(baselineBytes, 0, sizeof(baselineBytes));
		int baselineCount = _read(baselineDescriptor, baselineBytes, (unsigned int)sizeof(baselineBytes));
		MAD_PASS(baselineCount >= 0, "baseline %s _read succeeds", modeName);
		_close(baselineDescriptor);

		for (size_t backendIndex = 0; backendIndex < 2; backendIndex++) {
			MADStreamingSHA256Backend backend = backends[backendIndex];
			int descriptor = MADTestOpenFileWindowsFlags(path, flags);
			MAD_PASS(descriptor >= 0, "%s descriptor opens backend %ld", modeName, (long)backend);
			if (descriptor < 0) continue;

			int beforeMode = _setmode(descriptor, _O_BINARY);
			MAD_PASS(beforeMode == baselineMode, "%s initial mode matches baseline backend %ld (0x%x vs 0x%x)",
					 modeName, (long)backend, (unsigned)beforeMode, (unsigned)baselineMode);
			MAD_PASS(beforeMode >= 0 && _setmode(descriptor, beforeMode) == _O_BINARY,
					 "%s initial mode restored backend %ld", modeName, (long)backend);

			// Verify translation before hashing, then rewind for raw hashing.
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0,
					 "%s descriptor rewinds before hashing backend %ld", modeName, (long)backend);
			uint8_t beforeBytes[64];
			memset(beforeBytes, 0, sizeof(beforeBytes));
			int beforeCount = _read(descriptor, beforeBytes, (unsigned int)sizeof(beforeBytes));
			MAD_PASS(beforeCount == baselineCount && (beforeCount <= 0
					 || memcmp(beforeBytes, baselineBytes, (size_t)beforeCount) == 0),
					 "%s CRT translation matches baseline before hashing backend %ld", modeName, (long)backend);
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0,
					 "%s descriptor rewinds after baseline read backend %ld", modeName, (long)backend);

			uint64_t observed = 999;
			NSError *error = nil;
			NSData *digest = [MADStreamingSHA256 digestOfDescriptor:descriptor
															 expectedLength:(uint64_t)sizeof(bytes)
															hasExpectedLength:YES
																	backend:backend
															 cancellation:nil
														observedByteCount:&observed
																  error:&error];
			MAD_PASS_EQUAL(MADTestHex(digest), rawHex,
						   "%s hashes untranslated raw bytes backend %ld: %s",
						   modeName, (long)backend, MADTestErrorText(error));
			MAD_PASS(observed == sizeof(bytes), "%s observed raw byte count backend %ld", modeName, (long)backend);
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == (long long)sizeof(bytes),
					 "%s success leaves shared offset at EOF backend %ld", modeName, (long)backend);

			// The descriptor remains open, usable, in its original mode and translation.
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0,
					 "%s descriptor can be rewound after success backend %ld", modeName, (long)backend);
			uint8_t afterBytes[64];
			memset(afterBytes, 0, sizeof(afterBytes));
			int afterCount = _read(descriptor, afterBytes, (unsigned int)sizeof(afterBytes));
			MAD_PASS(afterCount == baselineCount && (afterCount <= 0
					 || memcmp(afterBytes, baselineBytes, (size_t)afterCount) == 0),
					 "%s CRT translation unchanged after success backend %ld", modeName, (long)backend);
			int afterMode = _setmode(descriptor, _O_BINARY);
			MAD_PASS(afterMode == baselineMode, "%s CRT mode unchanged after success backend %ld (0x%x vs 0x%x)",
					 modeName, (long)backend, (unsigned)afterMode, (unsigned)baselineMode);
			MAD_PASS(afterMode >= 0 && _setmode(descriptor, afterMode) == _O_BINARY,
					 "%s CRT mode restored after success check backend %ld", modeName, (long)backend);
			_close(descriptor);

			// A rejected operation (expected length mismatch) also preserves mode,
			// offset semantics and translation usability.
			descriptor = MADTestOpenFileWindowsFlags(path, flags);
			MAD_PASS(descriptor >= 0, "%s rejection descriptor opens backend %ld", modeName, (long)backend);
			if (descriptor < 0) continue;
			observed = 999;
			error = nil;
			digest = [MADStreamingSHA256 digestOfDescriptor:descriptor
														 expectedLength:(uint64_t)sizeof(bytes) + 1ULL
														 hasExpectedLength:YES
																  backend:backend
															 cancellation:nil
													 observedByteCount:&observed
																 error:&error];
			MAD_PASS(digest == nil, "%s rejected expected length returns no digest backend %ld", modeName, (long)backend);
			MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorPrematureEndOfInput),
					 "%s rejected expected length reports premature EOF backend %ld: %s",
					 modeName, (long)backend, MADTestErrorText(error));
			MAD_PASS(observed == sizeof(bytes), "%s rejected operation observed count backend %ld", modeName, (long)backend);
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_CUR) == (long long)sizeof(bytes),
					 "%s rejected operation leaves offset at EOF backend %ld", modeName, (long)backend);
			MAD_PASS(MADTestSeek(descriptor, 0, SEEK_SET) == 0,
					 "%s rejected descriptor can be rewound backend %ld", modeName, (long)backend);
			uint8_t rejectedBytes[64];
			memset(rejectedBytes, 0, sizeof(rejectedBytes));
			int rejectedCount = _read(descriptor, rejectedBytes, (unsigned int)sizeof(rejectedBytes));
			MAD_PASS(rejectedCount == baselineCount && (rejectedCount <= 0
					 || memcmp(rejectedBytes, baselineBytes, (size_t)rejectedCount) == 0),
					 "%s CRT translation unchanged after rejection backend %ld", modeName, (long)backend);
			int rejectedMode = _setmode(descriptor, _O_BINARY);
			MAD_PASS(rejectedMode == baselineMode, "%s CRT mode unchanged after rejection backend %ld (0x%x vs 0x%x)",
					 modeName, (long)backend, (unsigned)rejectedMode, (unsigned)baselineMode);
			MAD_PASS(rejectedMode >= 0 && _setmode(descriptor, rejectedMode) == _O_BINARY,
					 "%s CRT mode restored after rejection check backend %ld", modeName, (long)backend);
			_close(descriptor);
		}
	}

	// A write-only text-mode descriptor still fails as a read error and keeps its mode.
	int writeDescriptor = MADTestOpenFileWindowsFlags(path, _O_WRONLY | _O_TEXT);
	MAD_PASS(writeDescriptor >= 0, "write-only text-mode descriptor opens");
	if (writeDescriptor >= 0) {
		uint64_t observed = 999;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:writeDescriptor
														 expectedLength:(uint64_t)sizeof(bytes)
														 hasExpectedLength:YES
																  backend:MADStreamingSHA256BackendAutomatic
															 cancellation:nil
													 observedByteCount:&observed
																 error:&error];
		MAD_PASS(digest == nil, "write-only text-mode descriptor returns no digest");
		MAD_PASS(MADTestErrorMatches(error, MADStreamingSHA256ErrorReadFailed),
				 "write-only text-mode descriptor reports ReadFailed: %s", MADTestErrorText(error));
		MAD_PASS(observed == 0, "write-only text-mode descriptor reads nothing");
		if (error != nil) {
			uint64_t code = MADTestErrorCount(error, MADStreamingSHA256SystemErrorCodeErrorKey);
			MAD_PASS(code != UINT64_MAX && code != 0, "write-only read failure carries system error code");
			MAD_PASS([error.userInfo[NSUnderlyingErrorKey] isKindOfClass:[NSError class]],
					 "write-only read failure preserves an underlying NSError");
		}
		int writeMode = _setmode(writeDescriptor, _O_BINARY);
		MAD_PASS(writeMode == _O_TEXT, "write-only text-mode descriptor mode unchanged after read failure");
		MAD_PASS(writeMode >= 0 && _setmode(writeDescriptor, writeMode) == _O_BINARY,
				 "write-only text-mode descriptor mode restored");
		_close(writeDescriptor);
	}

	// Text-mode pipe: raw bytes are hashed through EOF (ERROR_BROKEN_PIPE) without
	// changing the pipe descriptor's CRT mode.
	int pipeDescriptors[2] = { -1, -1 };
	if (_pipe(pipeDescriptors, 65536, _O_TEXT) == 0) {
		int pipeMode = _setmode(pipeDescriptors[0], _O_BINARY);
		MAD_PASS(pipeMode == _O_TEXT, "text-mode pipe opens in text mode");
		MAD_PASS(pipeMode >= 0 && _setmode(pipeDescriptors[0], pipeMode) == _O_BINARY,
				 "text-mode pipe mode restored");
		HANDLE writeHandle = (HANDLE)_get_osfhandle(pipeDescriptors[1]);
		DWORD written = 0;
		BOOL wrote = writeHandle != INVALID_HANDLE_VALUE
			&& WriteFile(writeHandle, bytes, (DWORD)sizeof(bytes), &written, NULL);
		MAD_PASS(wrote && written == sizeof(bytes), "raw bytes written to text-mode pipe");
		_close(pipeDescriptors[1]);
		uint64_t observed = 999;
		NSError *error = nil;
		NSData *digest = [MADStreamingSHA256 digestOfDescriptor:pipeDescriptors[0]
														 expectedLength:0
														 hasExpectedLength:NO
																  backend:MADStreamingSHA256BackendAutomatic
															 cancellation:nil
													 observedByteCount:&observed
																 error:&error];
		MAD_PASS_EQUAL(MADTestHex(digest), rawHex, "text-mode pipe hashes raw bytes through EOF: %s",
					   MADTestErrorText(error));
		MAD_PASS(observed == sizeof(bytes), "text-mode pipe observed raw byte count");
		int pipeAfterMode = _setmode(pipeDescriptors[0], _O_BINARY);
		MAD_PASS(pipeAfterMode == _O_TEXT, "text-mode pipe mode unchanged after hashing");
		if (pipeAfterMode >= 0) _setmode(pipeDescriptors[0], pipeAfterMode);
		_close(pipeDescriptors[0]);
	} else {
		MAD_PASS(NO, "text-mode pipe created");
	}
	MADTestRemoveFile(path);
#else
	// POSIX descriptors have no CRT text/binary translation mode.
#endif
}

@interface MADStreamingSHA256Tests : XCTestCase
@end

@implementation MADStreamingSHA256Tests

- (void)testKnownAnswerVectors {
	testKnownAnswerVectors();
}

- (void)testEmptyInput {
	testEmptyInput();
}

- (void)testSingleByteAndMultiBlockInput {
	testSingleByteAndMultiBlockInput();
}

- (void)testBlockAndPaddingBoundaries {
	testBlockAndPaddingBoundaries();
}

- (void)testEmbeddedZeroBytesAndBinaryData {
	testEmbeddedZeroBytesAndBinaryData();
}

- (void)testIncrementalChunkBoundaries {
	testIncrementalChunkBoundaries();
}

- (void)testBackendEquivalenceAndSelection {
	testBackendEquivalenceAndSelection();
}

- (void)testDescriptorExpectedLengthSemantics {
	testDescriptorExpectedLengthSemantics();
}

- (void)testDescriptorOffsetOwnershipAndLifetime {
	testDescriptorOffsetOwnershipAndLifetime();
}

- (void)testDescriptorShortReadsFromPipe {
	testDescriptorShortReadsFromPipe();
}

- (void)testDescriptorReadFailure {
	testDescriptorReadFailure();
}

- (void)testCancellationAndStickyFailure {
	testCancellationAndStickyFailure();
}

- (void)testTerminalFailureWithNullError {
	testTerminalFailureWithNullError();
}

- (void)testInjectedBackendFailureStickyWithNullError {
	testInjectedBackendFailureStickyWithNullError();
}

- (void)testOneShotFinalizeAndProgrammerErrors {
	testOneShotFinalizeAndProgrammerErrors();
}

- (void)testConcurrentIndependentInstances {
	testConcurrentIndependentInstances();
}

- (void)testLargeStreamingGeneratedInput {
	testLargeStreamingGeneratedInput();
}

- (void)testFourGiBGeneratedStreamOptIn {
	testFourGiBGeneratedStreamOptIn();
}

- (void)testWindowsDescriptorModesPreserved {
	testWindowsDescriptorModesPreserved();
}

@end
