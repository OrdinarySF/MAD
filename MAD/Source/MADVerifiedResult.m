//
//  MADVerifiedResult.m
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-owned verified result handle, connection factory and lease lifetime
//  (R1.0D2B).  See MADVerifiedResult.h and
//  docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md §3.3–§3.6.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADVerifiedResult.h"
#import "MADReceiptV3Internal.h"

#import <MAD/MADPublication.h>
#import <MAD/MADReportExportSource.h>

#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>

#import <MADSqlite3/MADVerifiedRowAccess.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#include <wchar.h>
#else
#include <unistd.h>
#endif

NSString * const MADVerifiedResultErrorDomain = @"com.everydayapps.mad.verifiedresult";
NSString * const MADVerifiedResultFailureCategoryErrorKey = @"MADVerifiedResultFailureCategory";
NSString * const MADVerifiedResultReasonErrorKey = @"MADVerifiedResultReason";
NSString * const MADVerifiedResultEntryGenerationErrorKey = @"MADVerifiedResultEntryGeneration";
NSString * const MADVerifiedResultVerificationStateErrorKey = @"MADVerifiedResultVerificationState";

// The retained column map is parsed into memory; refuse an implausibly large
// map rather than allocating it from an untrusted receipt length.
static const uint64_t MADVerifiedMaximumColumnMapBytes = 64ULL * 1024 * 1024;
// Bound the receipt bytes read from generation.json.
static const uint64_t MADVerifiedMaximumReceiptBytes = 16ULL * 1024 * 1024;
// Bound total retained verified map bytes per handle.
static const uint64_t MADVerifiedMaximumRetainedMapBytes = 256ULL * 1024 * 1024;
// Bounded copy/hash chunk.
static const size_t MADVerifiedIODefaultChunkBytes = 1024 * 1024;

#pragma mark - Test interlock

static void (^gMADVerifiedTestInterlock)(NSString *stage);

void MADVerifiedResultSetTestInterlock(void (^block)(NSString *stage)) {
	@synchronized ([MADVerifiedResult class]) {
		gMADVerifiedTestInterlock = [block copy];
	}
}

static void MADVerifiedRunInterlock(NSString *stage) {
	void (^block)(NSString *stage) = nil;
	@synchronized ([MADVerifiedResult class]) {
		block = gMADVerifiedTestInterlock;
	}
	if (block != nil) block(stage);
}

#pragma mark - Errors

static NSError *MADVerifiedError(NSInteger code,
								 NSString * _Nullable categoryToken,
								 NSString * _Nullable reasonToken,
								 NSString *message,
								 NSString * _Nullable generation,
								 NSError * _Nullable underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: @"The verified result is unavailable.";
	info[NSLocalizedFailureReasonErrorKey] = message ?: @"";
	if (categoryToken.length > 0) info[MADVerifiedResultFailureCategoryErrorKey] = categoryToken;
	if (reasonToken.length > 0) info[MADVerifiedResultReasonErrorKey] = reasonToken;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADVerifiedResultErrorDomain code:code userInfo:info];
}

static NSError *MADVerifiedErrorForStorage(NSError *storageError, NSString *reason, NSString *message) {
	if (storageError == nil) return MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", reason, message, nil, nil);
	if ([storageError.domain isEqualToString:MADPrivateStorageErrorDomain]) {
		if (storageError.code == MADPrivateStorageErrorDatabaseInUse) {
			return MADVerifiedError(MADVerifiedResultErrorDatabaseInUse, nil, reason, message, nil, storageError);
		}
		if (storageError.code == MADPrivateStorageErrorInsecurePermissions ||
			storageError.code == MADPrivateStorageErrorOwnershipMismatch ||
			storageError.code == MADPrivateStorageErrorUnsupportedLocation) {
			return MADVerifiedError(MADVerifiedResultErrorPermission, @"context_incompatible", reason, message, nil, storageError);
		}
	}
	return MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", reason, message, nil, storageError);
}

#pragma mark - File safety and identity

typedef struct {
	uint64_t size;
#if defined(_WIN32)
	uint64_t volumeSerial;
	uint64_t fileIndex;
	uint64_t lastWriteTime;
	uint64_t changeTime;
#else
	uint64_t dev;
	uint64_t ino;
	int64_t mtimeSec;
	int64_t mtimeNsec;
	int64_t ctimeSec;
	int64_t ctimeNsec;
#endif
	BOOL valid;
} MADVerifiedFileIdentity;

static BOOL MADVerifiedFileIdentityEqual(const MADVerifiedFileIdentity *a, const MADVerifiedFileIdentity *b) {
	if (!a->valid || !b->valid) return NO;
	if (a->size != b->size) return NO;
#if defined(_WIN32)
	return a->volumeSerial == b->volumeSerial && a->fileIndex == b->fileIndex &&
		a->lastWriteTime == b->lastWriteTime && a->changeTime == b->changeTime;
#else
	// ctime changes when the original pathname link is removed/replaced even
	// though the verified inode's bytes are unchanged; pathname replacement must
	// not invalidate descriptor-bound consumption of verified A.  mtime/size/inode
	// identity catches ordinary in-place writes; fresh verification catches byte
	// changes even when metadata is preserved.
	return a->dev == b->dev && a->ino == b->ino &&
		a->mtimeSec == b->mtimeSec && a->mtimeNsec == b->mtimeNsec;
#endif
}

static MADVerifiedFileIdentity MADVerifiedIdentityFromStat(const struct stat *st) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
	identity.valid = YES;
	identity.size = (uint64_t)st->st_size;
#if !defined(_WIN32)
	identity.dev = (uint64_t)st->st_dev;
	identity.ino = (uint64_t)st->st_ino;
#if defined(__APPLE__)
	identity.mtimeSec = (int64_t)st->st_mtimespec.tv_sec;
	identity.mtimeNsec = (int64_t)st->st_mtimespec.tv_nsec;
	identity.ctimeSec = (int64_t)st->st_ctimespec.tv_sec;
	identity.ctimeNsec = (int64_t)st->st_ctimespec.tv_nsec;
#else
	identity.mtimeSec = (int64_t)st->st_mtim.tv_sec;
	identity.mtimeNsec = (int64_t)st->st_mtim.tv_nsec;
	identity.ctimeSec = (int64_t)st->st_ctim.tv_sec;
	identity.ctimeNsec = (int64_t)st->st_ctim.tv_nsec;
#endif
#endif
	return identity;
}

#if defined(_WIN32)
static wchar_t *MADVerifiedWidePath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int needed = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (needed <= 0) return NULL;
	wchar_t *wide = (wchar_t *)calloc((size_t)needed, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, needed) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}
#endif

static MADVerifiedFileIdentity MADVerifiedIdentityFromFD(int fd) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
#if defined(_WIN32)
	struct _stat64 st;
	if (_fstat64(fd, &st) == 0) {
		identity.size = (uint64_t)st.st_size;
		HANDLE handle = (HANDLE)_get_osfhandle(fd);
		if (handle != INVALID_HANDLE_VALUE) {
			BY_HANDLE_FILE_INFORMATION info;
			if (GetFileInformationByHandle(handle, &info)) {
				identity.volumeSerial = info.dwVolumeSerialNumber;
				identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
				identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
				identity.changeTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
				identity.valid = YES;
			}
		}
	}
#else
	struct stat st;
	if (fstat(fd, &st) == 0) {
		identity = MADVerifiedIdentityFromStat(&st);
		identity.valid = S_ISREG(st.st_mode);
	}
#endif
	return identity;
}

static MADVerifiedFileIdentity MADVerifiedIdentityFromPath(NSString *path) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return identity;
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return identity;
	BY_HANDLE_FILE_INFORMATION info;
	if (GetFileInformationByHandle(handle, &info)) {
		identity.size = ((uint64_t)info.nFileSizeHigh << 32) | (uint64_t)info.nFileSizeLow;
		identity.volumeSerial = info.dwVolumeSerialNumber;
		identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
		identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
		identity.changeTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
		identity.valid = YES;
	}
	CloseHandle(handle);
#else
	struct stat st;
	if (stat(path.fileSystemRepresentation, &st) == 0) {
		identity = MADVerifiedIdentityFromStat(&st);
		identity.valid = S_ISREG(st.st_mode);
	}
#endif
	return identity;
}

static int MADVerifiedRawOpenReadOnly(NSString *path) {
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return -1;
	int fd = _wopen(wide, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
	free(wide);
	return fd;
#else
	return open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
#endif
}

static int MADVerifiedRawOpenWriteOnly(NSString *path) {
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return -1;
	int fd = _wopen(wide, _O_WRONLY | _O_BINARY | _O_NOINHERIT);
	free(wide);
	return fd;
#else
	return open(path.fileSystemRepresentation, O_WRONLY | O_CLOEXEC | O_NOFOLLOW);
#endif
}

static void MADVerifiedCloseFD(int *fd) {
	if (fd == NULL || *fd < 0) return;
	int descriptor = *fd;
	*fd = -1;
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
}

static long long MADVerifiedRawRead(int fd, void *buffer, size_t length) {
#if defined(_WIN32)
	int result = _read(fd, buffer, (unsigned int)length);
	return (long long)result;
#else
	ssize_t result;
	do {
		result = read(fd, buffer, length);
	} while (result < 0 && errno == EINTR);
	return (long long)result;
#endif
}

static BOOL MADVerifiedRawWriteAll(int fd, const void *bytes, size_t length, NSError **error) {
	const uint8_t *cursor = (const uint8_t *)bytes;
	size_t remaining = length;
	while (remaining > 0) {
#if defined(_WIN32)
		int written = _write(fd, cursor, (unsigned int)(remaining > INT_MAX ? INT_MAX : remaining));
		if (written <= 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
#else
		ssize_t written = write(fd, cursor, remaining);
		if (written < 0) {
			if (errno == EINTR) continue;
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
		if (written == 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
#endif
		cursor += written;
		remaining -= (size_t)written;
	}
	return YES;
}

static BOOL MADVerifiedRawSeekStart(int fd, NSError **error) {
#if defined(_WIN32)
	if (_lseeki64(fd, 0, SEEK_SET) != 0) {
#else
	if (lseek(fd, 0, SEEK_SET) != (off_t)0) {
#endif
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"seek_failed",
			@"The verified file could not be read from the start.", nil, nil);
		return NO;
	}
	return YES;
}

static BOOL MADVerifiedPathExistsIncludingSymlink(NSString *path) {
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return NO;
	DWORD attributes = GetFileAttributesW(wide);
	free(wide);
	return attributes != INVALID_FILE_ATTRIBUTES;
#else
	struct stat st;
	return lstat(path.fileSystemRepresentation, &st) == 0;
#endif
}

/// Refuses an unexpected SQLite/journal/WAL/SHM sidecar beside a published
/// file.  A sidecar means the bytes are not a finalized publication.
static BOOL MADVerifiedCheckNoSidecars(NSString *path, NSString *reasonPrefix, NSString *generation, NSError **error) {
	for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
		NSString *sidecar = [path stringByAppendingString:suffix];
		if (MADVerifiedPathExistsIncludingSymlink(sidecar)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", [reasonPrefix stringByAppendingString:@"_unexpected_sidecar"],
				@"The published result has an unexpected SQLite sidecar file.",
				generation, nil);
			return NO;
		}
	}
	return YES;
}

static BOOL MADVerifiedOpenVerifiedFileReadOnly(NSURL *fileURL,
												NSString *reasonPrefix,
												MADVerifiedFileIdentity *outIdentity,
												int *outFD,
												NSError **error) {
	if (outFD != NULL) *outFD = -1;
	NSError *storageError = nil;
	if (![MADPrivateStorage validateManagedFileAtURL:fileURL error:&storageError]) {
		if (error) {
			*error = MADVerifiedErrorForStorage(storageError,
				[reasonPrefix stringByAppendingString:@"_unavailable"],
				@"The published result file is missing or not owner-private.");
		}
		return NO;
	}
	NSString *path = fileURL.path;
	int fd = MADVerifiedRawOpenReadOnly(path);
	if (fd < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_open_failed"],
			@"The published result file could not be opened safely.", nil, nil);
		return NO;
	}
	MADVerifiedFileIdentity identity = MADVerifiedIdentityFromFD(fd);
	if (!identity.valid) {
		MADVerifiedCloseFD(&fd);
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_unsuitable"],
			@"The published result file is not a regular owner-private file.", nil, nil);
		return NO;
	}
#if !defined(_WIN32)
	struct stat st;
	if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode) ||
		(uint64_t)st.st_uid != (uint64_t)geteuid() || st.st_nlink != 1 ||
		(uint64_t)st.st_dev != identity.dev || (uint64_t)st.st_ino != identity.ino) {
		MADVerifiedCloseFD(&fd);
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_identity_mismatch"],
			@"The published result file changed while it was being opened.", nil, nil);
		return NO;
	}
