//
//  MADStreamingSHA256.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Streaming SHA-256 over the platform backend (CommonCrypto, OpenSSL EVP or
//  CNG BCrypt) or the portable MADSHA256 implementation.  See the header for
//  the backend, descriptor, cancellation and failure contract.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSString.h>

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include <bcrypt.h>
#else
#include <unistd.h>
#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
#elif defined(MAD_HAVE_OPENSSL_EVP)
#include <openssl/err.h>
#include <openssl/evp.h>
#endif
#endif

NSString * const MADStreamingSHA256ErrorDomain = @"com.everydayapps.mad.sha256";
NSString * const MADStreamingSHA256ExpectedByteCountErrorKey = @"MADStreamingSHA256ExpectedByteCount";
NSString * const MADStreamingSHA256ObservedByteCountErrorKey = @"MADStreamingSHA256ObservedByteCount";
NSString * const MADStreamingSHA256SystemErrorCodeErrorKey = @"MADStreamingSHA256SystemErrorCode";
const uint64_t MADStreamingSHA256MaximumInputBytes = UINT64_MAX / 8ULL;

static const size_t MADStreamingSHA256ChunkSize = (size_t)1 << 20;	// 1 MiB

static BOOL MADStreamingSHA256PlatformBackendCompiledIn(void) {
#if defined(__APPLE__) || defined(_WIN32) || defined(MAD_HAVE_OPENSSL_EVP)
	return YES;
#else
	return NO;
#endif
}

static NSError *MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCode code,
											NSString *message,
											BOOL hasExpected,
											uint64_t expected,
											BOOL hasObserved,
											uint64_t observed,
											BOOL hasSystemCode,
											long long systemCode,
											NSError * _Nullable underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (hasExpected) {
		userInfo[MADStreamingSHA256ExpectedByteCountErrorKey] =
			[NSNumber numberWithUnsignedLongLong:expected];
	}
	if (hasObserved) {
		userInfo[MADStreamingSHA256ObservedByteCountErrorKey] =
			[NSNumber numberWithUnsignedLongLong:observed];
	}
	if (hasSystemCode) {
		userInfo[MADStreamingSHA256SystemErrorCodeErrorKey] =
			[NSNumber numberWithLongLong:systemCode];
	}
	if (underlying != nil) {
		userInfo[NSUnderlyingErrorKey] = underlying;
	}
	return [NSError errorWithDomain:MADStreamingSHA256ErrorDomain code:code userInfo:userInfo];
}

static NSError *MADStreamingSHA256AlreadyFinalizedError(void) {
	return MADStreamingSHA256MakeError(MADStreamingSHA256ErrorAlreadyFinalized,
									   @"The SHA-256 stream was already finalized.",
									   NO, 0, NO, 0, NO, 0, nil);
}

/// Reads up to `length` bytes (at most 1 MiB) from the caller-owned descriptor.
/// Returns the byte count (0 at EOF) or -1 on failure/cancellation; EINTR is
/// retried unless the cancellation block asks to stop.
static int MADStreamingSHA256ReadDescriptor(int descriptor,
											uint8_t *buffer,
											size_t length,
											int *systemError,
											BOOL *cancelled,
											BOOL (^ _Nullable cancellation)(void)) {
	for (;;) {
#if defined(_WIN32)
		int result = _read(descriptor, buffer, (unsigned int)length);
		if (result >= 0) {
			return result;
		}
		int errorCode = errno;
#else
		ssize_t result = read(descriptor, buffer, length);
		if (result >= 0) {
			return (int)result;	// length <= 1 MiB
		}
		int errorCode = errno;
#endif
#ifdef EINTR
		if (errorCode == EINTR) {
			if (cancellation != NULL && cancellation()) {
				*cancelled = YES;
				return -1;
			}
			continue;
		}
#endif
		*systemError = errorCode;
		return -1;
	}
}

