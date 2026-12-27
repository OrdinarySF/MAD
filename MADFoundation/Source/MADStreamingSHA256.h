//
//  MADStreamingSHA256.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Shared streaming SHA-256 (FIPS 180-4) for future result publication and
//  verification (R1.0D1).  It hashes caller-supplied bytes incrementally or a
//  caller-owned open file descriptor with bounded memory, checked byte counts,
//  cooperative cancellation and structured errors.  It performs no file
//  opens, metadata checks or receipt handling itself; R1.0D2+ consumers own
//  those contracts.
//
//  Backend selection and fallback rules
//  ------------------------------------
//  The backend is fixed when an instance is created and never switches during
//  an operation:
//
//    * Apple platforms: CommonCrypto (CC_SHA256_*).
//    * Windows: native CNG BCrypt (BCRYPT_SHA256_ALGORITHM).
//    * Linux: OpenSSL EVP when the framework is compiled with
//      MAD_HAVE_OPENSSL_EVP (the repository Linux build links the existing
//      static OpenSSL it already builds; no new dependency is introduced).
//    * Otherwise, and whenever MADStreamingSHA256BackendPortable is requested:
//      the portable MADSHA256 implementation.
//
//  MADStreamingSHA256BackendAutomatic selects the compiled platform backend
//  when one exists and the portable backend otherwise.
//  MADStreamingSHA256BackendPlatform never falls back: if no platform backend
//  was compiled in, initialization fails with
//  MADStreamingSHA256ErrorBackendUnavailable.  A failure while creating,
//  updating or finalizing a backend (including an initialization failure)
//  is always reported as an error and marks the instance failed; the
//  component never retries the same input on a different backend or turns a
//  processing failure into a successful digest.
//
//  Streaming contract
//  ------------------
//  - Updates may be split at any byte boundary; the digest depends only on
//    the concatenated bytes.  finalizeDigestWithError: may be called once;
//    a later update or finalize returns MADStreamingSHA256ErrorAlreadyFinalized.
//  - byteCount is an exact uint64_t accumulated with checked arithmetic.  The
//    maximum input is MADStreamingSHA256MaximumInputBytes (2^61 - 1 bytes,
//    the largest byte-aligned message whose bit length fits in 64 bits);
//    exceeding it fails with MADStreamingSHA256ErrorInputTooLong.
//  - Any update or finalize failure is sticky: later calls return the same
//    error and never return a digest.  A digest is returned only after a
//    completely successful finalize.
//  - Distinct instances are independent and have no shared mutable digest
//    state or locks.  A single instance is not thread-safe and must not be
//    used concurrently.  The cancellation block is invoked synchronously on
//    the calling thread.
//
//  Descriptor contract (+digestOfDescriptor:...)
//  ---------------------------------------------
//  - The descriptor is a caller-owned open readable POSIX/CRT file descriptor
//    (the same `int` returned by open()/_open()/_pipe()).  The component
//    never opens, closes, duplicates, seeks, rewinds or changes descriptor
//    flags.  The caller retains ownership and may keep using the same file
//    through the same descriptor after success or failure.
//  - Reading starts at the descriptor's current offset and advances it by the
//    bytes read.  No lseek()/SetFilePointer() is issued.  On success the
//    offset is at end of input; on failure it is wherever reading stopped.
//    The caller is responsible for positioning the descriptor first.
//  - On Windows the descriptor must be open in binary mode (_O_BINARY).  A
//    text/wide translation mode is detected and rejected with
//    MADStreamingSHA256ErrorDescriptorNotBinary (the previous mode is
//    restored), rather than silently hashing translated bytes.  POSIX has no
//    text/binary distinction.
//  - When hasExpectedLength is YES, the input from the current offset must
//    contain exactly expectedLength bytes.  EOF before it fails with
//    MADStreamingSHA256ErrorPrematureEndOfInput; any byte beyond it fails
//    with MADStreamingSHA256ErrorUnexpectedAdditionalBytes (one extra byte is
//    read to prove extra input exists and is not hashed).  expectedLength may
//    be 0 (an empty input succeeds, any byte fails).  An expectedLength
//    greater than MADStreamingSHA256MaximumInputBytes fails before reading.
//    When hasExpectedLength is NO, bytes are read through EOF; an empty input
//    is valid.  In both modes a digest is returned only when every read and
//    backend operation succeeded and the expected length, if any, matched.
//  - Short reads are normal and are not errors; reading continues until EOF
//    or the expected length is reached.  A read returning -1 fails with
//    MADStreamingSHA256ErrorReadFailed carrying the system error code and an
//    underlying error; EINTR is retried unless cancellation is requested.
//    Other conditions (including EAGAIN on a non-blocking descriptor) are
//    reported as read failures, not retried.
//  - Cancellation: the optional block is polled before every bounded read and
//    update chunk (at most 1 MiB) and before returning a digest.  Returning
//    YES fails with MADStreamingSHA256ErrorCancelled and returns no digest.
//    Bytes already read/hashed are reported through observedByteCount and
//    the error's observed-byte key.
//  - Memory: descriptor hashing allocates one 1 MiB buffer independent of
//    input length; the rest is fixed backend state.  Incremental updates
//    allocate no buffer.
//
//  Errors follow docs/project/design/MAD_ERROR_AND_NULLABILITY.md: invalid
//  programmer arguments (NULL bytes with non-zero length, nil data, negative
//  descriptor, unknown backend value) raise NSInvalidArgumentException;
//  recoverable failures return nil/NO and fill `error` when supplied
//  (`error:NULL` is supported).
//