#endif
	if (outIdentity != NULL) *outIdentity = identity;
	if (outFD != NULL) *outFD = fd;
	else MADVerifiedCloseFD(&fd);
	return YES;
}

static NSString *MADVerifiedHexStringFromDigest(NSData *digest) {
	if (digest.length != 32) return nil;
	const uint8_t *bytes = (const uint8_t *)digest.bytes;
	static const char hex[] = "0123456789abcdef";
	char buffer[65];
	for (NSUInteger i = 0; i < 32; i++) {
		buffer[i * 2] = hex[(bytes[i] >> 4) & 0x0F];
		buffer[i * 2 + 1] = hex[bytes[i] & 0x0F];
	}
	buffer[64] = '\0';
	return [NSString stringWithUTF8String: buffer];
}

static BOOL MADVerifiedCancellationRequested(BOOL (^ _Nullable cancellation)(void)) {
	return cancellation != NULL && cancellation();
}

static NSError *MADVerifiedCancelledError(void) {
	return MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
		@"The verified result operation was cancelled.", nil, nil);
}

/// Streams exactly `expectedLength` bytes from `fd` (starting at offset 0) and
/// checks the digest.  The descriptor is caller-owned and stays open.
static BOOL MADVerifiedHashDescriptor(int fd,
									  uint64_t expectedLength,
									  NSString *expectedSHA256,
									  BOOL (^ _Nullable cancellation)(void),
									  uint64_t *outObserved,
									  NSError **error) {
	if (outObserved != NULL) *outObserved = 0;
	if (!MADVerifiedRawSeekStart(fd, error)) return NO;
	uint64_t observed = 0;
	NSError *hashError = nil;
	NSData *digest = [MADStreamingSHA256 digestOfDescriptor:fd
											 expectedLength:expectedLength
										  hasExpectedLength:YES
													backend:MADStreamingSHA256BackendAutomatic
											   cancellation:cancellation
										  observedByteCount:&observed
													  error:&hashError];
	if (outObserved != NULL) *outObserved = observed;
	if (digest == nil) {
		if (hashError != nil &&
			[hashError.domain isEqualToString:MADStreamingSHA256ErrorDomain] &&
			hashError.code == MADStreamingSHA256ErrorCancelled) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
				@"The verified result operation was cancelled.", nil, hashError);
			return NO;
		}
		NSString *reason = @"row_file_hash_failed";
		if (hashError != nil && [hashError.domain isEqualToString:MADStreamingSHA256ErrorDomain]) {
			if (hashError.code == MADStreamingSHA256ErrorPrematureEndOfInput) reason = @"row_file_truncated";
			else if (hashError.code == MADStreamingSHA256ErrorUnexpectedAdditionalBytes) reason = @"row_file_length_mismatch";
		}
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", reason,
			@"The verified row database could not be hashed to the recorded length.", nil, hashError);
		return NO;
	}
	if (observed != expectedLength) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
			@"The verified row database length disagrees with the receipt.", nil, nil);
		return NO;
	}
	NSString *hex = MADVerifiedHexStringFromDigest(digest);
	if (hex == nil || ![hex isEqualToString:expectedSHA256]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_digest_mismatch",
			@"The verified row database digest disagrees with the receipt.", nil, nil);
		return NO;
	}
	return YES;
}

static BOOL MADVerifiedReadDescriptorBytes(int fd,
										   uint64_t expectedLength,
										   BOOL (^ _Nullable cancellation)(void),
										   NSData **outData,
										   NSError **error) {
	if (outData != NULL) *outData = nil;
	if (!MADVerifiedRawSeekStart(fd, error)) return NO;
	if (expectedLength > (uint64_t)NSUIntegerMax) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
			@"The retained column map is too large for this build.", nil, nil);
		return NO;
	}
	NSMutableData *data = [[NSMutableData alloc] initWithLength: (NSUInteger)expectedLength];
	uint8_t *bytes = (uint8_t *)data.mutableBytes;
	uint64_t total = 0;
	while (total < expectedLength) {
		if (MADVerifiedCancellationRequested(cancellation)) {
			if (error) *error = MADVerifiedCancelledError();
			return NO;
		}
		size_t chunk = (size_t)((expectedLength - total) > MADVerifiedIODefaultChunkBytes
			? MADVerifiedIODefaultChunkBytes : (expectedLength - total));
		long long n = MADVerifiedRawRead(fd, bytes + total, chunk);
		if (n < 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_read_failed",
				@"The retained column map could not be read.", nil, nil);
			return NO;
		}
		if (n == 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
				@"The retained column map is shorter than the receipt records.", nil, nil);
			return NO;
		}
		total += (uint64_t)n;
	}
	uint8_t extra = 0;
	long long extraRead = MADVerifiedRawRead(fd, &extra, 1);
	if (extraRead > 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
			@"The retained column map is longer than the receipt records.", nil, nil);
		return NO;
	}
	if (extraRead < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_read_failed",
			@"The retained column map could not be read.", nil, nil);
		return NO;
	}
	if (outData != NULL) *outData = [data copy];
	return YES;
}

static NSString *MADVerifiedSHA256OfData(NSData *data, NSError **error) {
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:error];
	if (hasher == nil) return nil;
	if (![hasher updateWithData:data error:error]) return nil;
	NSData *digest = [hasher finalizeDigestWithError:error];
	return digest != nil ? MADVerifiedHexStringFromDigest(digest) : nil;
}

/// Verify one retained map buffer against the receipt entry, parse it from the
/// verified bytes, validate its ordered columns/counts/marker and return the
/// observation for D2A's contextual validation.
static BOOL MADVerifiedValidateAndParseMapData(NSData *mapData,
											   MADReceiptV3ResultEntry *entry,
											   NSDictionary **outPlist,
											   MADReceiptV3MapObservation **outObservation,
											   NSError **error) {
	if (outPlist != NULL) *outPlist = nil;
	if (outObservation != NULL) *outObservation = nil;
	NSPropertyListFormat format = 0;
	NSError *plistError = nil;
	id plistObject = [NSPropertyListSerialization propertyListWithData: mapData
															   options: NSPropertyListImmutable
																format: &format
																 error: &plistError];
	if (![plistObject isKindOfClass:[NSDictionary class]] || format != NSPropertyListBinaryFormat_v1_0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_malformed",
			@"The retained column map is not a readable binary property list.", entry.generation, plistError);
		return NO;
	}
	NSDictionary *plist = (NSDictionary *)plistObject;
	id storedRowFile = plist[@"urlFastCache"];
	if (![storedRowFile isKindOfClass:[NSString class]] || ![storedRowFile isEqualToString: entry.rowFile]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_row_file_name_mismatch",
			@"The retained column map names a different row database.", entry.generation, nil);
		return NO;
	}
	NSUInteger mapRowCount = 0;
	if (!MADNumberGetStrictUnsignedInteger(plist[@"rowCounter"], &mapRowCount) || (uint64_t)mapRowCount != entry.rowCount) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_row_count_mismatch",
			@"The retained column map row count disagrees with the receipt.", entry.generation, nil);
		return NO;
	}
	id columnKeysObject = plist[@"columnKeys"];
	id columnsObject = plist[@"columns"];
	if (![columnKeysObject isKindOfClass:[NSArray class]] || ![columnsObject isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
			@"The retained column map has an invalid column structure.", entry.generation, nil);
		return NO;
	}
	NSArray *columnKeys = (NSArray *)columnKeysObject;
	NSDictionary *columns = (NSDictionary *)columnsObject;
	if (columnKeys.count != entry.columns.count || columns.count != columnKeys.count) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_count_mismatch",
			@"The retained column map column count disagrees with the receipt.", entry.generation, nil);
		return NO;
	}
	NSMutableSet<NSString *> *seenKeys = [NSMutableSet setWithCapacity:columnKeys.count];
	for (NSUInteger i = 0; i < columnKeys.count; i++) {
		id keyObject = columnKeys[i];
		if (![keyObject isKindOfClass:[NSString class]] || ((NSString *)keyObject).length == 0 || [seenKeys containsObject:keyObject]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has an invalid or duplicate column key.", entry.generation, nil);
			return NO;
		}
		[seenKeys addObject:keyObject];
		NSString *physicalKey = (NSString *)keyObject;
		id columnObject = columns[physicalKey];
		if (![columnObject isKindOfClass:[NSDictionary class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has no metadata for a column.", entry.generation, nil);
			return NO;
		}
		NSDictionary *columnPlist = (NSDictionary *)columnObject;
		MADReceiptV3Column *receiptColumn = entry.columns[i];
		id identifier = columnPlist[@"identifier"];
		if (![identifier isKindOfClass:[NSString class]] || ![identifier isEqualToString: receiptColumn.key]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_identifier_mismatch",
				@"The retained column map column identifier disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		id typeValue = columnPlist[@"type"];
		if (![typeValue isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)typeValue)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map column type is invalid.", entry.generation, nil);
			return NO;
		}
		long long rawType = [(NSNumber *)typeValue longLongValue];
		if (rawType < MADDataTypeBit || rawType > MADDataTypeNull) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_type_mismatch",
				@"The retained column map column type disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		MADDataType logicalType = (MADDataType)rawType;
		if (![NSStringFromMADDataType(logicalType) isEqualToString: receiptColumn.type]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_type_mismatch",
				@"The retained column map column type disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		NSString *encoding = MADReceiptV3EncodingForDataTypeToken(NSStringFromMADDataType(logicalType));
		if (encoding == nil || ![encoding isEqualToString: receiptColumn.encoding]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_encoding_mismatch",
				@"The retained column map column encoding disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		NSUInteger mapPrecision = 0;
		id precisionValue = columnPlist[@"dataPercision"];
		if (precisionValue != nil) {
			if (!MADNumberGetStrictUnsignedInteger(precisionValue, &mapPrecision) ||
				mapPrecision > 2147483647UL || ((logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber) && mapPrecision > 38UL)) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
					@"The retained column map column scale is invalid.", entry.generation, nil);
				return NO;
			}
		}
		BOOL numericType = (logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber);
		if (numericType) {
			BOOL receiptHasScale = receiptColumn.hasScale;
			BOOL match = (mapPrecision > 0)
				? (receiptHasScale && receiptColumn.scale == (NSInteger)mapPrecision)
				: (!receiptHasScale);
			if (!match) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_scale_mismatch",
					@"The retained column map column scale disagrees with the receipt.", entry.generation, nil);
				return NO;
			}
		} else if (receiptColumn.hasScale) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_scale_mismatch",
				@"The retained column map column scale disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		id fieldName = columnPlist[@"fieldName"];
		if (fieldName != nil && ![fieldName isKindOfClass:[NSString class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has a non-string field name.", entry.generation, nil);
			return NO;
		}
		id caption = columnPlist[@"caption"];
		if (caption != nil && ![caption isKindOfClass:[NSString class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has a non-string caption.", entry.generation, nil);
			return NO;
		}
		id nativeType = columnPlist[@"nativeType"];
		if (nativeType != nil && (![nativeType isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)nativeType))) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has an invalid native type.", entry.generation, nil);
			return NO;
		}
	}
	if (plist[@"madPublication"] == nil) {
		if (outObservation != NULL) *outObservation = [MADReceiptV3MapObservation observationWithNoMarker];
	} else if (![plist[@"madPublication"] isKindOfClass:[NSDictionary class]]) {
		if (outObservation != NULL) *outObservation = [MADReceiptV3MapObservation observationWithMalformedMarker];
	} else {
		NSError *markerError = nil;
		MADReceiptV3MapMarker *marker = [MADReceiptV3MapMarker markerWithDictionary:(NSDictionary *)plist[@"madPublication"] error:&markerError];
		if (outObservation != NULL) {
			*outObservation = marker != nil
				? [MADReceiptV3MapObservation observationWithMarker:marker]
				: [MADReceiptV3MapObservation observationWithMalformedMarker];
		}
	}
	if (outPlist != NULL) *outPlist = plist;
	return YES;
}

static BOOL MADVerifiedVerifyMapFile(NSURL *mapURL,
									 MADReceiptV3ResultEntry *entry,
									 BOOL (^ _Nullable cancellation)(void),
									 NSData **outMapData,
									 MADReceiptV3MapObservation **outObservation,
									 uint64_t *outBytesVerified,
									 NSError **error) {
	if (outMapData != NULL) *outMapData = nil;
	if (outObservation != NULL) *outObservation = nil;
	NSString *path = mapURL.path;
	if (!MADVerifiedCheckNoSidecars(path, @"column_map", entry.generation, error)) return NO;
	MADVerifiedFileIdentity identity;
	int fd = -1;
	if (!MADVerifiedOpenVerifiedFileReadOnly(mapURL, @"column_map", &identity, &fd, error)) return NO;
	BOOL ok = NO;
	@try {
		if (identity.size != entry.integrity.columnMapBytes) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
				@"The retained column map length disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		if (entry.integrity.columnMapBytes > MADVerifiedMaximumColumnMapBytes) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
				@"The retained column map is too large for this build.", entry.generation, nil);
			return NO;
		}
		NSData *mapData = nil;
		if (!MADVerifiedReadDescriptorBytes(fd, entry.integrity.columnMapBytes, cancellation, &mapData, error)) return NO;
		MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
		if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_changed_during_verification",
				@"The retained column map changed while it was being verified.", entry.generation, nil);
			return NO;
		}
		NSError *hashError = nil;
		NSString *digest = MADVerifiedSHA256OfData(mapData, &hashError);
		if (digest == nil) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_hash_failed",
				@"The retained column map could not be hashed.", entry.generation, hashError);
			return NO;
		}
		if (![digest isEqualToString: entry.integrity.columnMapSha256]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_digest_mismatch",
				@"The retained column map digest disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		MADVerifiedRunInterlock(@"map_hashed_before_parse");
		if (MADVerifiedCancellationRequested(cancellation)) {
			if (error) *error = MADVerifiedCancelledError();
			return NO;
		}
		NSDictionary *plist = nil;
		MADReceiptV3MapObservation *observation = nil;
		if (!MADVerifiedValidateAndParseMapData(mapData, entry, &plist, &observation, error)) return NO;
		MADReceiptV3MapObservation *withDigest = [[MADReceiptV3MapObservation alloc]
			initWithMarkerState: observation.markerState
						 marker: observation.marker
		observedColumnMapSha256: digest
		 observedColumnMapBytes: @(entry.integrity.columnMapBytes)];
		if (outMapData != NULL) *outMapData = mapData;
		if (outObservation != NULL) *outObservation = withDigest;
		if (outBytesVerified != NULL) *outBytesVerified += mapData.length;
		ok = YES;
	} @finally {
		MADVerifiedCloseFD(&fd);
	}
	return ok;
}