#if defined(_WIN32)
/// The CRT applies text/wide translations in _read(); hashing raw bytes from
/// such a descriptor would silently hash transformed data.  Confirm the mode
/// is binary, restoring the previous mode before refusing a non-binary one.
static BOOL MADStreamingSHA256PrepareBinaryDescriptor(int descriptor, NSError * _Nullable __autoreleasing * _Nullable error) {
	int previousMode = _setmode(descriptor, _O_BINARY);
	if (previousMode < 0) {
		int systemError = errno;
		NSError *underlying = systemError != 0
			? [NSError errorWithDomain:NSPOSIXErrorDomain code:systemError userInfo:nil]
			: nil;
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorReadFailed,
												 @"The descriptor cannot be used for reading.",
												 NO, 0, YES, 0, YES, systemError, underlying);
		}
		return NO;
	}
	if (previousMode != _O_BINARY) {
		(void)_setmode(descriptor, previousMode);
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorDescriptorNotBinary,
												 @"The descriptor is not in binary mode; reopen it with _O_BINARY to hash raw bytes.",
												 NO, 0, YES, 0, NO, 0, nil);
		}
		return NO;
	}
	return YES;
}
#endif

@implementation MADStreamingSHA256 {
	MADStreamingSHA256Backend _backend;
	uint64_t _byteCount;
	BOOL _finalized;
	NSError *_failure;
	MADSHA256 *_portableHasher;
#if defined(__APPLE__)
	CC_SHA256_CTX _commonCryptoContext;
#elif defined(_WIN32)
	BCRYPT_ALG_HANDLE _bcryptAlgorithm;
	BCRYPT_HASH_HANDLE _bcryptHash;
	PUCHAR _bcryptObject;
	ULONG _bcryptObjectLength;
#elif defined(MAD_HAVE_OPENSSL_EVP)
	EVP_MD_CTX *_evpContext;
#endif
}

- (void)releaseBackendResources {
#if defined(_WIN32)
	if (_bcryptHash != NULL) {
		BCryptDestroyHash(_bcryptHash);
		_bcryptHash = NULL;
	}
	if (_bcryptAlgorithm != NULL) {
		BCryptCloseAlgorithmProvider(_bcryptAlgorithm, 0);
		_bcryptAlgorithm = NULL;
	}
	if (_bcryptObject != NULL) {
		free(_bcryptObject);
		_bcryptObject = NULL;
		_bcryptObjectLength = 0;
	}
#elif defined(MAD_HAVE_OPENSSL_EVP)
	if (_evpContext != NULL) {
		EVP_MD_CTX_free(_evpContext);
		_evpContext = NULL;
	}
#endif
	if (_portableHasher != nil) {
		_portableHasher = nil;
	}
}

- (void)dealloc {
	[self releaseBackendResources];
}

- (nullable instancetype)initWithBackend:(MADStreamingSHA256Backend)backend
								   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (backend != MADStreamingSHA256BackendAutomatic
		&& backend != MADStreamingSHA256BackendPortable
		&& backend != MADStreamingSHA256BackendPlatform) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADStreamingSHA256 initWithBackend:error:] received unknown backend %ld.",
			(long)backend];
	}
	self = [super init];
	if (self == nil) {
		return nil;
	}
	MADStreamingSHA256Backend resolved = backend;
	if (resolved == MADStreamingSHA256BackendAutomatic) {
		resolved = MADStreamingSHA256PlatformBackendCompiledIn()
			? MADStreamingSHA256BackendPlatform
			: MADStreamingSHA256BackendPortable;
	}
	_backend = resolved;
	if (resolved == MADStreamingSHA256BackendPortable) {
		_portableHasher = [[MADSHA256 alloc] init];
		if (_portableHasher == nil) {
			if (error != NULL) {
				*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
													 @"The portable SHA-256 backend could not be created.",
													 NO, 0, NO, 0, NO, 0, nil);
			}
			return nil;
		}
		return self;
	}
#if defined(__APPLE__)
	if (CC_SHA256_Init(&_commonCryptoContext) != 1) {
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The CommonCrypto SHA-256 backend could not be initialized.",
												 NO, 0, NO, 0, NO, 0, nil);
		}
		return nil;
	}
	return self;