#ifndef MADFoundation_MADStreamingSHA256_h
#define MADFoundation_MADStreamingSHA256_h

#import <Foundation/NSData.h>
#import <Foundation/NSError.h>
#import <Foundation/NSObject.h>

#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADStreamingSHA256ErrorDomain;

typedef NS_ENUM(NSInteger, MADStreamingSHA256ErrorCode) {
	/// The cancellation block requested cancellation; no digest was produced.
	MADStreamingSHA256ErrorCancelled = 1,
	/// The requested platform backend is not compiled in, or backend
	/// initialization failed.  Never silently replaced by another backend.
	MADStreamingSHA256ErrorBackendUnavailable,
	/// A backend update or finalization failed.
	MADStreamingSHA256ErrorProcessingFailed,
	/// A byte count would exceed MADStreamingSHA256MaximumInputBytes, or an
	/// exact byte count could not be represented with checked arithmetic.
	MADStreamingSHA256ErrorInputTooLong,
	/// Reading from the caller-owned descriptor failed.
	MADStreamingSHA256ErrorReadFailed,
	/// EOF was reached before expectedLength bytes were read.
	MADStreamingSHA256ErrorPrematureEndOfInput,
	/// At least one byte was present beyond expectedLength.
	MADStreamingSHA256ErrorUnexpectedAdditionalBytes,
	/// The Windows descriptor is not in binary mode.
	MADStreamingSHA256ErrorDescriptorNotBinary,
	/// The stream was already finalized.
	MADStreamingSHA256ErrorAlreadyFinalized,
};

/// Keys in an error's userInfo.  All three are optional and appear only when
/// applicable; callers may inspect them for diagnostics.
///
/// NSNumber (unsigned long long): the caller-supplied expected byte length.
FOUNDATION_EXPORT NSString * const MADStreamingSHA256ExpectedByteCountErrorKey;
/// NSNumber (unsigned long long): bytes read from the descriptor (or hashed
/// by an incremental update) before the operation stopped.  For
/// UnexpectedAdditionalBytes this is expectedLength + 1 (one byte beyond the
/// expected input was read and not hashed).
FOUNDATION_EXPORT NSString * const MADStreamingSHA256ObservedByteCountErrorKey;
/// NSNumber (long long): the underlying system/backend status code: errno for
/// read failures, NTSTATUS for CNG failures, or the OpenSSL error queue code
/// for Linux EVP failures.  0 when the backend reports no code.
FOUNDATION_EXPORT NSString * const MADStreamingSHA256SystemErrorCodeErrorKey;