/// Copies the source descriptor byte-for-byte into the owner-private temporary
/// file while streaming SHA-256, refusing length/digest disagreement.
static BOOL MADVerifiedCopyAndHashToSnapshot(int sourceFD,
											 uint64_t expectedLength,
											 NSString *expectedSHA256,
											 NSURL *temporaryURL,
											 BOOL (^ _Nullable cancellation)(void),
											 uint64_t *outCopied,
											 NSError **error) {
	if (outCopied != NULL) *outCopied = 0;
	if (!MADVerifiedRawSeekStart(sourceFD, error)) return NO;
	int writeFD = MADVerifiedRawOpenWriteOnly(temporaryURL.path);
	if (writeFD < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
			@"The verified snapshot could not be created.", nil, nil);
		return NO;
	}
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:error];
	uint8_t *buffer = (uint8_t *)malloc(MADVerifiedIODefaultChunkBytes);
	if (hasher == nil || buffer == NULL) {
		if (error != NULL && *error == NULL) {
			*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
				@"The verified snapshot could not be created.", nil, nil);
		}
		free(buffer);
		if (writeFD >= 0) {
#if defined(_WIN32)
			_close(writeFD);
#else
			close(writeFD);
#endif
		}
		return NO;
	}
	BOOL ok = NO;
	@try {
		uint64_t total = 0;
		for (;;) {
			if (MADVerifiedCancellationRequested(cancellation)) {
				if (error) *error = MADVerifiedCancelledError();
				return NO;
			}
			size_t want = 0;
			if (total < expectedLength) {
				uint64_t remaining = expectedLength - total;
				want = (size_t)(remaining > MADVerifiedIODefaultChunkBytes ? MADVerifiedIODefaultChunkBytes : remaining);
			} else if (total == expectedLength) {
				want = 1; // probe for additional bytes beyond the checked length
			} else {
				break;
			}
			long long n = MADVerifiedRawRead(sourceFD, buffer, want);
			if (n < 0) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_file_read_failed",
					@"The row database could not be read for the verified snapshot.", nil, nil);
				return NO;
			}
			if (n == 0) {
				if (total < expectedLength) {
					if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
						@"The row database is shorter than the receipt records.", nil, nil);
					return NO;
				}
				break;
			}
			if (total + (uint64_t)n > expectedLength) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
					@"The row database is longer than the receipt records.", nil, nil);
				return NO;
			}
			if (![hasher updateWithBytes:buffer length:(NSUInteger)n cancellation:cancellation error:error]) {
				if (error != NULL && *error != NULL &&
					[(NSError *)*error isKindOfClass:[NSError class]] &&
					[((NSError *)*error).domain isEqualToString:MADStreamingSHA256ErrorDomain] &&
					((NSError *)*error).code == MADStreamingSHA256ErrorCancelled) {
					*error = MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
						@"The verified result operation was cancelled.", nil, error ? *error : nil);
				} else if (error != NULL && *error == NULL) {
					*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
						@"The row database could not be hashed for the verified snapshot.", nil, nil);
				}
				return NO;
			}
			if (!MADVerifiedRawWriteAll(writeFD, buffer, (size_t)n, error)) return NO;
			total += (uint64_t)n;
		}
		if (total != expectedLength) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
				@"The row database length disagrees with the receipt.", nil, nil);
			return NO;
		}
		NSData *digest = [hasher finalizeDigestWithError:error];
		if (digest == nil) {
			if (error != NULL && *error == NULL) {
				*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
					@"The row database could not be hashed for the verified snapshot.", nil, nil);
			}
			return NO;
		}
		NSString *hex = MADVerifiedHexStringFromDigest(digest);
		if (hex == nil || ![hex isEqualToString:expectedSHA256]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_digest_mismatch",
				@"The verified row database digest disagrees with the receipt.", nil, nil);
			return NO;
		}
		if (outCopied != NULL) *outCopied = total;
		ok = YES;
	} @finally {
		free(buffer);
		if (writeFD >= 0) {
#if defined(_WIN32)
			if (!ok) _close(writeFD); else _close(writeFD);
#else
			close(writeFD);
#endif
		}
	}
	return ok;
}

#pragma mark - Evidence, options and public entry snapshots

@implementation MADVerifiedResultEvidence
- (instancetype)initWithExecutionDefinitionDigest:(NSString *)executionDefinitionDigest
							executionContextKeyId:(NSString *)executionContextKeyId
						 executionContextBinding:(NSString *)executionContextBinding
								   expectedSources:(NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(NSNumber *)parameterDeclared
					   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
					   parameterValueFingerprint:(MADReceiptV3Fingerprint *)parameterValueFingerprint
					   currentDocumentRevision:(NSString *)currentDocumentRevisionSha256 {
	if (self = [super init]) {
		_executionDefinitionDigest = [executionDefinitionDigest copy];
		_executionContextKeyId = [executionContextKeyId copy];
		_executionContextBinding = [executionContextBinding copy];
		_expectedSources = [expectedSources copy];
		_requiredNodeIdentifiers = [requiredNodeIdentifiers copy];
		_parameterDeclared = [parameterDeclared copy];
		_parameterDeclarationDigest = [parameterDeclarationDigest copy];
		_parameterValueFingerprint = parameterValueFingerprint;
		_currentDocumentRevisionSha256 = [currentDocumentRevisionSha256 copy];
	}
	return self;
}
+ (MADVerifiedResultEvidence *)evidenceCapturingDocumentRevision:(NSString *)documentRevisionSha256
												parameterDeclared:(NSNumber *)parameterDeclared
									   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
									   parameterValueFingerprint:(MADReceiptV3Fingerprint *)parameterValueFingerprint {
	return [[self alloc] initWithExecutionDefinitionDigest:nil
									 executionContextKeyId:nil
								  executionContextBinding:nil
											expectedSources:nil
								   requiredNodeIdentifiers:nil
										 parameterDeclared:parameterDeclared
								parameterDeclarationDigest:parameterDeclarationDigest
								parameterValueFingerprint:parameterValueFingerprint
								currentDocumentRevision:documentRevisionSha256];
}
@end

@implementation MADVerifiedResultOptions
- (instancetype)init {
	if (self = [super init]) {
		_adapter = MADVerifiedResultAdapterAutomatic;
		_lockTimeout = -1;
		_closeTimeout = 5.0;
	}
	return self;
}
@end

@interface MADVerifiedResultEntry ()
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *rowFile;
@property (nonatomic, readwrite, copy) NSString *columnMapFile;
@property (nonatomic, readwrite) uint64_t rowCount;
@property (nonatomic, readwrite, copy) NSArray<MADReceiptV3Column *> *columns;
@property (nonatomic, readwrite) BOOL rowContentVerified;
@property (nonatomic, readwrite, copy, nullable) NSData *verifiedColumnMapData;
@property (nonatomic, readwrite, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, readwrite) uint64_t observedRowFileBytes;
@property (nonatomic, readwrite, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, readwrite) uint64_t observedColumnMapBytes;
@end

@implementation MADVerifiedResultEntry
@end

#pragma mark - Internal state and lease

@class MADVerifiedEntryState;
@interface MADVerifiedResultLease : NSObject <MADVerifiedRowLease>
- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					   entry:(id)entryState
				   generation:(NSString *)generation;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly) MADVerifiedEntryState *verifiedEntryState;
@end