#elif defined(_WIN32)
	NTSTATUS status = BCryptOpenAlgorithmProvider(&_bcryptAlgorithm,
												  BCRYPT_SHA256_ALGORITHM,
												  NULL,
												  0);
	if (status < 0) {
		[self releaseBackendResources];
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The CNG BCrypt SHA-256 algorithm provider could not be opened.",
												 NO, 0, NO, 0, YES, (long long)status, nil);
		}
		return nil;
	}
	DWORD objectLength = 0;
	DWORD resultLength = 0;
	status = BCryptGetProperty(_bcryptAlgorithm,
							   BCRYPT_OBJECT_LENGTH,
							   (PUCHAR)&objectLength,
							   (ULONG)sizeof(objectLength),
							   &resultLength,
							   0);
	if (status < 0 || objectLength == 0) {
		[self releaseBackendResources];
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The CNG BCrypt SHA-256 object length could not be read.",
												 NO, 0, NO, 0, YES, (long long)status, nil);
		}
		return nil;
	}
	_bcryptObjectLength = (ULONG)objectLength;
	_bcryptObject = (PUCHAR)malloc((size_t)_bcryptObjectLength);
	if (_bcryptObject == NULL) {
		[self releaseBackendResources];
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The CNG BCrypt SHA-256 state could not be allocated.",
												 NO, 0, NO, 0, NO, 0, nil);
		}
		return nil;
	}
	status = BCryptCreateHash(_bcryptAlgorithm,
							  &_bcryptHash,
							  _bcryptObject,
							  _bcryptObjectLength,
							  NULL,
							  0,
							  0);
	if (status < 0) {
		[self releaseBackendResources];
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The CNG BCrypt SHA-256 hash object could not be created.",
												 NO, 0, NO, 0, YES, (long long)status, nil);
		}
		return nil;
	}
	return self;
#elif defined(MAD_HAVE_OPENSSL_EVP)
	ERR_clear_error();
	_evpContext = EVP_MD_CTX_new();
	if (_evpContext == NULL) {
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The OpenSSL EVP SHA-256 context could not be allocated.",
												 NO, 0, NO, 0, NO, 0, nil);
		}
		return nil;
	}
	if (EVP_DigestInit_ex(_evpContext, EVP_sha256(), NULL) != 1) {
		unsigned long status = ERR_peek_last_error();
		[self releaseBackendResources];
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
												 @"The OpenSSL EVP SHA-256 digest could not be initialized.",
												 NO, 0, NO, 0, YES, (long long)status, nil);
		}
		return nil;
	}
	return self;
#else
	if (error != NULL) {
		*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorBackendUnavailable,
											 @"No platform SHA-256 backend is compiled into this build.",
											 NO, 0, NO, 0, NO, 0, nil);
	}
	[self releaseBackendResources];
	return nil;
#endif
}

// Declared NS_UNAVAILABLE in the header; GNUstep does not diagnose the
// declaration here, so provide the automatic-backend behavior rather than a
// partially initialized object if a caller reaches it.
- (instancetype)init {
	return [self initWithBackend:MADStreamingSHA256BackendAutomatic error:NULL];
}

