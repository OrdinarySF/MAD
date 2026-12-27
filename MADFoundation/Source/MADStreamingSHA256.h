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
//    completely successful finalize.  A failure is recorded even when the
//    caller passes `error:NULL`, so a failed stream cannot accept more input
//    or produce a digest through a later call.
//  - Distinct instances are independent and have no shared mutable digest
//    state or locks.  A single instance is not thread-safe and must not be
//    used concurrently.
//  - Cancellation blocks are invoked synchronously on the calling thread and
//    may be called multiple times during one operation (before each bounded
//    read/chunk and before returning a digest).  A cancellation block must
//    not call update or finalize on the same hasher, must not start or
//    re-enter hashing on the same descriptor, and must not close, seek, read,
//    write or otherwise modify that descriptor.  Reentrant cancellation
//    callbacks are not supported; mutating the instance or descriptor from
//    inside a cancellation block is outside the contract.
//
//  Descriptor contract (+digestOfDescriptor:...)
//  ---------------------------------------------
//  - The descriptor is a caller-owned open readable POSIX/CRT file descriptor
//    (the same `int` returned by open()/_open()/_pipe()).  The component
//    never opens, closes, duplicates, seeks, rewinds or changes descriptor
//    flags or CRT translation mode.  The caller retains ownership and may
//    keep using the same file through the same descriptor after success or
//    failure.  The descriptor must remain open and valid for the duration of
//    the call; behavior for a closed/invalid descriptor is the platform CRT
//    invalid-parameter behavior, as with _read().
//  - Exclusive access: the descriptor must be used only by this operation
//    while it runs.  The caller must not concurrently read, write, seek,
//    close, duplicate or change flags/mode of the descriptor, or use a
//    buffered FILE* associated with it, and must not access it from a
//    cancellation block.  Flush or synchronize any buffered CRT stream state
//    before starting.  After the call returns, the descriptor remains usable
//    in its original mode at the shared file position.
//  - Reading starts at the descriptor's current offset and advances it by the
//    bytes read.  No lseek()/SetFilePointer() is issued.  On success the
//    offset is at end of input; on failure it is wherever reading stopped.
//    The caller is responsible for positioning the descriptor first.
//  - On Windows the descriptor is read in raw binary form with ReadFile() on
//    the underlying OS handle returned by _get_osfhandle(), regardless of
//    whether the CRT descriptor is in _O_BINARY, _O_TEXT, _O_WTEXT,
//    _O_U16TEXT or _O_U8TEXT mode.  CRT text/wide translation is never
//    applied, the CRT mode is never changed, and text/wide descriptors are
//    accepted and hash the underlying raw bytes rather than translated text.
//    ReadFile() advances the shared OS file position, so _lseeki64()/_tell()
//    and subsequent CRT reads observe that offset and the original CRT mode.
//    Windows ERROR_BROKEN_PIPE and ERROR_HANDLE_EOF read results are treated
//    as EOF.  POSIX descriptors have no text/binary distinction.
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
//    underlying error; EINTR is retried on POSIX unless cancellation is
//    requested.  Other conditions (including EAGAIN on a non-blocking
//    descriptor) are reported as read failures, not retried.  On POSIX the
//    system code is errno and the underlying error domain is
//    NSPOSIXErrorDomain; on Windows the system code is the Win32 error from
//    GetLastError() (or errno for a handle lookup failure) and the underlying
//    error domain is com.everydayapps.mad.sha256.win32.
//  - Cancellation: the optional block is polled before every bounded read and
//    update chunk (at most 1 MiB) and before returning a digest.  Returning
//    YES fails with MADStreamingSHA256ErrorCancelled and returns no digest.
//    Bytes already read/hashed are reported through observedByteCount and
//    the error's observed-byte key.  The reentrancy restrictions on the block
//    are described in the streaming contract above.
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
/// NSNumber (long long): the underlying system/backend status code: errno on
/// POSIX or the Win32 GetLastError() code on Windows for read failures (errno
/// when Windows handle lookup fails), NTSTATUS for CNG failures, or the
/// OpenSSL error queue code for Linux EVP failures.  0 when the backend
/// reports no code.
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
/// this instance.  `cancellation` may be nil and may be called multiple times;
/// it must not re-enter this hasher or mutate the hasher's state (see the
/// reentrancy contract at the top of this header).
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
/// the 32-byte digest, or nil with `error` on failure.  Ownership, exclusive
/// access, offset, Windows raw-mode reading, expected-length, read-error and
/// cancellation semantics are defined at the top of this header.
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