@interface MADVerifiedEntryState : NSObject
@property (nonatomic, strong) MADReceiptV3ResultEntry *receiptEntry;
@property (nonatomic, copy) NSString *queryIdentifier;
@property (nonatomic, copy) NSString *generation;
@property (nonatomic, strong) NSURL *rowURL;
@property (nonatomic, strong) NSURL *mapURL;
@property (nonatomic, readonly) NSRecursiveLock *verificationLock;
@property (nonatomic, assign) BOOL rowContentVerified;
@property (nonatomic, assign) BOOL invalid;
@property (nonatomic, strong, nullable) NSError *invalidError;
@property (nonatomic, assign) int rowFD;
@property (nonatomic, assign) int snapshotFD;
@property (nonatomic, assign) MADVerifiedFileIdentity rowIdentity;
@property (nonatomic, assign) MADVerifiedFileIdentity snapshotIdentity;
@property (nonatomic, strong, nullable) NSURL *snapshotURL;
@property (nonatomic, strong, nullable) NSData *mapData;
@property (nonatomic, copy, nullable) NSString *sqliteFilename;
@property (nonatomic, strong, nullable) NSURL *boundDatabaseURL;
@property (nonatomic, assign) MADVerifiedResultAdapter rowAdapter;
@property (nonatomic, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, assign) uint64_t observedRowFileBytes;
@property (nonatomic, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, assign) uint64_t observedColumnMapBytes;
@property (nonatomic, strong, nullable) MADPrivateVerifiedReaderClaim *readerClaim;
@end

@implementation MADVerifiedEntryState
- (instancetype)init {
	if (self = [super init]) {
		_rowFD = -1;
		_snapshotFD = -1;
		_verificationLock = [[NSRecursiveLock alloc] init];
	}
	return self;
}
@end

@interface MADVerifiedResult () <MADVerifiedRowSource> {
	NSRecursiveLock *_lock;
	NSString *_publicationId;
	NSString *_rootGeneration;
	NSString *_metadataSha256;
	MADReceiptV3Receipt *_receipt;
	NSData *_receiptData;
	MADVerifiedResultEvidence *_evidence;
	MADVerifiedResultOptions *_options;
	NSArray<MADVerifiedEntryState *> *_orderedEntries;
	NSDictionary<NSString *, MADVerifiedEntryState *> *_entriesByQueryIdentifier;
	NSDictionary<NSString *, MADVerifiedEntryState *> *_entriesByGeneration;
	NSMutableArray<MADPublicationPin *> *_pins;
	NSMutableSet<MADVerifiedResultLease *> *_activeLeases;
	NSMutableSet<NSString *> *_selectedQueryIdentifiers;
	BOOL _metadataValidated;
	BOOL _wholePublicationMapsVerified;
	BOOL _closed;
	BOOL _closing;
	BOOL _invalidated;
	BOOL _cleanupStarted;
	BOOL _cleanupFinished;
	NSError *_failureError;
	NSArray<NSString *> *_warnings;
	MADReceiptV3CheckedFacts _checkedFacts;
	MADVerifiedResultAdapter _adapterUsed;
	NSURL *_snapshotDirectoryURL;
	BOOL (^_cancellation)(void);
	uint64_t _totalMapBytesVerified;
	uint64_t _totalRowBytesVerified;
	uint64_t _totalSnapshotBytesCopied;
	NSUInteger _openConnectionCount;
	MADReceiptV3VerificationState _verificationState;
	NSString *_descriptorPathPrefix;
}
- (nullable MADVerifiedResultLease *)leaseForEntryState:(MADVerifiedEntryState *)state
								   fresh:(BOOL)fresh
								   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateLease:(MADVerifiedResultLease *)lease
				  fresh:(BOOL)fresh
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)validatePathStateForEntryState:(MADVerifiedEntryState *)state
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (nullable MADDatabaseConnection *)newConnectionForLease:(MADVerifiedResultLease *)lease
													error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)leaseDidEnd:(MADVerifiedResultLease *)lease;
- (void)connectionDidOpen:(MADVerifiedResultLease *)lease;
- (void)connectionDidClose:(MADVerifiedResultLease *)lease;
- (NSArray<MADVerifiedResultLease *> *)snapshotLeasesForEntry:(nullable MADVerifiedEntryState *)state;
@end

@implementation MADVerifiedResultLease {
	NSRecursiveLock *_leaseLock;
	MADVerifiedResult *_handle;
	MADVerifiedEntryState *_entryState;
	NSString *_generation;
	BOOL _valid;
	BOOL _invalidated;
	BOOL _ended;
	BOOL _consumerReleased;
	BOOL _connectionOpen;
	NSError *_failureError;
	void (^_cancellationHandler)(void);
}

- (instancetype)initWithHandle:(MADVerifiedResult *)handle
						 entry:(id)entryState
					generation:(NSString *)generation {
	if (self = [super init]) {
		_leaseLock = [[NSRecursiveLock alloc] init];
		_handle = handle;
		_entryState = (MADVerifiedEntryState *)entryState;
		_generation = [generation copy];
		_valid = YES;
	}
	return self;
}

- (NSString *)generation {
	return _generation;
}

- (MADVerifiedEntryState *)verifiedEntryState {
	return _entryState;
}

- (BOOL)isValid {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended;
	[_leaseLock unlock];
	return valid;
}

- (NSError *)failureError {
	[_leaseLock lock];
	NSError *failure = [_failureError copy];
	[_leaseLock unlock];
	return failure;
}

- (void)invalidateWithError:(NSError *)error {
	[_leaseLock lock];
	if (_ended || _invalidated) {
		[_leaseLock unlock];
		return;
	}
	_invalidated = YES;
	_valid = NO;
	_failureError = [error copy];
	void (^handler)(void) = _cancellationHandler;
	[_leaseLock unlock];
	if (handler != nil) handler();
}

- (BOOL)revalidateWithFreshContentVerification:(BOOL)fresh
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended;
	MADVerifiedResult *handle = _handle;
	NSError *failure = [_failureError copy];
	[_leaseLock unlock];
	if (!valid || handle == nil) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
			@"The verified result lease is no longer valid.", _generation, nil);
		return NO;
	}
	return [handle revalidateLease:self fresh:fresh error:error];
}

- (nullable MADDatabaseConnection *)newReadOnlyConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended;
	MADVerifiedResult *handle = _handle;
	[_leaseLock unlock];
	if (!valid || handle == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
			@"The verified result lease is no longer valid.", _generation, nil);
		return nil;
	}
	return [handle newConnectionForLease:self error:error];
}

- (void)setCancellationHandler:(void (^)(void))handler {
	[_leaseLock lock];
	void (^previous)(void) = _cancellationHandler;
	_cancellationHandler = [handler copy];
	void (^invokeHandler)(void) = _invalidated && !_ended && handler != nil ? [handler copy] : nil;
	[_leaseLock unlock];
	(void)previous;
	if (invokeHandler != nil) invokeHandler();
}

- (void)releaseLease {
	[_leaseLock lock];
	if (_consumerReleased) {
		[_leaseLock unlock];
		return;
	}
	_consumerReleased = YES;
	BOOL shouldEnd = !_connectionOpen;
	[_leaseLock unlock];
	if (shouldEnd) [self endLease];
}

- (void)verifiedConnectionDidOpen {
	[_leaseLock lock];
	BOOL ended = _ended;
	_connectionOpen = !ended;
	MADVerifiedResult *handle = _handle;
	[_leaseLock unlock];
	if (handle != nil) [handle connectionDidOpen:self];
}

- (void)verifiedConnectionDidClose {
	[_leaseLock lock];
	if (_ended) {
		[_leaseLock unlock];
		return;
	}
	_connectionOpen = NO;
	BOOL shouldEnd = _consumerReleased || _invalidated;
	MADVerifiedResult *handle = _handle;
	[_leaseLock unlock];
	if (handle != nil) [handle connectionDidClose:self];
	if (shouldEnd) [self endLease];
}

- (void)endLease {
	MADVerifiedResult *handle = nil;
	[_leaseLock lock];
	if (_ended) {
		[_leaseLock unlock];
		return;
	}
	_ended = YES;
	_valid = NO;
	_cancellationHandler = nil;
	handle = _handle;
	_handle = nil;
	[_leaseLock unlock];
	if (handle != nil) [handle leaseDidEnd:self];
}
@end

#pragma mark - Handle implementation

@implementation MADVerifiedResult

- (instancetype)init {
	if (self = [super init]) {
		_lock = [[NSRecursiveLock alloc] init];
		_pins = [[NSMutableArray alloc] init];
		_activeLeases = [[NSMutableSet alloc] init];
		_warnings = @[];
	}
	return self;
}

- (void)dealloc {
	[self cleanupResources];
}

+ (NSString *)descriptorPathPrefix {
#if defined(_WIN32)
	return nil;
#else
	struct stat zeroStat;
	if (stat("/dev/fd/0", &zeroStat) == 0) {
		struct stat ownStat;
		if (fstat(0, &ownStat) == 0 && zeroStat.st_dev == ownStat.st_dev && zeroStat.st_ino == ownStat.st_ino) {
			return @"/dev/fd/";
		}
	}
	if (stat("/proc/self/fd/0", &zeroStat) == 0) {
		struct stat ownStat;
		if (fstat(0, &ownStat) == 0 && zeroStat.st_dev == ownStat.st_dev && zeroStat.st_ino == ownStat.st_ino) {
			return @"/proc/self/fd/";
		}
	}
	return nil;
#endif
}

- (NSString *)descriptorPathPrefixLocked {
	if (_descriptorPathPrefix == nil) {
		NSString *prefix = [MADVerifiedResult descriptorPathPrefix];
		_descriptorPathPrefix = prefix ?: @"";
	}
	return _descriptorPathPrefix.length > 0 ? _descriptorPathPrefix : nil;
}

- (BOOL)isClosed {
	[_lock lock];
	BOOL closed = _closed;
	[_lock unlock];
	return closed;
}

- (BOOL)isInvalidated {
	[_lock lock];
	BOOL invalidated = _invalidated;
	[_lock unlock];
	return invalidated;
}

- (NSString *)publicationId { return _publicationId; }
- (NSString *)generation { return _rootGeneration; }
- (NSString *)metadataSha256 { return _metadataSha256; }
- (BOOL)metadataValidated { return _metadataValidated; }
- (BOOL)wholePublicationMapsVerified { return _wholePublicationMapsVerified; }
- (NSArray<NSString *> *)warnings { return _warnings; }
- (MADReceiptV3CheckedFacts)checkedFacts { return _checkedFacts; }
- (MADVerifiedResultAdapter)adapterUsed { return _adapterUsed; }
- (NSURL *)snapshotDirectoryURL { return _snapshotDirectoryURL; }

- (MADReceiptV3VerificationState)verificationState {
	[_lock lock];
	MADReceiptV3VerificationState state = _verificationState;
	[_lock unlock];
	return state;
}

- (NSString *)verificationStateToken {
	return MADReceiptV3VerificationStateToken(self.verificationState);
}

- (uint64_t)totalMapBytesVerified {
	[_lock lock];
	uint64_t value = _totalMapBytesVerified;
	[_lock unlock];
	return value;
}

- (uint64_t)totalRowBytesVerified {
	[_lock lock];
	uint64_t value = _totalRowBytesVerified;
	[_lock unlock];
	return value;
}

- (uint64_t)totalSnapshotBytesCopied {
	[_lock lock];
	uint64_t value = _totalSnapshotBytesCopied;
	[_lock unlock];
	return value;
}

- (NSUInteger)activeLeaseCount {
	[_lock lock];
	NSUInteger count = _activeLeases.count;
	[_lock unlock];
	return count;
}

- (NSUInteger)leasedConnectionCount {
	[_lock lock];
	NSUInteger count = _openConnectionCount;
	[_lock unlock];
	return count;
}

- (BOOL)hasActivePins {
	[_lock lock];
	BOOL active = _pins.count > 0;
	[_lock unlock];
	return active;
}

- (NSArray<NSString *> *)rowContentVerifiedEntryGenerations {
	[_lock lock];
	NSMutableArray *generations = [NSMutableArray array];
	for (MADVerifiedEntryState *state in _orderedEntries) {
		if (state.rowContentVerified) [generations addObject:state.generation];
	}
	[_lock unlock];
	return [generations copy];
}