+ (instancetype)new {
	return [[self alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:NULL];
}

- (MADStreamingSHA256Backend)backend {
	return _backend;
}

- (uint64_t)byteCount {
	return _byteCount;
}

/// Feeds one bounded chunk (at most 1 MiB) to the resolved backend.  Returns
/// NO on backend failure; statusOut/hasStatusOut carry a backend code when one
/// exists.  The caller owns failure state and error construction.
- (BOOL)feedBytes:(const uint8_t *)bytes
		   length:(size_t)length
  systemErrorCode:(long long *)statusOut
	  hasSystemCode:(BOOL *)hasStatusOut {
	*statusOut = 0;
	*hasStatusOut = NO;
	if (_backend == MADStreamingSHA256BackendPortable) {
		[_portableHasher updateWithBytes:bytes length:(NSUInteger)length];
		return YES;
	}
#if defined(__APPLE__)
	if (CC_SHA256_Update(&_commonCryptoContext, bytes, (CC_LONG)length) != 1) {
		return NO;
	}
	return YES;
#elif defined(_WIN32)
	NTSTATUS status = BCryptHashData(_bcryptHash, (PUCHAR)bytes, (ULONG)length, 0);
	if (status < 0) {
		*statusOut = (long long)status;
		*hasStatusOut = YES;
		return NO;
	}
	return YES;
#elif defined(MAD_HAVE_OPENSSL_EVP)
	ERR_clear_error();
	if (EVP_DigestUpdate(_evpContext, bytes, length) != 1) {
		*statusOut = (long long)ERR_peek_last_error();
		*hasStatusOut = YES;
		return NO;
	}
	return YES;
#else
	return NO;
#endif
}

/// Finalizes the backend into a 32-byte digest.  Returns NO on backend
/// failure; statusOut/hasStatusOut carry a backend code when one exists.
- (BOOL)finishDigest:(uint8_t[32])digest
	 systemErrorCode:(long long *)statusOut
		 hasSystemCode:(BOOL *)hasStatusOut {
	*statusOut = 0;
	*hasStatusOut = NO;
	if (_backend == MADStreamingSHA256BackendPortable) {
		NSData *data = [_portableHasher finalizeDigest];
		if (data.length != 32) {
			return NO;
		}
		memcpy(digest, data.bytes, 32);
		return YES;
	}
#if defined(__APPLE__)
	if (CC_SHA256_Final(digest, &_commonCryptoContext) != 1) {
		return NO;
	}
	return YES;
#elif defined(_WIN32)
	NTSTATUS status = BCryptFinishHash(_bcryptHash, digest, 32, 0);
	if (status < 0) {
		*statusOut = (long long)status;
		*hasStatusOut = YES;
		return NO;
	}
	return YES;
#elif defined(MAD_HAVE_OPENSSL_EVP)
	ERR_clear_error();
	if (EVP_DigestFinal_ex(_evpContext, digest, NULL) != 1) {
		*statusOut = (long long)ERR_peek_last_error();
		*hasStatusOut = YES;
		return NO;
	}
	return YES;
#else
	return NO;
#endif
}

- (NSError *)recordFailure:(NSError *)error {
	if (_failure == nil) {
		_failure = error;
	}
	return _failure;
}

- (BOOL)updateWithBytes:(nullable const void *)bytes
				 length:(NSUInteger)length
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self updateWithBytes:bytes
						  length:length
					cancellation:nil
						   error:error];
}

- (BOOL)updateWithBytes:(nullable const void *)bytes
				 length:(NSUInteger)length
		   cancellation:(nullable BOOL (^)(void))cancellation
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (bytes == NULL && length > 0) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADStreamingSHA256 updateWithBytes:length:cancellation:error:] received NULL with length %lu.",
			(unsigned long)length];
	}
	if (_failure != nil) {
		if (error != NULL) {
			*error = _failure;
		}
		return NO;
	}
	if (_finalized) {
		if (error != NULL) {
			*error = MADStreamingSHA256AlreadyFinalizedError();
		}
		return NO;
	}
	if (length > 0) {
		uint64_t requested = (uint64_t)length;
		if (requested > MADStreamingSHA256MaximumInputBytes - _byteCount) {
			NSError *failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorInputTooLong,
														   @"The input exceeds the maximum byte length representable by SHA-256.",
														   NO, 0, YES, _byteCount, NO, 0, nil);
			if (error != NULL) {
				*error = [self recordFailure:failure];
			}
			return NO;
		}
		const uint8_t *cursor = (const uint8_t *)bytes;
		NSUInteger remaining = length;
		while (remaining > 0) {
			if (cancellation != NULL && cancellation()) {
				NSError *failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
															   @"The SHA-256 operation was cancelled before a digest was produced.",
															   NO, 0, YES, _byteCount, NO, 0, nil);
				if (error != NULL) {
					*error = [self recordFailure:failure];
				}
				return NO;
			}
			size_t take = remaining < MADStreamingSHA256ChunkSize
				? (size_t)remaining
				: MADStreamingSHA256ChunkSize;
			long long status = 0;
			BOOL hasStatus = NO;
			if (![self feedBytes:cursor
						  length:take
				 systemErrorCode:&status
				   hasSystemCode:&hasStatus]) {
				NSError *failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
															   @"The SHA-256 backend failed while processing input.",
															   NO, 0, YES, _byteCount, hasStatus, status, nil);
				if (error != NULL) {
					*error = [self recordFailure:failure];
				}
				return NO;
			}
			_byteCount += (uint64_t)take;
			cursor += take;
			remaining -= take;
		}
	}
	if (cancellation != NULL && cancellation()) {
		NSError *failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
													   @"The SHA-256 operation was cancelled before a digest was produced.",
													   NO, 0, YES, _byteCount, NO, 0, nil);
		if (error != NULL) {
			*error = [self recordFailure:failure];
		}
		return NO;
	}
	return YES;
}