/// The largest byte length accepted by SHA-256 (2^61 - 1): the largest
/// byte-aligned message whose 64-bit bit length is representable.
FOUNDATION_EXPORT const uint64_t MADStreamingSHA256MaximumInputBytes;

typedef NS_ENUM(NSInteger, MADStreamingSHA256Backend) {
	/// CommonCrypto, OpenSSL EVP or CNG when compiled in; portable otherwise.
	MADStreamingSHA256BackendAutomatic = 0,
	/// The portable MADSHA256 implementation; always available.
	MADStreamingSHA256BackendPortable = 1,
	/// The compiled platform backend; fails rather than falling back.
	MADStreamingSHA256BackendPlatform = 2,
};

@interface MADStreamingSHA256 : NSObject

/// Creates a streaming hasher.  Backend selection and fallback are described
/// at the top of this header.  Returns nil and fills `error` when the backend
/// cannot be initialized; `error` may be NULL.  An unknown backend value is a
/// programmer error and raises NSInvalidArgumentException.
- (nullable instancetype)initWithBackend:(MADStreamingSHA256Backend)backend
								   error:(NSError * _Nullable __autoreleasing * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// The resolved backend (Portable or Platform), fixed at initialization.
@property (nonatomic, readonly) MADStreamingSHA256Backend backend;

/// The exact number of bytes accepted into the digest so far, accumulated
/// with checked arithmetic.
@property (nonatomic, readonly) uint64_t byteCount;

/// Feeds raw bytes.  `bytes` may be NULL only when `length` is zero; NULL
/// with non-zero length raises NSInvalidArgumentException.  A zero-length
/// update succeeds without changing the digest (after polling cancellation
/// when one is supplied).  Returns NO and fills `error` on failure; any
/// failure is sticky.
- (BOOL)updateWithBytes:(nullable const void *)bytes
				 length:(NSUInteger)length
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Feeds raw bytes with cooperative cancellation.  `cancellation` is polled
/// before each 1 MiB chunk and once after the last chunk; returning YES fails
/// with MADStreamingSHA256ErrorCancelled and no digest can be produced from
/// this instance.  `cancellation` may be nil.
- (BOOL)updateWithBytes:(nullable const void *)bytes
				 length:(NSUInteger)length
		   cancellation:(nullable BOOL (^)(void))cancellation
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Feeds every byte of `data`.  A nil `data` is a programmer error and raises
/// NSInvalidArgumentException.
- (BOOL)updateWithData:(nonnull NSData *)data
				 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Completes the digest of all bytes fed so far and returns 32 bytes, or nil
/// with `error` on failure.  May be called once; after a successful call any
/// further update/finalize fails with MADStreamingSHA256ErrorAlreadyFinalized,
/// and after any failure every later call returns the stored failure.
- (nullable NSData *)finalizeDigestWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Streams the caller-owned descriptor through a fresh hasher and returns
/// the 32-byte digest, or nil with `error` on failure.  Ownership, offset,
/// expected-length, read-error and cancellation semantics are defined at the
/// top of this header.
///
/// `backend` selects the backend as for -initWithBackend:error:.
/// `observedByteCount`, when non-NULL, is always written: the number of
/// bytes read from the descriptor before the operation succeeded or stopped
/// (0 if initialization or expected-length validation failed before reading).
/// `error` may be NULL.  A negative `descriptor` raises
/// NSInvalidArgumentException.
+ (nullable NSData *)digestOfDescriptor:(int)descriptor
						 expectedLength:(uint64_t)expectedLength
					 hasExpectedLength:(BOOL)hasExpectedLength
								backend:(MADStreamingSHA256Backend)backend
						   cancellation:(nullable BOOL (^)(void))cancellation
					  observedByteCount:(nullable uint64_t *)observedByteCount
								  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