- (MADVerifiedResultEntry *)snapshotForState:(MADVerifiedEntryState *)state {
	MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
	MADVerifiedResultEntry *entry = [[MADVerifiedResultEntry alloc] init];
	entry.queryIdentifier = state.queryIdentifier;
	entry.generation = state.generation;
	entry.rowFile = receiptEntry.rowFile;
	entry.columnMapFile = receiptEntry.columnMapFile;
	entry.rowCount = receiptEntry.rowCount;
	entry.columns = receiptEntry.columns;
	entry.rowContentVerified = state.rowContentVerified;
	entry.verifiedColumnMapData = state.mapData;
	entry.observedRowFileSha256 = state.observedRowFileSha256;
	entry.observedRowFileBytes = state.observedRowFileBytes;
	entry.observedColumnMapSha256 = state.observedColumnMapSha256;
	entry.observedColumnMapBytes = state.observedColumnMapBytes;
	return entry;
}

- (MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier == nil) return nil;
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	MADVerifiedResultEntry *entry = state != nil ? [self snapshotForState:state] : nil;
	[_lock unlock];
	return entry;
}

- (MADVerifiedResultEntry *)entryForGeneration:(NSString *)generation {
	if (generation == nil) return nil;
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByGeneration[generation];
	MADVerifiedResultEntry *entry = state != nil ? [self snapshotForState:state] : nil;
	[_lock unlock];
	return entry;
}

- (NSArray<MADVerifiedResultLease *> *)snapshotLeasesForEntry:(MADVerifiedEntryState *)state {
	[_lock lock];
	NSMutableArray *result = [NSMutableArray array];
	for (MADVerifiedResultLease *lease in _activeLeases) {
		if (state == nil || lease.verifiedEntryState == state) [result addObject:lease];
	}
	[_lock unlock];
	return result;
}

- (void)connectionDidOpen:(MADVerifiedResultLease *)lease {
	(void)lease;
	[_lock lock];
	_openConnectionCount += 1;
	[_lock unlock];
}

- (void)connectionDidClose:(MADVerifiedResultLease *)lease {
	(void)lease;
	[_lock lock];
	if (_openConnectionCount > 0) _openConnectionCount -= 1;
	[_lock unlock];
}

- (void)leaseDidEnd:(MADVerifiedResultLease *)lease {
	[_lock lock];
	[_activeLeases removeObject:lease];
	BOOL shouldCleanup = (_invalidated || _closing) && _activeLeases.count == 0;
	[_lock unlock];
	if (shouldCleanup) [self cleanupResources];
}

- (void)invalidateEntry:(MADVerifiedEntryState *)state error:(NSError *)error {
	if (state == nil) return;
	BOOL contentFailure = YES;
	[_lock lock];
	if (state.invalidError == nil) state.invalidError = [error copy];
	state.invalid = YES;
	state.rowContentVerified = NO;
	_verificationState = MADReceiptV3VerificationStateContentInvalid;
	[_lock unlock];
	NSArray<MADVerifiedResultLease *> *leases = [self snapshotLeasesForEntry:state];
	for (MADVerifiedResultLease *lease in leases) {
		[lease invalidateWithError:error];
	}
	if (contentFailure) {
		(void)error;
	}
}

- (void)invalidateAllLeasesWithError:(NSError *)error {
	[_lock lock];
	NSArray<MADVerifiedResultLease *> *leases = [_activeLeases allObjects];
	[_lock unlock];
	for (MADVerifiedResultLease *lease in leases) {
		[lease invalidateWithError:error];
	}
}

- (BOOL)revalidateEntryState:(MADVerifiedEntryState *)state
					   fresh:(BOOL)fresh
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	[state.verificationLock lock];
	@try {
		[_lock lock];
		BOOL handleClosed = _closed || _closing || _invalidated;
		NSError *handleFailure = [_failureError copy];
		BOOL (^cancellation)(void) = _cancellation;
		BOOL entryInvalid = state.invalid;
		NSError *entryFailure = [state.invalidError copy];
		BOOL verified = state.rowContentVerified;
		int rowFD = state.rowFD;
		int snapshotFD = state.snapshotFD;
		MADVerifiedFileIdentity rowIdentity = state.rowIdentity;
		MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
		MADVerifiedResultAdapter adapter = state.rowAdapter;
		[_lock unlock];
		if (handleClosed) {
			if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return NO;
		}
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			[self cancelWithError:cancelled];
			if (error != NULL) *error = cancelled;
			return NO;
		}
		if (entryInvalid) {
			if (error != NULL) *error = entryFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			return NO;
		}
		if (!verified) {
			NSError *notVerified = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_row_not_verified",
				@"The result entry's row content has not been verified.", state.generation, nil);
			if (error != NULL) *error = notVerified;
			return NO;
		}
		int fd = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowFD : snapshotFD;
		MADVerifiedFileIdentity expected = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowIdentity : snapshotIdentity;
		if (fd < 0) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_descriptor_closed",
				@"The verified result descriptor is no longer open.", state.generation, nil);
			return NO;
		}
		MADVerifiedFileIdentity current = MADVerifiedIdentityFromFD(fd);
		if (!MADVerifiedFileIdentityEqual(&expected, &current)) {
			NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_identity_changed",
				@"The verified row database changed after verification.", state.generation, nil);
			[self invalidateEntry:state error:changed];
			if (error != NULL) *error = changed;
			return NO;
		}
		if (fresh) {
			// Pathname/sidecar/privacy checks are operation-boundary checks; a
			// connection already holds the verified descriptor or snapshot and must
			// not repeat full path validation for every row.
			if (![self validatePathStateForEntryState:state error:error]) return NO;
			NSError *hashError = nil;
			if (!MADVerifiedHashDescriptor(fd, state.receiptEntry.integrity.rowFileBytes,
										   state.receiptEntry.integrity.rowFileSha256, cancellation, NULL, &hashError)) {
				MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
				if (!MADVerifiedFileIdentityEqual(&expected, &after) && hashError != nil &&
					![hashError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
					hashError = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
						@"The verified row database changed during verification.", state.generation, hashError);
				}
				if (hashError != nil && [hashError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
					[self cancelWithError:hashError];
				} else {
					[self invalidateEntry:state error:hashError];
				}
				if (error != NULL) *error = hashError;
				return NO;
			}
			MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
			if (!MADVerifiedFileIdentityEqual(&expected, &after)) {
				NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
					@"The verified row database changed during verification.", state.generation, nil);
				[self invalidateEntry:state error:changed];
				if (error != NULL) *error = changed;
				return NO;
			}
			[_lock lock];
			_totalRowBytesVerified += state.receiptEntry.integrity.rowFileBytes;
			[_lock unlock];
		}
		return YES;
	} @finally {
		[state.verificationLock unlock];
	}
}

- (BOOL)validatePathStateForEntryState:(MADVerifiedEntryState *)state
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[state.verificationLock lock];
	@try {
		[_lock lock];
		BOOL handleBad = _closed || _closing || _invalidated;
		BOOL entryInvalid = state.invalid;
		NSError *failure = [state.invalidError copy];
		MADVerifiedResultAdapter adapter = state.rowAdapter;
		NSURL *rowURL = state.rowURL;
		MADVerifiedFileIdentity rowIdentity = state.rowIdentity;
		NSURL *snapshotURL = state.snapshotURL;
		MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
		[_lock unlock];
		if (handleBad) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return NO;
		}
		if (entryInvalid) {
			if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			return NO;
		}
		if (adapter == MADVerifiedResultAdapterDescriptorPath) {
			// If the pathname still names the verified inode, any sidecar would make
			// the published bytes unfinalized; a replacement pathname does not divert
			// the descriptor-bound connection.
	#if !defined(_WIN32)
			struct stat pathStat;
			if (stat(rowURL.path.fileSystemRepresentation, &pathStat) == 0 &&
				(uint64_t)pathStat.st_dev == rowIdentity.dev && (uint64_t)pathStat.st_ino == rowIdentity.ino) {
				NSError *sidecarError = nil;
				if (!MADVerifiedCheckNoSidecars(rowURL.path, @"row_file", state.generation, &sidecarError)) {
					[self invalidateEntry:state error:sidecarError];
					if (error != NULL) *error = sidecarError;
					return NO;
				}
			}
	#endif
		} else if (snapshotURL != nil) {
			NSError *storageError = nil;
			if (![MADPrivateStorage validateManagedFileAtURL:snapshotURL error:&storageError]) {
				NSError *snapshotFailure = MADVerifiedErrorForStorage(storageError, @"snapshot_unavailable",
					@"The verified snapshot is no longer available.");
				[self invalidateEntry:state error:snapshotFailure];
				if (error != NULL) *error = snapshotFailure;
				return NO;
			}
			MADVerifiedFileIdentity pathIdentity = MADVerifiedIdentityFromPath(snapshotURL.path);
			if (!MADVerifiedFileIdentityEqual(&snapshotIdentity, &pathIdentity)) {
				NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_path_changed",
					@"The verified snapshot changed after verification.", state.generation, nil);
				[self invalidateEntry:state error:changed];
				if (error != NULL) *error = changed;
				return NO;
			}
		}
		return YES;
	} @finally {
		[state.verificationLock unlock];
	}
}

- (BOOL)revalidateEntryForQueryIdentifier:(NSString *)queryIdentifier
									fresh:(BOOL)fresh
									error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (queryIdentifier == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_query_identifier",
			@"A query identifier is required.", nil, nil);
		return NO;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	[_lock unlock];
	return [self revalidateEntryState:state fresh:fresh error:error];
}

- (BOOL)revalidateLease:(MADVerifiedResultLease *)lease
				  fresh:(BOOL)fresh
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	return [self revalidateEntryState:state fresh:fresh error:error];
}

- (MADDatabaseConnection *)newConnectionForLease:(MADVerifiedResultLease *)lease
										   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	if (![self revalidateEntryState:state fresh:NO error:error]) return nil;
	if (![self validatePathStateForEntryState:state error:error]) return nil;
	[_lock lock];
	BOOL usable = !_closed && !_closing && !_invalidated && !state.invalid && state.rowContentVerified;
	NSString *sqliteFilename = [state.sqliteFilename copy];
	NSURL *boundURL = state.boundDatabaseURL;
	[_lock unlock];
	if (!usable || sqliteFilename.length == 0 || boundURL == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_refused",
			@"The verified result cannot supply a connection.", state.generation, nil);
		return nil;
	}
	return [[MADDatabaseConnectionSqlite3 alloc] initWithVerifiedSQLiteFilename:sqliteFilename
															   boundDatabaseURL:boundURL
																  verifiedLease:lease];
}

- (MADVerifiedResultLease *)leaseForEntryState:(MADVerifiedEntryState *)state
										 fresh:(BOOL)fresh
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	[_lock lock];
	BOOL usable = !_closed && !_closing && !_invalidated;
	NSError *failure = [_failureError copy];
	[_lock unlock];
	if (!usable) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return nil;
	}
	if (!state.rowContentVerified || fresh) {
		if (![self verifyEntryState:state fresh:fresh error:error]) return nil;
	} else if (![self revalidateEntryState:state fresh:NO error:error]) {
		return nil;
	}
	[_lock lock];
	if (_closed || _closing || _invalidated || state.invalid) {
		NSError *handleFailure = _failureError;
		[_lock unlock];
		if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return nil;
	}
	MADVerifiedResultLease *lease = [[MADVerifiedResultLease alloc] initWithHandle:self entry:state generation:state.generation];
	[_activeLeases addObject:lease];
	[_lock unlock];
	return lease;
}

- (nullable id<MADVerifiedRowLease>)newLeaseForEntryGeneration:(NSString *)generation
										  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (generation == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_generation",
			@"An entry generation is required.", nil, nil);
		return nil;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByGeneration[generation];
	[_lock unlock];
	return [self leaseForEntryState:state fresh:fresh error:error];
}

#pragma mark - Verification