- (BOOL)updateWithData:(nonnull NSData *)data
				 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADStreamingSHA256 updateWithData:error:] received nil."];
	}
	return [self updateWithBytes:data.bytes
						  length:data.length
					cancellation:nil
						   error:error];
}

- (nullable NSData *)finalizeDigestWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_failure != nil) {
		if (error != NULL) {
			*error = _failure;
		}
		return nil;
	}
	if (_finalized) {
		if (error != NULL) {
			*error = MADStreamingSHA256AlreadyFinalizedError();
		}
		return nil;
	}
	uint8_t digest[32];
	memset(digest, 0, sizeof(digest));
	long long status = 0;
	BOOL hasStatus = NO;
	BOOL finished = [self finishDigest:digest systemErrorCode:&status hasSystemCode:&hasStatus];
	[self releaseBackendResources];
	if (!finished) {
		NSError *failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
													   @"The SHA-256 backend failed while finalizing the digest.",
													   NO, 0, YES, _byteCount, hasStatus, status, nil);
		if (error != NULL) {
			*error = [self recordFailure:failure];
		}
		return nil;
	}
	_finalized = YES;
	return [NSData dataWithBytes:digest length:sizeof(digest)];
}

+ (nullable NSData *)digestOfDescriptor:(int)descriptor
						 expectedLength:(uint64_t)expectedLength
					 hasExpectedLength:(BOOL)hasExpectedLength
								backend:(MADStreamingSHA256Backend)backend
						   cancellation:(nullable BOOL (^)(void))cancellation
					  observedByteCount:(nullable uint64_t *)observedByteCount
								  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (descriptor < 0) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADStreamingSHA256 digestOfDescriptor:...] received negative descriptor %d.",
			descriptor];
	}
	if (observedByteCount != NULL) {
		*observedByteCount = 0;
	}
	if (hasExpectedLength && expectedLength > MADStreamingSHA256MaximumInputBytes) {
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorInputTooLong,
												 @"The expected byte length exceeds the maximum byte length representable by SHA-256.",
												 YES, expectedLength, YES, 0, NO, 0, nil);
		}
		return nil;
	}
	NSError *initError = nil;
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:backend error:&initError];
	if (hasher == nil) {
		if (error != NULL) {
			*error = initError;
		}
		return nil;
	}
#if defined(_WIN32)
	NSError *modeError = nil;
	if (!MADStreamingSHA256PrepareBinaryDescriptor(descriptor, &modeError)) {
		if (error != NULL) {
			*error = modeError;
		}
		return nil;
	}