- (BOOL)verifyEntryState:(MADVerifiedEntryState *)state
				   fresh:(BOOL)fresh
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	[state.verificationLock lock];
	@try {
		[_lock lock];
		BOOL handleBad = _closed || _closing || _invalidated;
		NSError *handleFailure = [_failureError copy];
		BOOL (^cancellation)(void) = _cancellation;
		BOOL hasOpenVerifiedDescriptor = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath)
			? (state.rowFD >= 0)
			: (state.rowAdapter == MADVerifiedResultAdapterPrivateSnapshot ? (state.snapshotFD >= 0) : NO);
		BOOL needsRow = (!state.rowContentVerified || fresh || !hasOpenVerifiedDescriptor);
		MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
		NSURL *rowURL = state.rowURL;
		NSURL *mapURL = state.mapURL;
		BOOL needMap = (state.mapData == nil);
		[_lock unlock];
		if (handleBad) {
			if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return NO;
		}
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			[self cancelWithError:cancelled];
			if (error != NULL) *error = cancelled;
			return NO;
		}
		// Map bytes for an entry whose row was not previously verified.
		if (needMap) {
			if (state.mapData == nil) {
				NSData *mapData = nil;
				MADReceiptV3MapObservation *observation = nil;
				uint64_t mapBytes = 0;
				if (!MADVerifiedVerifyMapFile(mapURL, receiptEntry, cancellation, &mapData, &observation, &mapBytes, error)) {
					if (error != NULL && *error != nil && [(*error).userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
						[self cancelWithError:*error];
					} else {
						[self invalidateEntry:state error:(error != NULL ? *error : nil)];
					}
					return NO;
				}
				[_lock lock];
				uint64_t retained = 0;
				for (MADVerifiedEntryState *other in _orderedEntries) {
					if (other.mapData != nil) retained += other.mapData.length;
				}
				if (retained + mapData.length > MADVerifiedMaximumRetainedMapBytes) {
					[_lock unlock];
					NSError *tooLarge = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"retained_map_bytes_exceeded",
						@"The publication's retained maps exceed this build's memory limit.", state.generation, nil);
					if (error != NULL) *error = tooLarge;
					return NO;
				}
				state.mapData = mapData;
				state.observedColumnMapSha256 = observation.observedColumnMapSha256;
				state.observedColumnMapBytes = (uint64_t)observation.observedColumnMapBytes.unsignedLongLongValue;
				_totalMapBytesVerified += mapBytes;
				[_lock unlock];
			}
		}
		if (!needsRow) return YES;
		BOOL mustOpen = !hasOpenVerifiedDescriptor;
		MADVerifiedResultAdapter adapter = MADVerifiedResultAdapterAutomatic;
		if (mustOpen) {
			NSString *prefix = nil;
			[_lock lock];
			prefix = [self descriptorPathPrefixLocked];
			MADVerifiedResultAdapter requested = _options.adapter;
			[_lock unlock];
			if (requested == MADVerifiedResultAdapterAutomatic) {
				adapter = (prefix.length > 0) ? MADVerifiedResultAdapterDescriptorPath : MADVerifiedResultAdapterPrivateSnapshot;
			} else if (requested == MADVerifiedResultAdapterDescriptorPath) {
				if (prefix.length == 0) {
					NSError *unavailable = MADVerifiedError(MADVerifiedResultErrorAdapterUnavailable, @"unsupported_publication", @"descriptor_path_unavailable",
						@"Descriptor-bound verified connections are not available on this platform.", state.generation, nil);
					if (error != NULL) *error = unavailable;
					return NO;
				}
				adapter = MADVerifiedResultAdapterDescriptorPath;
			} else {
				adapter = MADVerifiedResultAdapterPrivateSnapshot;
			}
			NSString *rowPath = rowURL.path;
			if (!MADVerifiedCheckNoSidecars(rowPath, @"row_file", state.generation, error)) return NO;
			NSError *storageError = nil;
			if (![MADPrivateStorage validateManagedFileAtURL:rowURL error:&storageError]) {
				if (error) *error = MADVerifiedErrorForStorage(storageError, @"row_file_unavailable",
					@"The published row database is missing or not owner-private.");
				return NO;
			}
			NSError *claimError = nil;
			MADPrivateVerifiedReaderClaim *claim = [MADPrivateStorage acquireVerifiedReaderClaimAtURL:rowURL error:&claimError];
			if (claim == nil) {
				if (error) {
					if (claimError != nil && [claimError.domain isEqualToString:MADPrivateStorageErrorDomain] &&
						claimError.code == MADPrivateStorageErrorDatabaseInUse) {
						*error = MADVerifiedError(MADVerifiedResultErrorDatabaseInUse, nil, @"database_in_use",
							@"The row database is in use by an active SQLite connection.", state.generation, claimError);
					} else {
						*error = MADVerifiedErrorForStorage(claimError, @"row_file_claim_failed",
							@"The row database could not be claimed for verified reading.");
					}
				}
				return NO;
			}
			state.readerClaim = claim;
			MADVerifiedFileIdentity identity;
			int sourceFD = -1;
			if (!MADVerifiedOpenVerifiedFileReadOnly(rowURL, @"row_file", &identity, &sourceFD, error)) {
				[claim releaseClaim];
				state.readerClaim = nil;
				return NO;
			}
			if (!MADVerifiedCheckNoSidecars(rowPath, @"row_file", state.generation, error)) {
				MADVerifiedCloseFD(&sourceFD);
				[claim releaseClaim];
				state.readerClaim = nil;
				return NO;
			}
			if (identity.size != receiptEntry.integrity.rowFileBytes) {
				MADVerifiedCloseFD(&sourceFD);
				[claim releaseClaim];
				state.readerClaim = nil;
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
					@"The verified row database length disagrees with the receipt.", state.generation, nil);
				return NO;
			}
			MADVerifiedRunInterlock(@"row_open_before_hash");
			if (adapter == MADVerifiedResultAdapterDescriptorPath) {
				uint64_t observed = 0;
				NSError *hashError = nil;
				if (!MADVerifiedHashDescriptor(sourceFD, receiptEntry.integrity.rowFileBytes, receiptEntry.integrity.rowFileSha256,
											   cancellation, &observed, &hashError)) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (hashError != nil && [hashError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
						[self cancelWithError:hashError];
					}
					if (error) *error = hashError;
					return NO;
				}
				MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(sourceFD);
				if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
						@"The verified row database changed during verification.", state.generation, nil);
					return NO;
				}
				MADVerifiedRunInterlock(@"row_hashed_before_store");
				[_lock lock];
				NSString *prefixLocked = [self descriptorPathPrefixLocked];
				NSString *uri = [NSString stringWithFormat:@"file:%@%d?mode=ro&immutable=1", prefixLocked, sourceFD];
				NSURL *boundURL = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@%d", prefixLocked, sourceFD]];
				state.rowFD = sourceFD;
				state.rowIdentity = identity;
				state.sqliteFilename = uri;
				state.boundDatabaseURL = boundURL;
				state.rowAdapter = MADVerifiedResultAdapterDescriptorPath;
				state.observedRowFileSha256 = receiptEntry.integrity.rowFileSha256;
				state.observedRowFileBytes = observed;
				state.rowContentVerified = YES;
				_totalRowBytesVerified += observed;
				_adapterUsed = MADVerifiedResultAdapterDescriptorPath;
				[_lock unlock];
			} else {
				// Owner-private verified snapshot: copy and hash the exact bytes that
				// SQLite will consume, then open SQLite against the verified snapshot.
				NSURL *snapshotDirectory = nil;
				[_lock lock];
				snapshotDirectory = _snapshotDirectoryURL;
				[_lock unlock];
				if (snapshotDirectory == nil) {
					NSString *dirName = [NSString stringWithFormat:@"mad-verified-%@", NSUUID.UUID.UUIDString.lowercaseString];
					NSURL *dirURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:dirName] isDirectory:YES];
					NSError *dirError = nil;
					if (![MADPrivateStorage prepareManagedDirectoryAtURL:dirURL createIfMissing:YES error:&dirError]) {
						MADVerifiedCloseFD(&sourceFD);
						[claim releaseClaim];
						state.readerClaim = nil;
						if (error) *error = MADVerifiedErrorForStorage(dirError, @"snapshot_directory_failed",
							@"The verified snapshot directory could not be created.");
						return NO;
					}
					[_lock lock];
					if (_snapshotDirectoryURL == nil) _snapshotDirectoryURL = dirURL;
					snapshotDirectory = _snapshotDirectoryURL;
					[_lock unlock];
				}
				NSURL *snapshotURL = [snapshotDirectory URLByAppendingPathComponent:
					[NSString stringWithFormat:@"%@.maddb", state.generation]];
				__block NSError *copyError = nil;
				__block uint64_t copied = 0;
				BOOL wrote = [MADPrivateStorage writePrivateFileAtURL:snapshotURL durable:NO error:&copyError writer:^BOOL(NSURL *temporaryURL, NSError * _Nullable __autoreleasing *writerError) {
					NSError *local = nil;
					BOOL okCopy = MADVerifiedCopyAndHashToSnapshot(sourceFD, receiptEntry.integrity.rowFileBytes,
																   receiptEntry.integrity.rowFileSha256, temporaryURL,
																   cancellation, &copied, &local);
					if (!okCopy && writerError != NULL) *writerError = local;
					return okCopy;
				}];
				MADVerifiedFileIdentity afterCopy = MADVerifiedIdentityFromFD(sourceFD);
				MADVerifiedCloseFD(&sourceFD);
				if (!wrote) {
					[claim releaseClaim];
					state.readerClaim = nil;
					if (copyError != nil && [copyError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
						[self cancelWithError:copyError];
					}
					if (error) *error = copyError ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
						@"The verified snapshot could not be created.", state.generation, nil);
					return NO;
				}
				if (!MADVerifiedFileIdentityEqual(&identity, &afterCopy)) {
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
						@"The verified row database changed during verification.", state.generation, nil);
					return NO;
				}
				MADVerifiedFileIdentity snapshotIdentity;
				int snapshotFD = -1;
				if (!MADVerifiedOpenVerifiedFileReadOnly(snapshotURL, @"snapshot", &snapshotIdentity, &snapshotFD, error)) {
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					return NO;
				}
				if (snapshotIdentity.size != receiptEntry.integrity.rowFileBytes) {
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_length_mismatch",
						@"The verified snapshot length disagrees with the receipt.", state.generation, nil);
					return NO;
				}
				MADVerifiedRunInterlock(@"row_hashed_before_store");
				NSString *uri = [NSString stringWithFormat:@"%@?mode=ro&immutable=1", snapshotURL.absoluteString];
				[_lock lock];
				state.snapshotURL = snapshotURL;
				state.snapshotFD = snapshotFD;
				state.snapshotIdentity = snapshotIdentity;
				state.rowIdentity = identity;
				state.sqliteFilename = uri;
				state.boundDatabaseURL = snapshotURL;
				state.rowAdapter = MADVerifiedResultAdapterPrivateSnapshot;
				state.observedRowFileSha256 = receiptEntry.integrity.rowFileSha256;
				state.observedRowFileBytes = receiptEntry.integrity.rowFileBytes;
				state.rowContentVerified = YES;
				_totalRowBytesVerified += receiptEntry.integrity.rowFileBytes;
				_totalSnapshotBytesCopied += copied;
				_adapterUsed = MADVerifiedResultAdapterPrivateSnapshot;
				[_lock unlock];
			}
			return YES;
		}
		// Re-verify an already-open verified descriptor/snapshot (fresh operation
		// boundary); never reopens the cache pathname.
		return [self revalidateEntryState:state fresh:fresh error:error];
	} @finally {
		[state.verificationLock unlock];
	}
}