#endif
	uint8_t *buffer = (uint8_t *)malloc(MADStreamingSHA256ChunkSize);
	if (buffer == NULL) {
		if (error != NULL) {
			*error = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
												 @"The SHA-256 read buffer could not be allocated.",
												 NO, 0, YES, 0, NO, 0, nil);
		}
		return nil;
	}
	uint64_t observed = 0;
	NSError *failure = nil;
	NSData *digest = nil;
	for (;;) {
		if (cancellation != NULL && cancellation()) {
			failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
												  @"The SHA-256 operation was cancelled before a digest was produced.",
												  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
			break;
		}
		size_t toRead = MADStreamingSHA256ChunkSize;
		BOOL probingBeyondExpected = NO;
		if (hasExpectedLength) {
			uint64_t hashed = hasher.byteCount;
			if (hashed < expectedLength) {
				uint64_t remaining = expectedLength - hashed;
				if (remaining < (uint64_t)toRead) {
					toRead = (size_t)remaining;
				}
			} else {
				toRead = 1;
				probingBeyondExpected = YES;
			}
		}
		int systemError = 0;
		BOOL cancelledDuringRead = NO;
		int count = MADStreamingSHA256ReadDescriptor(descriptor,
													 buffer,
													 toRead,
													 &systemError,
													 &cancelledDuringRead,
													 cancellation);
		if (count < 0) {
			if (cancelledDuringRead) {
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
													  @"The SHA-256 operation was cancelled before a digest was produced.",
													  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
			} else {
				NSError *underlying = nil;
				if (systemError != 0) {
					underlying = [NSError errorWithDomain:NSPOSIXErrorDomain
													 code:systemError
												 userInfo:@{ NSLocalizedDescriptionKey :
													 [NSString stringWithFormat:@"The descriptor read failed with system error %d.", systemError] }];
				}
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorReadFailed,
													  @"Reading from the descriptor failed.",
													  hasExpectedLength, expectedLength, YES, observed,
													  YES, systemError, underlying);
			}
			break;
		}
		if (count == 0) {
			if (hasExpectedLength && hasher.byteCount < expectedLength) {
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorPrematureEndOfInput,
													  @"The input ended before the expected byte count was reached.",
													  YES, expectedLength, YES, observed, NO, 0, nil);
				break;
			}
			if (cancellation != NULL && cancellation()) {
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
													  @"The SHA-256 operation was cancelled before a digest was produced.",
													  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
				break;
			}
			uint8_t digestBytes[32];
			memset(digestBytes, 0, sizeof(digestBytes));
			long long status = 0;
			BOOL hasStatus = NO;
			if (![hasher finishDigest:digestBytes systemErrorCode:&status hasSystemCode:&hasStatus]) {
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
													  @"The SHA-256 backend failed while finalizing the digest.",
													  hasExpectedLength, expectedLength, YES, observed,
													  hasStatus, status, nil);
				break;
			}
			if (cancellation != NULL && cancellation()) {
				failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorCancelled,
													  @"The SHA-256 operation was cancelled before a digest was produced.",
													  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
				break;
			}
			digest = [NSData dataWithBytes:digestBytes length:sizeof(digestBytes)];
			break;
		}
		if (probingBeyondExpected) {
			observed += (uint64_t)count;
			failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorUnexpectedAdditionalBytes,
												  @"The input contains bytes beyond the expected byte count.",
												  YES, expectedLength, YES, observed, NO, 0, nil);
			break;
		}
		observed += (uint64_t)count;
		if ((uint64_t)count > MADStreamingSHA256MaximumInputBytes - hasher.byteCount) {
			failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorInputTooLong,
												  @"The input exceeds the maximum byte length representable by SHA-256.",
												  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
			break;
		}
		long long status = 0;
		BOOL hasStatus = NO;
		if (![hasher feedBytes:buffer
						length:(size_t)count
			   systemErrorCode:&status
				 hasSystemCode:&hasStatus]) {
			failure = MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
												  @"The SHA-256 backend failed while processing input.",
												  hasExpectedLength, expectedLength, YES, observed,
												  hasStatus, status, nil);
			break;
		}
		hasher->_byteCount += (uint64_t)count;
	}
	free(buffer);
	if (observedByteCount != NULL) {
		*observedByteCount = observed;
	}
	if (digest == nil) {
		if (error != NULL) {
			*error = failure ?: MADStreamingSHA256MakeError(MADStreamingSHA256ErrorProcessingFailed,
															  @"The SHA-256 operation did not produce a digest.",
															  hasExpectedLength, expectedLength, YES, observed, NO, 0, nil);
		}
		return nil;
	}
	return digest;
}

@end