- (BOOL)verifyFreshForQueryIdentifiers:(NSArray<NSString *> *)queryIdentifiers
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	NSMutableArray<MADVerifiedEntryState *> *states = [NSMutableArray array];
	if (queryIdentifiers == nil || queryIdentifiers.count == 0) {
		for (MADVerifiedEntryState *state in _orderedEntries) {
			if (state.rowContentVerified) [states addObject:state];
		}
	} else {
		for (NSString *identifier in queryIdentifiers) {
			MADVerifiedEntryState *state = _entriesByQueryIdentifier[identifier];
			if (state == nil) {
				[_lock unlock];
				if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
					@"The requested result entry is not part of this verified publication.", nil, nil);
				return NO;
			}
			[states addObject:state];
		}
	}
	[_lock unlock];
	for (MADVerifiedEntryState *state in states) {
		if (![self verifyEntryState:state fresh:YES error:error]) return NO;
	}
	return YES;
}

- (MADDataTableFast *)newVerifiedTableForQueryIdentifier:(NSString *)queryIdentifier
							   freshContentVerification:(BOOL)fresh
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (queryIdentifier == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_query_identifier",
			@"A query identifier is required.", nil, nil);
		return nil;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	[_lock unlock];
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	if (![self verifyEntryState:state fresh:fresh error:error]) return nil;
	NSData *mapData = nil;
	NSString *generation = nil;
	NSURL *rowURL = nil;
	[_lock lock];
	mapData = state.mapData;
	generation = state.generation;
	rowURL = state.rowURL;
	BOOL usable = !_closed && !_closing && !_invalidated && !state.invalid && state.rowContentVerified;
	[_lock unlock];
	if (!usable || mapData == nil || rowURL == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_not_usable",
			@"The verified result entry is no longer usable.", generation, nil);
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:0];
	NSError *loadError = nil;
	if (![table loadVerifiedMapData:mapData entryGeneration:generation rowDatabaseURL:rowURL verifiedSource:self error:&loadError]) {
		[table closeConnections];
		if (error != NULL) *error = loadError;
		return nil;
	}
	return table;
}

- (MADReportExportSource *)newVerifiedExportSourceForQueryIdentifier:(NSString *)queryIdentifier
															   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADDataTableFast *table = [self newVerifiedTableForQueryIdentifier:queryIdentifier freshContentVerification:NO error:error];
	if (table == nil) return nil;
	MADReportExportSource *source = [MADReportExportSource verifiedSourceWithTable:table error:error];
	if (source == nil) [table closeConnections];
	return source;
}

#pragma mark - Cancellation, invalidation and release

- (void)cancelWithError:(NSError *)error {
	[_lock lock];
	if (_invalidated || _closed) {
		[_lock unlock];
		return;
	}
	_invalidated = YES;
	_failureError = [error copy];
	_verificationState = MADReceiptV3VerificationStateCancelled;
	[_lock unlock];
	[self invalidateAllLeasesWithError:error];
	[_lock lock];
	BOOL shouldCleanup = _activeLeases.count == 0;
	[_lock unlock];
	if (shouldCleanup) [self cleanupResources];
}

- (void)invalidateWithReason:(NSString *)reason {
	NSError *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, reason ?: @"invalidated",
		@"The verified result was invalidated.", nil, nil);
	[_lock lock];
	if (_invalidated || _closed) {
		[_lock unlock];
		return;
	}
	_invalidated = YES;
	_failureError = error;
	[_lock unlock];
	[self invalidateAllLeasesWithError:error];
	[_lock lock];
	BOOL shouldCleanup = _activeLeases.count == 0;
	[_lock unlock];
	if (shouldCleanup) [self cleanupResources];
}

- (BOOL)closeWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self closeWithTimeout:_options.closeTimeout cancellation:nil error:error];
}

- (BOOL)closeWithTimeout:(NSTimeInterval)timeout
			cancellation:(BOOL (^)(void))cancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	BOOL alreadyFinished = _cleanupFinished;
	BOOL alreadyClosing = _closing;
	if (!_closed) _closing = YES;
	NSError *failure = _failureError;
	[_lock unlock];
	if (alreadyFinished) return YES;
	if (!alreadyClosing) {
		NSError *invalidation = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"closed",
			@"The verified result handle was closed.", nil, nil);
		[_lock lock];
		if (_failureError == nil && !_invalidated) _failureError = invalidation;
		[_lock unlock];
		[self invalidateAllLeasesWithError:(failure ?: invalidation)];
	}
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:(timeout > 0 ? timeout : 0)];
	for (;;) {
		if (cancellation != NULL && cancellation()) {
			if (error != NULL) *error = MADVerifiedCancelledError();
			return NO;
		}
		[_lock lock];
		NSUInteger remaining = _activeLeases.count;
		[_lock unlock];
		if (remaining == 0) break;
		if ([deadline timeIntervalSinceNow] <= 0) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorCloseTimedOut, nil, @"close_timed_out",
				@"The verified result could not close because dependent readers remain active.", nil, nil);
			return NO;
		}
		[NSThread sleepForTimeInterval:0.005];
	}
	[self cleanupResources];
	return YES;
}

- (void)cleanupResources {
	[_lock lock];
	if (_cleanupStarted) {
		[_lock unlock];
		return;
	}
	_cleanupStarted = YES;
	NSArray<MADVerifiedEntryState *> *entries = _orderedEntries;
	NSArray<MADPublicationPin *> *pins = [_pins copy];
	[_pins removeAllObjects];
	NSURL *snapshotDirectory = _snapshotDirectoryURL;
	_snapshotDirectoryURL = nil;
	[_lock unlock];
	for (MADVerifiedEntryState *state in entries) {
		[state.verificationLock lock];
		int rowFD = state.rowFD;
		MADVerifiedCloseFD(&rowFD);
		state.rowFD = rowFD;
		int snapshotFD = state.snapshotFD;
		MADVerifiedCloseFD(&snapshotFD);
		state.snapshotFD = snapshotFD;
		MADPrivateVerifiedReaderClaim *claim = state.readerClaim;
		state.readerClaim = nil;
		[claim releaseClaim];
		[state.verificationLock unlock];
	}
	if (snapshotDirectory != nil) {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		NSArray<NSURL *> *contents = [fileManager contentsOfDirectoryAtURL:snapshotDirectory includingPropertiesForKeys:nil options:0 error:NULL];
		for (NSURL *url in contents) {
			[fileManager removeItemAtURL:url error:NULL];
		}
		[fileManager removeItemAtURL:snapshotDirectory error:NULL];
	}
	for (MADPublicationPin *pin in pins) {
		[pin releasePin];
	}
	[_lock lock];
	_cleanupFinished = YES;
	_closed = YES;
	[_lock unlock];
}

#pragma mark - Open

+ (nullable instancetype)openVerifiedResultInCacheDirectory:(NSURL *)cacheDirectory
												   evidence:(MADVerifiedResultEvidence *)evidence
													options:(MADVerifiedResultOptions *)options
											   cancellation:(BOOL (^)(void))cancellation
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (cacheDirectory == nil || evidence == nil) {
		[NSException raise:NSInvalidArgumentException format:@"A cache directory and verification evidence are required."];
	}
	if (error != NULL) *error = nil;
	MADVerifiedResult *handle = [[MADVerifiedResult alloc] init];
	handle->_evidence = evidence;
	handle->_options = options ?: [[MADVerifiedResultOptions alloc] init];
	handle->_cancellation = [cancellation copy];
	handle->_verificationState = MADReceiptV3VerificationStateDiscovered;
	BOOL (^cancel)(void) = handle->_cancellation;
	if (MADVerifiedCancellationRequested(cancel)) {
		if (error != NULL) *error = MADVerifiedCancelledError();
		return nil;
	}
	// Private cache root only; never widen permissions or create a directory.
	if (![MADPrivateStorage managedDirectoryIsPrivateAtURL:cacheDirectory]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorPermission, @"context_incompatible", @"cache_directory_not_private",
			@"The result cache directory is not owner-private; verified reading was refused.", nil, nil);
		return nil;
	}
	NSError *lockError = nil;
	MADPublicationLock *publicationLock = [MADPublicationLock lockForCacheDirectory:cacheDirectory
																		   timeout:handle->_options.lockTimeout
																	  cancellation:cancel
																			 error:&lockError];
	if (publicationLock == nil) {
		if (error) {
			if (MADVerifiedCancellationRequested(cancel) || lockError == nil) *error = MADVerifiedCancelledError();
			else *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"publication_lock_failed",
				@"The publication lock could not be acquired.", nil, lockError);
		}
		return nil;
	}
	NSError *openError = nil;
	BOOL lockedOK = NO;
	NSData *receiptData = nil;
	MADReceiptV3Receipt *parsedReceipt = nil;
	NSArray<MADPublicationPin *> *pins = nil;
	NSArray<MADVerifiedEntryState *> *entries = nil;
	NSDictionary *entriesByQueryIdentifier = nil;
	NSDictionary *entriesByGeneration = nil;
	@try {
		NSURL *receiptURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
		NSString *receiptPath = receiptURL.path;
		if (!MADVerifiedPathExistsIncludingSymlink(receiptPath)) {
			openError = MADVerifiedError(MADVerifiedResultErrorReceiptUnavailable, @"incomplete_publication", @"receipt_missing",
				@"The result has no publication receipt.", nil, nil);
			lockedOK = NO;
		} else {
			@try {
				NSError *storageError = nil;
				if (![MADPrivateStorage validateManagedFileAtURL:receiptURL error:&storageError]) {
					openError = MADVerifiedErrorForStorage(storageError, @"receipt_unavailable",
						@"The publication receipt is missing or not owner-private.");
				} else {
					MADVerifiedFileIdentity identity;
					int fd = -1;
					if (!MADVerifiedOpenVerifiedFileReadOnly(receiptURL, @"receipt", &identity, &fd, &openError)) {
						// error set
					} else {
						@try {
							if (identity.size == 0 || identity.size > MADVerifiedMaximumReceiptBytes) {
								openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"malformed_receipt", @"receipt_size_invalid",
									@"The publication receipt has an invalid size.", nil, nil);
							} else {
								NSData *data = nil;
								if (!MADVerifiedReadDescriptorBytes(fd, identity.size, cancel, &data, &openError)) {
									// error set
								} else {
									MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
									if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
										openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"receipt_changed_during_read",
											@"The publication receipt changed while it was read.", nil, nil);
									} else {
										receiptData = data;
									}
								}
							}
						} @finally {
							MADVerifiedCloseFD(&fd);
						}
					}
				}
			} @catch (NSException *exception) {
				openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"malformed_receipt", @"receipt_parse_exception",
					@"The publication receipt could not be read.", nil, nil);
			}
			if (openError == nil && receiptData != nil) {
				NSError *parseError = nil;
				parsedReceipt = MADReceiptV3ParseReceipt(receiptData, &parseError);
				if (parsedReceipt == nil) {
					NSString *category = parseError.userInfo[MADReceiptV3FailureCategoryErrorKey];
					NSString *reason = parseError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"invalid_receipt";
					if ([reason isEqualToString:@"unsupported_version"]) {
						int64_t version = 0;
						id tree = MADReceiptV3ParseJSONData(receiptData, NULL);
						if ([tree isKindOfClass:[MADReceiptV3JSONObject class]]) {
							id versionObject = [(MADReceiptV3JSONObject *)tree objectForKey:@"version"];
							if ([versionObject isKindOfClass:[MADReceiptV3JSONNumber class]]) {
								[(MADReceiptV3JSONNumber *)versionObject getCanonicalIntegerValue:&version error:NULL];
							}
						}
						if (version == 1 || version == 2) {
							openError = MADVerifiedError(MADVerifiedResultErrorUnverifiedHistorical, @"unverified_historical", @"legacy_receipt_version",
								@"The cached result uses a legacy receipt version and is not content-verifiable.", nil, parseError);
						} else {
							openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"unsupported_publication", reason,
								@"The publication receipt requires a newer build.", nil, parseError);
						}
					} else if ([category isEqualToString:@"malformed_receipt"]) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category, reason,
							@"The publication receipt is malformed.", nil, parseError);
					} else if ([category isEqualToString:@"unsupported_publication"]) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category, reason,
							@"The publication receipt uses an unsupported feature.", nil, parseError);
					} else {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category ?: @"inconsistent_metadata", reason,
							@"The publication receipt metadata is inconsistent.", nil, parseError);
					}
				}
			}
		}
		if (openError == nil && parsedReceipt != nil) {
			MADReceiptV3Receipt *receipt = parsedReceipt;
			if (handle->_options.expectedPublicationId != nil &&
				![receipt.publicationId isEqualToString:handle->_options.expectedPublicationId]) {
				openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, nil, @"publication_changed",
					@"The current publication is not the expected publication.", receipt.generation, nil);
			}
			NSArray<MADReceiptV3ResultEntry *> *receiptEntries = [NSMutableArray array];
			NSMutableArray *ordered = [NSMutableArray array];
			NSMutableDictionary *byQuery = [NSMutableDictionary dictionary];
			NSMutableDictionary *byGeneration = [NSMutableDictionary dictionary];
			// Root first, then nodes in the receipt's canonical numeric order.
			NSMutableArray<MADReceiptV3ResultEntry *> *allReceiptEntries = [NSMutableArray array];
			[allReceiptEntries addObject:receipt.rootEntry];
			for (NSString *nodeIdentifier in receipt.nodeQueryIdentifiers) {
				MADReceiptV3ResultEntry *nodeEntry = receipt.nodeEntries[nodeIdentifier];
				if (nodeEntry != nil) [allReceiptEntries addObject:nodeEntry];
			}
			(void)receiptEntries;
			for (MADReceiptV3ResultEntry *receiptEntry in allReceiptEntries) {
				MADVerifiedEntryState *state = [[MADVerifiedEntryState alloc] init];
				state.receiptEntry = receiptEntry;
				state.queryIdentifier = receiptEntry.queryIdentifier;
				state.generation = receiptEntry.generation;
				state.rowURL = [cacheDirectory URLByAppendingPathComponent:receiptEntry.rowFile];
				state.mapURL = [cacheDirectory URLByAppendingPathComponent:receiptEntry.columnMapFile];
				[ordered addObject:state];
				byQuery[state.queryIdentifier] = state;
				byGeneration[state.generation] = state;
			}
			// Expected generations / selection are checked under the same lock as
			// the pin acquisition, so selection and pins name one coherent receipt.
			NSDictionary<NSString *, NSString *> *expectedGenerations = handle->_options.expectedGenerationsByQueryIdentifier;
			for (NSString *identifier in expectedGenerations) {
				MADVerifiedEntryState *state = byQuery[identifier];
				NSString *expectedGeneration = expectedGenerations[identifier];
				if (state == nil || ![state.generation isEqualToString:expectedGeneration]) {
					openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, nil, @"expected_generation_not_in_publication",
						@"The requested generation is not part of the current publication.", expectedGeneration, nil);
					break;
				}
			}
			NSArray<NSString *> *selectedIdentifiers = handle->_options.selectedQueryIdentifiers;
			if (selectedIdentifiers.count == 0) selectedIdentifiers = @[@"0"];
			NSMutableSet<NSString *> *selectedSet = [NSMutableSet setWithCapacity:selectedIdentifiers.count];
			if (openError == nil) {
				for (NSString *identifier in selectedIdentifiers) {
					if (![identifier isKindOfClass:[NSString class]] || byQuery[identifier] == nil) {
						openError = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"selected_entry_not_found",
							@"A selected result entry is not part of the publication.", nil, nil);
						break;
					}
					[selectedSet addObject:identifier];
				}
			}
			if (openError == nil) {
				NSMutableArray<MADPublicationPin *> *acquired = [NSMutableArray array];
				for (MADVerifiedEntryState *state in ordered) {
					NSError *pinError = nil;
					MADPublicationPin *pin = [MADPublicationPin pinGeneration:state.generation
															   inCacheDirectory:cacheDirectory
																  alreadyLocked:YES
																		  error:&pinError];
					if (pin == nil) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"incomplete_publication", @"pin_failed",
							@"The publication generation could not be pinned for verified reading.", state.generation, pinError);
						for (MADPublicationPin *prior in acquired) [prior releasePin];
						[acquired removeAllObjects];
						break;
					}
					[acquired addObject:pin];
				}
				if (openError == nil) {
					pins = [acquired copy];
					entries = [ordered copy];
					entriesByQueryIdentifier = [byQuery copy];
					entriesByGeneration = [byGeneration copy];
					handle->_selectedQueryIdentifiers = [selectedSet copy];
					lockedOK = YES;
				}
			}
			if (lockedOK) {
				handle->_publicationId = [receipt.publicationId copy];
				handle->_receiptData = [receiptData copy];
				handle->_rootGeneration = [receipt.generation copy];
				handle->_metadataSha256 = [receipt.metadataSha256 copy];
				handle->_receipt = receipt;
				handle->_orderedEntries = entries;
				handle->_entriesByQueryIdentifier = entriesByQueryIdentifier;
				handle->_entriesByGeneration = entriesByGeneration;
				handle->_pins = [pins mutableCopy];
			}
		}
	} @finally {
		[publicationLock unlock];
	}
	if (!lockedOK || openError != nil) {
		if (error != NULL) *error = openError ?: MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"incomplete_publication", @"publication_selection_failed",
			@"The publication could not be selected.", nil, nil);
		[handle cleanupResources];
		return nil;
	}
	// ---- Expensive verification outside the publication lock ----
	// Verify every retained map exactly (small, bounded) from safe descriptors.
	NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *observations = [NSMutableDictionary dictionary];
	uint64_t mapBytesVerified = 0;
	for (MADVerifiedEntryState *state in entries) {
		if (MADVerifiedCancellationRequested(cancel)) {
			openError = MADVerifiedCancelledError();
			break;
		}
		NSData *mapData = nil;
		MADReceiptV3MapObservation *observation = nil;
		if (!MADVerifiedVerifyMapFile(state.mapURL, state.receiptEntry, cancel, &mapData, &observation, &mapBytesVerified, &openError)) {
			if (openError != nil && [openError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"cancelled"]) {
				openError = MADVerifiedCancelledError();
			}
			break;
		}
		observations[state.generation] = observation;
		state.mapData = mapData;
		state.observedColumnMapSha256 = observation.observedColumnMapSha256;
		state.observedColumnMapBytes = (uint64_t)observation.observedColumnMapBytes.unsignedLongLongValue;
	}
	if (openError == nil) {
		uint64_t retained = 0;
		for (MADVerifiedEntryState *state in entries) retained += state.mapData.length;
		if (retained > MADVerifiedMaximumRetainedMapBytes) {
			openError = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"retained_map_bytes_exceeded",
				@"The publication's retained maps exceed this build's memory limit.", nil, nil);
		}
	}
	if (openError == nil) {
		// Keep only selected entries' map bytes; other entries retain verified
		// metadata and re-verify their map if a row is later requested.
		for (MADVerifiedEntryState *state in entries) {
			if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier] &&
				state.mapData != nil && state.mapData.length > MADVerifiedMaximumColumnMapBytes) {
				// overly defensive; bounded above
			}
		}
		for (MADVerifiedEntryState *state in entries) {
			if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier]) {
				state.mapData = nil;
			}
		}
		MADReceiptV3Expectations *expectations = [[MADReceiptV3Expectations alloc]
			initWithExecutionDefinitionDigest:evidence.executionDefinitionDigest
						executionContextKeyId:evidence.executionContextKeyId
					 executionContextBinding:evidence.executionContextBinding
							   expectedSources:evidence.expectedSources
					  requiredNodeIdentifiers:evidence.requiredNodeIdentifiers
							parameterDeclared:evidence.parameterDeclared
				   parameterDeclarationDigest:evidence.parameterDeclarationDigest
				   parameterValueFingerprint:evidence.parameterValueFingerprint
							 mapObservations:observations
					   auxiliaryStableMapMarker:nil
					  currentDocumentRevision:evidence.currentDocumentRevisionSha256];
		MADReceiptV3ValidationResult *validation = nil;
		NSError *validationError = nil;
		BOOL valid = MADReceiptV3ValidateReceipt(receiptData, expectations, &validation, &validationError);
		if (!valid) {
			NSString *category = validation.failureCategoryToken ?: validationError.userInfo[MADReceiptV3FailureCategoryErrorKey];
			NSString *reason = validation.reasonToken ?: validationError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"metadata_validation_failed";
			switch (validation.verificationState) {
				case MADReceiptV3VerificationStateVerificationEvidenceUnavailable: {
					NSString *evidenceReason = validation.reasonToken ?: @"verification_evidence_unavailable";
					openError = MADVerifiedError(MADVerifiedResultErrorVerificationEvidenceUnavailable, nil, evidenceReason,
						@"Required independent verification evidence is unavailable.", nil, validationError);
					break;
				}
				case MADReceiptV3VerificationStateDefinitionIncompatible:
					openError = MADVerifiedError(MADVerifiedResultErrorDefinitionIncompatible, @"definition_incompatible", reason,
						@"The publication was produced for a different execution definition.", nil, validationError);
					break;
				case MADReceiptV3VerificationStateContextIncompatible:
					openError = MADVerifiedError(MADVerifiedResultErrorContextIncompatible, @"context_incompatible", reason,
						@"The publication was produced in a different execution context.", nil, validationError);
					break;
				default:
					openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category ?: @"inconsistent_metadata", reason,
						@"The publication receipt failed metadata validation.", nil, validationError);
					break;
			}
		} else {
			handle->_metadataValidated = YES;
			handle->_wholePublicationMapsVerified = YES;
			handle->_warnings = validation.warnings ?: @[];
			handle->_checkedFacts = validation.checkedFacts;
			handle->_totalMapBytesVerified = mapBytesVerified;
			handle->_verificationState = MADReceiptV3VerificationStateContentUnchecked;
		}
	}
	if (openError == nil) {
		// Content-verify selected entries (large row files) outside the lock.
		for (MADVerifiedEntryState *state in entries) {
			if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier]) continue;
			if (MADVerifiedCancellationRequested(cancel)) {
				openError = MADVerifiedCancelledError();
				break;
			}
			if (![handle verifyEntryState:state fresh:NO error:&openError]) break;
		}
	}
	// Revalidate before exposing the handle: selected descriptors must still match
	// their captured identity and the pins must still be held.
	if (openError == nil) {
		if (MADVerifiedCancellationRequested(cancel)) {
			openError = MADVerifiedCancelledError();
		} else {
			for (MADVerifiedEntryState *state in entries) {
				if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier]) continue;
				[state.verificationLock lock];
				int fd = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowFD : state.snapshotFD;
				MADVerifiedFileIdentity expected = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowIdentity : state.snapshotIdentity;
				MADVerifiedFileIdentity current = fd >= 0 ? MADVerifiedIdentityFromFD(fd) : expected;
				BOOL match = fd >= 0 && MADVerifiedFileIdentityEqual(&expected, &current);
				[state.verificationLock unlock];
				if (!match) {
					openError = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_identity_changed",
						@"The verified row database changed before the handle could be exposed.", state.generation, nil);
					break;
				}
			}
		}
	}
	if (openError == nil) {
		for (MADPublicationPin *pin in pins) {
			if (pin.markerPath.length > 0 && ![[NSFileManager defaultManager] fileExistsAtPath:pin.markerPath]) {
				openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, @"incomplete_publication", @"pin_lost",
					@"The publication pin was lost before the handle could be exposed.", pin.generation, nil);
				break;
			}
		}
	}
	if (openError != nil) {
		if (error != NULL) *error = openError;
		[handle cleanupResources];
		return nil;
	}
	[handle->_lock lock];
	handle->_verificationState = MADReceiptV3VerificationStateContentVerified;
	[handle->_lock unlock];
	return handle;
}

@end
